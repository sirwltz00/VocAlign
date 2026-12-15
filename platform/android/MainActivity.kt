package com.vocalign.vocalign

import ai.onnxruntime.OnnxTensor
import ai.onnxruntime.OrtEnvironment
import ai.onnxruntime.OrtSession
import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import org.yaml.snakeyaml.LoaderOptions
import org.yaml.snakeyaml.Yaml
import org.yaml.snakeyaml.constructor.SafeConstructor
import java.io.File
import java.lang.reflect.Array as ReflectArray
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.ln
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

class MainActivity : FlutterActivity() {
    private val channelName = "com.vocalign/sofa"

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                if (call.method != "align") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val wavPath = call.argument<String>("wavPath")
                val labPath = call.argument<String>("labPath")
                val modelPath = call.argument<String>("modelPath")
                val configPath = call.argument<String>("configPath")
                val outputPath = call.argument<String>("outputPath")
                val refinementSteps = call.argument<Int>("steps") ?: 3
                if (listOf(wavPath, labPath, modelPath, configPath, outputPath).any { it.isNullOrBlank() }) {
                    result.error("BAD_ARGUMENTS", "One or more input paths are missing.", null)
                    return@setMethodCallHandler
                }
                if (refinementSteps !in 1..10) {
                    result.error("BAD_ARGUMENTS", "Refinement steps must be between 1 and 10.", null)
                    return@setMethodCallHandler
                }
                Thread {
                    try {
                        val output = SofaAligner.align(
                            File(wavPath!!), File(labPath!!), File(modelPath!!),
                            File(configPath!!), File(outputPath!!), refinementSteps
                        )
                        Handler(Looper.getMainLooper()).post { result.success(output) }
                    } catch (error: Throwable) {
                        // Keep the full exception in logcat; the concise cause chain is
                        // also returned to Flutter so failures are diagnosable on-device.
                        Log.e("VocAlign", "SOFA alignment failed", error)
                        val causes = generateSequence(error) { it.cause }.take(6).toList()
                        val message = causes.joinToString(" <- ") { cause ->
                            "${cause.javaClass.simpleName}: ${cause.message ?: "(no message)"}"
                        }
                        Handler(Looper.getMainLooper()).post {
                            result.error("SOFA_ALIGNMENT_FAILED", message, error.stackTraceToString())
                        }
                    }
                }.start()
            }
    }
}

private object SofaAligner {
    private const val HTK_TICKS_PER_SECOND = 10_000_000.0
    private const val MIN_SP_LENGTH = 0.1f

