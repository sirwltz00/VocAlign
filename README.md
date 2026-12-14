# Vocalign

**Vocalign** is a Flutter application for running [SOFA (Singing-Oriented Forced Aligner)](https://github.com/qiuqiao/SOFA) locally with a WAV file and an existing, untimed phoneme `.lab` file.

It is designed around this workflow:

1. Install a matching SOFA `model.onnx` and `config.yaml` pair.
2. Select a PCM WAV recording.
3. Select a text `.lab` containing phoneme tokens without timestamps.
4. Run SOFA locally on the device.
5. Save the resulting timed HTK-style phoneme `.lab`.

Vocalign is **not** a singing synthesizer. Its ONNX file is SOFA's *alignment model*, not a DiffSinger ONNX voice model. Vocalign does not convert ordinary lyrics into phonemes; the input LAB must already contain the phoneme sequence.

## Project status

This repository is an initial, buildable project foundation. It includes:

- A Flutter interface for installing model files, selecting inputs, running alignment, previewing the result, and saving the timed LAB.
- An Android implementation using ONNX Runtime's Java/Kotlin API.
- A Linux desktop implementation using a PyInstaller-packaged Python inference engine.
- GitHub Actions workflows to build the Android APK, build the Linux desktop bundle, and export a SOFA ONNX model on Linux when a checkpoint download URL is supplied.
- Unit tests for the Linux engine's phoneme parsing, timing output, silence handling, and decoder path.

**No pretrained model weights are included.** The app can be built without them, but alignment will remain unavailable until a compatible SOFA model has been installed. The Android and Linux inference paths have not yet been validated against a real checkpoint in this repository; treat this as an early MVP and test it with short clips before relying on its timings.

## Build with GitHub Actions

You do not need to install Flutter, Android Studio, or a Linux compiler on your own computer to get the build artifacts.

1. Create a new GitHub repository named `Vocalign` and upload the contents of this repository.
2. Open the repository's **Actions** tab and enable Actions if GitHub asks.
3. Run **Build Vocalign** using **Run workflow**.
4. When it finishes, open the run and download either `vocalign-android-apk` or `vocalign-linux-x64` from **Artifacts**.

The Android artifact is a release APK. The Linux artifact is a `.tar.gz` containing the Flutter desktop bundle and the standalone `vocalign-engine` executable. Extract the complete Linux bundle and launch the `vocalign` executable inside its `bundle` directory; keep `vocalign-engine` beside it.

Builds also run on pushes to `main` or `master` and on pull requests.

## Obtain a SOFA model bundle

Vocalign expects two files that were produced by the **same** SOFA export:

- `model.onnx`
- `config.yaml`

The config carries the model's phoneme vocabulary and audio feature settings. A mismatched config can make inference fail or produce invalid output.

The repository includes a **Export SOFA ONNX model (Linux)** workflow:

1. Obtain a compatible SOFA `.ckpt` checkpoint and a direct HTTPS download URL for it.
2. Open **Actions → Export SOFA ONNX model (Linux) → Run workflow**.
3. Paste the checkpoint's direct HTTPS download URL into the required input.
4. Download the `vocalign-sofa-model` artifact from the completed run and extract it.
5. In Vocalign, install `model.onnx` and its matching `config.yaml` separately.

That workflow checks out the upstream [`qiuqiao/SOFA`](https://github.com/qiuqiao/SOFA) source and runs its `export_onnx.py` on a Linux CPU runner. Export speed and memory use depend on the checkpoint and GitHub runner resources. Some model hosts require sign-in or special download headers; those URLs will not work with the basic URL input.

You can also export the model yourself on Linux by following the upstream SOFA instructions, then install the resulting ONNX/config pair.

## Input `.lab` format

The input is **untimed phoneme text**, not a timed HTK label file. Tokens are separated by whitespace. For example:

```text
k a n a
```

Vocalign uses SOFA's `PhonemeG2P` convention: it places an `SP` token before, between, and after input phonemes, while removing explicit `SP` tokens from the input first. Every phoneme token must exist in the installed model's vocabulary. The app will report missing tokens instead of silently substituting them.

For best results, use WAV files at the model's configured sample rate (SOFA's standard configuration uses 44.1 kHz). The first release supports uncompressed PCM WAV. A basic linear sample-rate conversion is applied when the file rate differs from the model rate; using the model's native sample rate avoids that extra conversion.

Use short singing segments for initial tests. This MVP does not automatically split long songs into smaller segments, and very long clips may use substantial memory.

## Output `.lab` format

The output is a timed HTK-style label file, one interval per line:

```text
0 250000 SP
250000 1250000 k
1250000 2000000 a
```

The first two columns are time values in 100-nanosecond units (10,000,000 ticks per second), matching SOFA's `htk/phones/*.lab` export. Silence gaps are written as `SP` intervals.

## Architecture

```text
Flutter UI
  ├─ Android: Kotlin + ONNX Runtime Android
  │    ├─ reads PCM WAV and untimed phoneme LAB
  │    ├─ loads model.onnx + config.yaml
  │    ├─ runs SOFA ONNX
  │    └─ decodes boundaries and writes timed LAB
  │
  └─ Linux: Flutter desktop + bundled vocalign-engine
       ├─ Python + ONNX Runtime CPU
       ├─ SOFA-compatible phoneme sequence and decoder
       └─ writes timed LAB
```

The ONNX graph exported by SOFA includes its mel-spectrogram feature extraction. The app supplies the waveform, frame count, and phoneme IDs, then decodes SOFA's edge and phoneme predictions into time intervals.

## Local development

The repository stores the application code and native Android activity separately from Flutter's generated platform scaffolding. With Flutter 3.50.3 installed, run:

```bash
python3 scripts/prepare_flutter_project.py
cd .build/flutter_project
flutter run
```

The Linux engine can be tested independently with Python 3.11:

```bash
python -m pip install -r engine/requirements.txt
python -m unittest discover -s tests -v
python engine/vocalign_engine.py align \
  --wav recording.wav \
  --lab phonemes.lab \
  --model model.onnx \
  --config config.yaml \
  --output aligned.lab
```

## Important limitations in this first version

- No pretrained `.ckpt` or `.onnx` weights are distributed.
- The ONNX exporter workflow needs a public direct-download URL for a checkpoint; it does not handle gated downloads.
- The first version supports one WAV and one phoneme LAB per alignment, not batch folders.
- The Linux and Android inference ports need validation using real SOFA checkpoints and reference outputs before being considered production-ready.
- The WAV sample-rate conversion is linear interpolation rather than SOFA's `torchaudio` resampler. Prefer a WAV already at the SOFA model's configured sample rate.
- The Android build uses CPU ONNX Runtime by default. Hardware acceleration is not configured in this starter version.

## Upstream project and attribution

Vocalign uses the model format and inference concepts of **SOFA**, created by `qiuqiao` and contributors. SOFA is MIT-licensed. See [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md) and the upstream repository for the original implementation and license.