    fun align(
        wavFile: File,
        labFile: File,
        modelFile: File,
        configFile: File,
        outputFile: File,
        refinementSteps: Int = 3
    ): String {
        var stage = "checking input files"
        try {
            require(refinementSteps in 1..10) { "Refinement steps must be between 1 and 10." }
            require(wavFile.isFile) { "WAV file not found." }
            require(labFile.isFile) { "LAB file not found." }
            require(modelFile.isFile) { "SOFA ONNX model not found. Install the model first." }
            require(configFile.isFile) { "SOFA config.yaml not found. Install the matching config too." }

            stage = "parsing config.yaml"
            val config = Yaml(SafeConstructor(LoaderOptions())).load<Any>(configFile.readText(Charsets.UTF_8)) as? Map<*, *>
                ?: error("config.yaml is not a valid SOFA YAML config.")
            val melConfig = config["melspec_config"] as? Map<*, *>
                ?: error("config.yaml is missing melspec_config.")
            val rawVocab = config["vocab"] as? Map<*, *>
                ?: error("config.yaml is missing vocab.")
            val sampleRate = (melConfig["sample_rate"] as? Number)?.toInt()
                ?: error("SOFA config is missing melspec_config.sample_rate.")
            val hopLength = (melConfig["hop_length"] as? Number)?.toInt()
                ?: error("SOFA config is missing melspec_config.hop_length.")
            val scaleFactor = (melConfig["scale_factor"] as? Number)?.toInt()
                ?: error("SOFA config is missing melspec_config.scale_factor.")
            require(sampleRate > 0 && hopLength > 0 && scaleFactor > 0) { "SOFA audio settings are invalid." }

            val vocab = mutableMapOf<String, Int>()
            rawVocab.forEach { (key, value) ->
                if (key != null && value is Number && key.toString() != "<vocab_size>") {
                    vocab[key.toString()] = value.toInt()
                }
            }
            require(vocab["SP"] == 0) { "This SOFA model expects SP to have vocabulary ID 0." }
            val vocabSize = (vocab.values.maxOrNull() ?: -1) + 1
            require(vocabSize > 0) { "SOFA vocabulary size is invalid." }

            stage = "reading phoneme LAB and checking the model vocabulary"
            val tokens = labFile.readText(Charsets.UTF_8).removePrefix("\uFEFF").trim()
                .split(Regex("\\s+")).filter { it.isNotBlank() && it != "SP" }
            require(tokens.isNotEmpty()) { "The input LAB has no phoneme tokens." }
            val missing = tokens.filter { !vocab.containsKey(it) }.distinct()
            require(missing.isEmpty()) {
                "Phonemes not found in this model's vocabulary: ${missing.take(12).joinToString(", ")}${if (missing.size > 12) "…" else ""}"
            }

            stage = "reading WAV audio"
            val audio = readWavMono(wavFile)
            stage = "resampling WAV audio to the model sample rate"
            val waveform = resampleLinear(audio.samples, audio.sampleRate, sampleRate)
            require(waveform.isNotEmpty()) { "The selected WAV file is empty." }
            val duration = waveform.size.toFloat() / sampleRate.toFloat()

            stage = "initializing ONNX Runtime and loading the model"
            val env = OrtEnvironment.getEnvironment()
            val sessionOptions = OrtSession.SessionOptions()
            sessionOptions.setOptimizationLevel(OrtSession.SessionOptions.OptLevel.ALL_OPT)
            val session = env.createSession(modelFile.absolutePath, sessionOptions)
            try {
                stage = "checking SOFA ONNX input and output names"
                val requiredInputs = setOf("waveform", "num_frames", "ph_seq_id")
                require(session.inputNames.containsAll(requiredInputs)) {
                    "This ONNX file is not a compatible SOFA aligner. Missing inputs: ${requiredInputs - session.inputNames}. Available: ${session.inputNames.joinToString()}"
                }
                val requiredOutputs = setOf("edge_diff", "edge_prob", "ph_prob_log")
                require(session.outputNames.containsAll(requiredOutputs)) {
                    "This ONNX file is missing SOFA outputs: ${requiredOutputs - session.outputNames}. Available: ${session.outputNames.joinToString()}"
                }

                stage = "running initial SOFA inference (step 1/$refinementSteps)"
                var intervals = inferPhoneIntervals(
                    waveform, tokens, vocab, vocabSize, sampleRate, hopLength, scaleFactor, env, session
                )
                if (refinementSteps > 1) {
                    stage = "refining phoneme boundaries"
                    intervals = refinePhoneIntervals(
                        waveform, tokens, intervals, vocab, vocabSize,
                        sampleRate, hopLength, scaleFactor, env, session, refinementSteps
                    )
                }

                stage = "writing aligned LAB output"
                val final = addSilenceAndFill(tokens, intervals.toList(), duration)
                val text = buildString {
                    final.first.forEachIndexed { index, phone ->
                        val interval = final.second[index]
                        val start = max(0L, (interval[0].toDouble() * HTK_TICKS_PER_SECOND).toLong())
                        val end = max(start, (interval[1].toDouble() * HTK_TICKS_PER_SECOND).toLong())
                        append(start).append(' ').append(end).append(' ').append(phone).append('\n')
                    }
                }
                outputFile.parentFile?.mkdirs()
                outputFile.writeText(text, Charsets.UTF_8)
                Log.i("VocAlign", "Alignment completed with $refinementSteps total inference step(s).")
                return text
            } finally {
                session.close()
                sessionOptions.close()
            }
        } catch (error: Throwable) {
            throw IllegalStateException(
                "Failed while $stage: ${error.javaClass.simpleName}: ${error.message ?: "(no message)"}",
                error
            )
        }
    }

    private fun inferPhoneIntervals(
        waveform: FloatArray,
        tokens: List<String>,
        vocab: Map<String, Int>,
        vocabSize: Int,
        sampleRate: Int,
        hopLength: Int,
        scaleFactor: Int,
        env: OrtEnvironment,
        session: OrtSession
    ): Array<FloatArray> {
        require(tokens.isNotEmpty()) { "Cannot align an empty phoneme window." }
        val phonemes = ArrayList<String>(tokens.size * 2 + 1)
        phonemes.add("SP")
        tokens.forEach { phonemes.add(it); phonemes.add("SP") }
        val phonemeIds = LongArray(phonemes.size) { index ->
            (vocab[phonemes[index]] ?: error("The model vocabulary is missing ${phonemes[index]}. ")).toLong()
        }
        require(waveform.isNotEmpty()) { "The selected audio window is empty." }
        val duration = waveform.size.toDouble() / sampleRate.toDouble()
        val numFrames = ((duration * scaleFactor * sampleRate + 0.5) / hopLength).toInt()
        require(numFrames > 1) { "The audio window is too short for SOFA alignment." }

        val audioBuffer = ByteBuffer.allocateDirect(waveform.size * 4)
            .order(ByteOrder.nativeOrder()).asFloatBuffer()
        audioBuffer.put(waveform).rewind()
        val frameBuffer = ByteBuffer.allocateDirect(8).order(ByteOrder.nativeOrder()).asLongBuffer()
        frameBuffer.put(numFrames.toLong()).rewind()
        val phoneBuffer = ByteBuffer.allocateDirect(phonemeIds.size * 8)
            .order(ByteOrder.nativeOrder()).asLongBuffer()
        phoneBuffer.put(phonemeIds).rewind()

        val audioTensor = OnnxTensor.createTensor(env, audioBuffer, longArrayOf(1, waveform.size.toLong()))
        val frameTensor = OnnxTensor.createTensor(env, frameBuffer, longArrayOf())
        val phoneTensor = OnnxTensor.createTensor(env, phoneBuffer, longArrayOf(1, phonemeIds.size.toLong()))
        try {
            val inputs = mapOf(
                "waveform" to audioTensor,
                "num_frames" to frameTensor,
                "ph_seq_id" to phoneTensor
            )
            val predictions = session.run(inputs)
            try {
                val edgeDiff = flatten(predictions.get("edge_diff").get().value).map { it.toFloat() }.toFloatArray()
                val edgeProb = flatten(predictions.get("edge_prob").get().value).map { it.toFloat() }.toFloatArray()
                val rawPhProb = flatten(predictions.get("ph_prob_log").get().value).map { it.toFloat() }.toFloatArray()
                require(rawPhProb.size % vocabSize == 0) {
                    "SOFA output size does not match the vocabulary in config.yaml. Make sure the ONNX model and config come from the same export."
                }
                val timeFrames = rawPhProb.size / vocabSize
                require(timeFrames > 1 && edgeDiff.size == timeFrames && edgeProb.size == timeFrames) {
                    "SOFA returned inconsistent output frame counts."
                }
                val matrix = Array(timeFrames) { t ->
                    FloatArray(vocabSize) { v -> rawPhProb[t * vocabSize + v] }
                }
                val (phoneIndexes, boundaryFrames) = decode(phonemeIds.map { it.toInt() }.toIntArray(), matrix, edgeProb)
                require(phoneIndexes.size == boundaryFrames.size) { "SOFA returned inconsistent phoneme boundaries." }
                val frameLength = hopLength.toFloat() / (sampleRate.toFloat() * scaleFactor.toFloat())
                val boundaries = FloatArray(boundaryFrames.size + 1)
                for (i in boundaryFrames.indices) {
                    val fractional = (edgeDiff[boundaryFrames[i]] / 2f).coerceIn(-0.5f, 0.5f)
                    boundaries[i] = frameLength * (boundaryFrames[i].toFloat() + fractional)
                }
                boundaries[boundaries.lastIndex] = frameLength * timeFrames.toFloat()

                val intervals = Array(tokens.size) { floatArrayOf(Float.NaN, Float.NaN) }
                for (position in phoneIndexes.indices) {
                    val stateIndex = phoneIndexes[position]
                    if (stateIndex % 2 == 1) {
                        val tokenIndex = (stateIndex - 1) / 2
                        if (tokenIndex in tokens.indices) {
                            intervals[tokenIndex] = floatArrayOf(boundaries[position], boundaries[position + 1])
                        }
                    }
                }
                require(intervals.all { it[0].isFinite() && it[1].isFinite() }) {
                    "SOFA did not return boundaries for every phoneme in this window."
                }
                return constrainPhoneIntervals(intervals, duration.toFloat())
            } finally {
                predictions.close()
            }
        } finally {
            audioTensor.close()
            frameTensor.close()
            phoneTensor.close()
        }
    }

    private fun refinementWindows(tokenCount: Int): List<Pair<Int, Int>> {
        if (tokenCount < 1) return emptyList()
        // Very short sequences still get useful phone-level crops; neighboring
        // context phones are added by refinePhoneIntervals().
        if (tokenCount <= 4) return (0 until tokenCount).map { Pair(it, it + 1) }
        var targetCount = min(8, max(1, ceil(tokenCount / 12.0).toInt()))
        if (tokenCount >= 5) targetCount = max(2, targetCount)
        targetCount = min(targetCount, tokenCount)
        if (targetCount == 1) return listOf(Pair(0, tokenCount))
        val overlap = min(4, max(1, ceil(tokenCount / 32.0).toInt()))
        val windowSize = min(tokenCount, ceil((tokenCount + overlap * (targetCount - 1)).toDouble() / targetCount).toInt())
        val lastStart = max(0, tokenCount - windowSize)
        return (0 until targetCount).map { index ->
            val start = (index.toDouble() * lastStart / (targetCount - 1)).roundToInt()
            Pair(start, min(tokenCount, start + windowSize))
        }.distinct()
    }

    private fun constrainPhoneIntervals(intervals: Array<FloatArray>, duration: Float): Array<FloatArray> {
        val result = Array(intervals.size) { index ->
            val start = intervals[index][0].coerceIn(0f, duration)
            val end = intervals[index][1].coerceIn(0f, duration)
            if (end < start) {
                val midpoint = (start + end) / 2f
                floatArrayOf(midpoint, midpoint)
            } else {
                floatArrayOf(start, end)
            }
        }
        for (index in 0 until result.size - 1) {
            if (result[index][1] > result[index + 1][0]) {
                if (result[index][0] > result[index + 1][1]) {
                    // A badly mismatched local crop reversed these phones; collapse
                    // the pair to one safe boundary instead of emitting invalid times.
                    val midpoint = (result[index][0] + result[index + 1][1]) / 2f
                    result[index] = floatArrayOf(midpoint, midpoint)
                    result[index + 1] = floatArrayOf(midpoint, midpoint)
                } else {
                    val boundary = ((result[index][1] + result[index + 1][0]) / 2f)
                        .coerceIn(result[index][0], result[index + 1][1])
                    result[index][1] = boundary
                    result[index + 1][0] = boundary
                }
            }
        }
        return result
    }

    private fun refinePhoneIntervals(
        waveform: FloatArray,
        tokens: List<String>,
        initial: Array<FloatArray>,
        vocab: Map<String, Int>,
        vocabSize: Int,
        sampleRate: Int,
        hopLength: Int,
        scaleFactor: Int,
        env: OrtEnvironment,
        session: OrtSession,
        steps: Int
    ): Array<FloatArray> {
        val duration = waveform.size.toFloat() / sampleRate.toFloat()
        var current = Array(initial.size) { initial[it].copyOf() }
        val windows = refinementWindows(tokens.size)
        for (step in 2..steps) {
            val padding = max(0.18f, 0.48f - 0.04f * (step - 2))
            val proposals = Array(tokens.size) { mutableListOf<FloatArray>() }
            var succeeded = 0
            for ((tokenStart, tokenEnd) in windows) {
                // Include one neighboring phone on either side for context; only
                // merge timing proposals for the core window represented here.
                val contextStart = max(0, tokenStart - 1)
                val contextEnd = min(tokens.size, tokenEnd + 1)
                val regionStart = max(0f, current[contextStart][0] - padding)
                val regionEnd = min(duration, current[contextEnd - 1][1] + padding)
                val sampleStart = max(0, floor(regionStart * sampleRate).toInt())
                val sampleEnd = min(waveform.size, ceil(regionEnd * sampleRate).toInt())
                if (sampleEnd - sampleStart < max(2, (sampleRate * 0.08f).toInt())) continue
                val crop = waveform.copyOfRange(sampleStart, sampleEnd)
                val local = try {
                    inferPhoneIntervals(
                        crop, tokens.subList(contextStart, contextEnd), vocab, vocabSize,
                        sampleRate, hopLength, scaleFactor, env, session
                    )
                } catch (error: Exception) {
                    Log.w("VocAlign", "Skipping refinement window ${tokenStart + 1}-$tokenEnd on step $step", error)
                    continue
                }
                val offset = sampleStart.toFloat() / sampleRate.toFloat()
                for (globalIndex in tokenStart until tokenEnd) {
                    val localIndex = globalIndex - contextStart
                    proposals[globalIndex].add(floatArrayOf(
                        local[localIndex][0] + offset,
                        local[localIndex][1] + offset
                    ))
                }
                succeeded++
            }
            if (succeeded > 0) {
                val blended = Array(tokens.size) { index ->
                    if (proposals[index].isEmpty()) {
                        current[index].copyOf()
                    } else {
                        val candidateStart = proposals[index].map { it[0] }.average().toFloat()
                        val candidateEnd = proposals[index].map { it[1] }.average().toFloat()
                        floatArrayOf(
                            current[index][0] * 0.4f + candidateStart * 0.6f,
                            current[index][1] * 0.4f + candidateEnd * 0.6f
                        )
                    }
                }
                current = constrainPhoneIntervals(blended, duration)
            }
            Log.i("VocAlign", "Refinement step $step/$steps: $succeeded/${windows.size} windows aligned")
        }
        return current
    }

    private data class AudioData(val samples: FloatArray, val sampleRate: Int)

    private fun readWavMono(file: File): AudioData {
        val data = file.readBytes()
        require(data.size >= 44 && String(data, 0, 4, Charsets.US_ASCII) == "RIFF" &&
            String(data, 8, 4, Charsets.US_ASCII) == "WAVE") {
            "The selected file is not a supported RIFF/WAVE file."
        }
        var offset = 12
        var format = -1
        var channels = 0
        var sampleRate = 0
        var bits = 0
        var audioBytes: ByteArray? = null
        while (offset + 8 <= data.size) {
            val chunkId = String(data, offset, 4, Charsets.US_ASCII)
            val chunkSize = ByteBuffer.wrap(data, offset + 4, 4).order(ByteOrder.LITTLE_ENDIAN).int
            val chunkStart = offset + 8
            val safeSize = chunkSize.toLong().coerceAtLeast(0).coerceAtMost((data.size - chunkStart).toLong()).toInt()
            if (chunkId == "fmt " && safeSize >= 16) {
                val buffer = ByteBuffer.wrap(data, chunkStart, safeSize).order(ByteOrder.LITTLE_ENDIAN)
                format = buffer.short.toInt() and 0xffff
                channels = buffer.short.toInt() and 0xffff
                sampleRate = buffer.int
                buffer.int // byte rate
                buffer.short // block align
                bits = buffer.short.toInt() and 0xffff
                if (format == 0xfffe && safeSize >= 40) {
                    // WAVE_FORMAT_EXTENSIBLE: the first two bytes of the subformat GUID identify PCM/float.
                    format = ByteBuffer.wrap(data, chunkStart + 24, 2).order(ByteOrder.LITTLE_ENDIAN).short.toInt() and 0xffff
                }
            } else if (chunkId == "data") {
                audioBytes = data.copyOfRange(chunkStart, chunkStart + safeSize)
            }
            offset = chunkStart + safeSize + (safeSize % 2)
        }
        require(channels > 0 && sampleRate > 0 && audioBytes != null) { "WAV is missing a valid fmt or data chunk." }
        require(format == 1 || format == 3) { "Only uncompressed PCM or IEEE-float WAV audio is supported." }
        require(bits in setOf(8, 16, 24, 32)) { "Unsupported WAV bit depth: $bits." }
        if (format == 3) require(bits == 32) { "Only 32-bit float WAV is supported for IEEE-float audio." }
        val bytesPerSample = bits / 8
        val pcm = audioBytes!!
        val sampleCount = pcm.size / bytesPerSample
        require(sampleCount % channels == 0) { "WAV data has an incomplete audio frame." }
        val samples = FloatArray(sampleCount / channels)
        val buffer = ByteBuffer.wrap(pcm).order(ByteOrder.LITTLE_ENDIAN)
        for (frame in samples.indices) {
            var mixed = 0.0
            for (channel in 0 until channels) {
                val value = when {
                    format == 3 -> buffer.float.toDouble()
                    bits == 8 -> ((buffer.get().toInt() and 0xff) - 128) / 128.0
                    bits == 16 -> buffer.short.toDouble() / 32768.0
                    bits == 24 -> {
                        val b0 = buffer.get().toInt() and 0xff
                        val b1 = buffer.get().toInt() and 0xff
                        val b2 = buffer.get().toInt() and 0xff
                        var v = b0 or (b1 shl 8) or (b2 shl 16)
                        if ((v and 0x800000) != 0) v -= 0x1000000
                        v / 8388608.0
                    }
                    else -> buffer.int.toDouble() / 2147483648.0
                }
                mixed += value
            }
            samples[frame] = (mixed / channels).toFloat()
        }
        return AudioData(samples, sampleRate)
    }

    private fun resampleLinear(input: FloatArray, sourceRate: Int, targetRate: Int): FloatArray {
        if (sourceRate == targetRate) return input
        require(input.isNotEmpty()) { "The WAV file contains no audio samples." }
        val outputSize = max(1, (input.size.toDouble() * targetRate / sourceRate).roundToInt())
        val output = FloatArray(outputSize)
        for (i in output.indices) {
            val source = i.toDouble() * sourceRate / targetRate
            val left = source.toInt().coerceIn(0, input.lastIndex)
            val right = min(left + 1, input.lastIndex)
            val fraction = (source - left).toFloat().coerceIn(0f, 1f)
            output[i] = input[left] * (1f - fraction) + input[right] * fraction
        }
        return output
    }

    private fun flatten(value: Any?): List<Number> {
        if (value == null) return emptyList()
        if (value is Number) return listOf(value)
        if (value is Iterable<*>) return value.flatMap { flatten(it) }
        if (value.javaClass.isArray) {
            return (0 until ReflectArray.getLength(value)).flatMap { flatten(ReflectArray.get(value, it)) }
        }
        error("Unexpected ONNX tensor output value: ${value.javaClass.name}")
    }

    private fun decode(phSeq: IntArray, phProbLog: Array<FloatArray>, edgeProb: FloatArray): Pair<IntArray, IntArray> {
        val tCount = phProbLog.size
        val sCount = phSeq.size
        require(tCount >= 2 && sCount >= 2) { "The audio or phoneme sequence is too short to align." }
        require(edgeProb.size == tCount) { "SOFA returned inconsistent edge predictions." }
        val vocabSize = phProbLog[0].size
        require(phSeq.all { it in 0 until vocabSize }) { "A phoneme ID is outside the SOFA vocabulary." }
        val probLog = Array(tCount) { t -> FloatArray(sCount) { s -> phProbLog[t][phSeq[s]] } }
        val edgeLog = FloatArray(tCount) { ln(edgeProb[it] + 1e-6f) }
        val notEdgeLog = FloatArray(tCount) { ln(1f - edgeProb[it] + 1e-6f) }
        val currMax = FloatArray(sCount) { Float.NEGATIVE_INFINITY }
        val dp = Array(tCount) { FloatArray(sCount) { Float.NEGATIVE_INFINITY } }
        val backtrack = Array(tCount) { IntArray(sCount) { -1 } }
        dp[0][0] = probLog[0][0]
        currMax[0] = probLog[0][0]
        if (phSeq[0] == 0 && sCount > 1) {
            dp[0][1] = probLog[0][1]
            currMax[1] = probLog[0][1]
        }
        val pad = if (sCount >= 2) 2 else 1
        val ratio = tCount.toFloat() / sCount.toFloat()
        for (t in 1 until tCount) {
            for (i in 0 until sCount) {
                val p1 = dp[t - 1][i] + probLog[t][i] + notEdgeLog[t]
                var p2 = Float.NEGATIVE_INFINITY
                if (i >= 1) p2 = dp[t - 1][i - 1] + probLog[t][i - 1] + edgeLog[t] + currMax[i - 1] * ratio
                var p3 = Float.NEGATIVE_INFINITY
                if (i >= pad) {
                    val source = i - pad
                    val check = source + 1
                    if (!(check < sCount - 1 && phSeq[check] != 0)) {
                        p3 = dp[t - 1][source] + probLog[t][source] + edgeLog[t] + currMax[source] * ratio
                    }
                }
                val best = max(p1, max(p2, p3))
                dp[t][i] = best
                backtrack[t][i] = when {
                    p1 >= p2 && p1 >= p3 -> 0
                    p2 >= p3 -> 1
                    else -> 2
                }
            }
            for (i in 0 until sCount) {
                currMax[i] = if (backtrack[t][i] == 0) max(currMax[i], probLog[t][i]) else probLog[t][i]
                if (phSeq[i] == 0) currMax[i] = 0f
            }
        }
        var state = if (dp[tCount - 1][sCount - 2] > dp[tCount - 1][sCount - 1] && phSeq[sCount - 1] == 0) sCount - 2 else sCount - 1
        val indexes = mutableListOf<Int>()
        val times = mutableListOf<Int>()
        for (t in tCount - 1 downTo 0) {
            val step = backtrack[t][state]
            require(step >= 0 || t == 0) { "SOFA could not find a valid alignment path." }
            if (step != 0) {
                indexes.add(state)
                times.add(t)
                state -= step
                require(state >= 0) { "SOFA decoder moved outside the phoneme sequence." }
            }
        }
        indexes.reverse()
        times.reverse()
        return Pair(indexes.toIntArray(), times.toIntArray())
    }

    private fun addSilenceAndFill(
        phones: List<String>, intervals: List<FloatArray>, duration: Float
    ): Pair<List<String>, List<FloatArray>> {
        if (phones.isEmpty()) return Pair(listOf("SP"), listOf(floatArrayOf(0f, duration)))
        val adjusted = intervals.map { it.copyOf() }.toMutableList()
        if (adjusted[0][0] > 0f && adjusted[0][0] < MIN_SP_LENGTH) adjusted[0][0] = 0f
        for (i in 0 until adjusted.size - 1) {
            val gap = adjusted[i + 1][0] - adjusted[i][1]
            if (gap > 0f && gap < MIN_SP_LENGTH) {
                val midpoint = (adjusted[i][1] + adjusted[i + 1][0]) / 2f
                adjusted[i][1] = midpoint
                adjusted[i + 1][0] = midpoint
            }
        }
        val last = adjusted.last()
        if (last[1] < duration && duration - last[1] < MIN_SP_LENGTH) last[1] = duration

        val outPhones = mutableListOf<String>()
        val outIntervals = mutableListOf<FloatArray>()
        val firstStart = adjusted.first()[0].coerceIn(0f, duration)
        if (firstStart > 0f) {
            outPhones.add("SP")
            outIntervals.add(floatArrayOf(0f, firstStart))
        }
        for (i in phones.indices) {
            val start = adjusted[i][0].coerceIn(0f, duration)
            val end = adjusted[i][1].coerceIn(start, duration)
            if (i > 0) {
                val previousEnd = outIntervals.last()[1]
                if (start > previousEnd) {
                    outPhones.add("SP")
                    outIntervals.add(floatArrayOf(previousEnd, start))
                }
            }
            outPhones.add(phones[i])
            outIntervals.add(floatArrayOf(start, end))
        }
        if (outIntervals.last()[1] < duration) {
            outPhones.add("SP")
            outIntervals.add(floatArrayOf(outIntervals.last()[1], duration))
        }
        return Pair(outPhones, outIntervals)
    }
}
