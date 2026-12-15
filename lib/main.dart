import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:vocalign/lyrics_to_lab.dart';

void main() => runApp(const VocAlignApp());

class VocAlignApp extends StatelessWidget {
  const VocAlignApp({super.key});

  @override
  Widget build(BuildContext context) {
    const seed = Color(0xFF8B80F9);
    return MaterialApp(
      title: 'VocAlign',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: seed,
          brightness: Brightness.dark,
          surface: const Color(0xFF171821),
        ),
        scaffoldBackgroundColor: const Color(0xFF101117),
        cardTheme: const CardThemeData(
          color: Color(0xFF1A1C26),
          elevation: 0,
          margin: EdgeInsets.zero,
        ),
      ),
      home: const AlignmentPage(),
    );
  }
}

class _AudioLabPair {
  const _AudioLabPair({required this.key, required this.wav, required this.lab});

  final String key;
  final File wav;
  final File lab;
}

class AlignmentPage extends StatefulWidget {
  const AlignmentPage({super.key});

  @override
  State<AlignmentPage> createState() => _AlignmentPageState();
}

class _AlignmentPageState extends State<AlignmentPage> {
  static const _channel = MethodChannel('com.vocalign/sofa');
  static const int _maxZipExpandedBytes = 4 * 1024 * 1024 * 1024;
  static const int _maxZipEntries = 5000;

  String? _zipPath;
  String? _zipName;
  String? _modelPath;
  String? _configPath;
  bool _busy = false;
  int _refinementSteps = 3;
  String _status = 'Install a SOFA model, then choose a ZIP of WAV/LAB pairs.';
  String? _error;
  String? _resultSummary;

  bool get _modelReady =>
      _modelPath != null &&
      _configPath != null &&
      File(_modelPath!).existsSync() &&
      File(_configPath!).existsSync();

  bool get _canAlign => !_busy && _modelReady && _zipPath != null;

  @override
  void initState() {
    super.initState();
    _loadModelPaths();
  }

  Future<void> _loadModelPaths() async {
    final dir = await getApplicationSupportDirectory();
    final model = File('${dir.path}/sofa/model.onnx');
    final config = File('${dir.path}/sofa/config.yaml');
    if (!mounted) return;
    setState(() {
      _modelPath = model.existsSync() ? model.path : null;
      _configPath = config.existsSync() ? config.path : null;
    });
  }

  Future<String> _materializePickedFile(
    PlatformFile picked,
    String folder,
    String suffix,
  ) async {
    final sourcePath = picked.path;
    if (sourcePath != null && File(sourcePath).existsSync()) return sourcePath;
    final tempDir = await getTemporaryDirectory();
    final targetDir = Directory('${tempDir.path}/$folder');
    await targetDir.create(recursive: true);
    final target = File(
      '${targetDir.path}/${DateTime.now().microsecondsSinceEpoch}.$suffix',
    );
    final sink = target.openWrite();
    try {
      await for (final chunk in picked.readAsByteStream()) {
        sink.add(chunk);
      }
      await sink.flush();
    } finally {
      await sink.close();
    }
    return target.path;
  }

  Future<void> _installModelFile({required bool isModel}) async {
    try {
      // Android's Storage Access Framework can grey out otherwise valid files
      // when FileType.custom/allowedExtensions is used. Let the user browse all
      // files, then validate the selected filename in-app.
      final picked = await FilePicker.pickFile(type: FileType.any);
      if (picked == null) return;

      final dot = picked.name.lastIndexOf('.');
      final extension = dot < 0 ? '' : picked.name.substring(dot + 1).toLowerCase();
      final validType = isModel
          ? extension == 'onnx'
          : extension == 'yaml' || extension == 'yml';
      if (!validType) {
        final expected = isModel ? '.onnx' : '.yaml or .yml';
        _showError(
          'Import failed: "${picked.name}" is not a supported ${isModel ? 'ONNX model' : 'YAML config'}. '
          'Please select a file ending in $expected.',
        );
        return;
      }

      final dir = await getApplicationSupportDirectory();
      final modelDir = Directory('${dir.path}/sofa');
      await modelDir.create(recursive: true);
      final destination = File(
        '${modelDir.path}/${isModel ? 'model.onnx' : 'config.yaml'}',
      );
      final sourcePath = await _materializePickedFile(
        picked,
        'vocalign-model-import',
        isModel ? 'onnx' : 'yaml',
      );
      final source = File(sourcePath);
      if (await source.length() == 0) {
        throw Exception('The selected file is empty.');
      }
      await source.copy(destination.path);
      if (!mounted) return;
      setState(() {
        if (isModel) {
          _modelPath = destination.path;
        } else {
          _configPath = destination.path;
        }
        _status = isModel
            ? 'ONNX model imported successfully. Add its matching config.yaml too.'
            : 'YAML config imported successfully.';
        _error = null;
      });
    } catch (e) {
      _showError('Could not install model file: $e');
    }
  }

  Future<void> _pickZip() async {
    try {
      final picked = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: ['zip'],
      );
      if (picked == null) return;
      final path = await _materializePickedFile(
        picked,
        'vocalign-input-zips',
        'zip',
      );
      if (!mounted) return;
      setState(() {
        _zipPath = path;
        _zipName = picked.name;
        _resultSummary = null;
        _status = 'ZIP selected. Ready to inspect its WAV/LAB pairs.';
        _error = null;
      });
    } catch (e) {
      _showError('Could not open the ZIP file: $e');
    }
  }

  String? _safeEntryName(String rawName) {
    final normalized = rawName.replaceAll('\\', '/');
    if (normalized.isEmpty ||
        normalized.startsWith('/') ||
        RegExp(r'^[A-Za-z]:').hasMatch(normalized)) {
      return null;
    }
    final segments = normalized.split('/').where((part) => part.isNotEmpty).toList();
    if (segments.isEmpty || segments.any((part) => part == '.' || part == '..')) {
      return null;
    }
    return segments.join('/');
  }

  Future<Directory> _extractInputZip(String zipPath, Directory destination) async {
    final input = InputFileStream(zipPath);
    try {
      final decoded = ZipDecoder().decodeStream(
        input,
        verify: true,
        throwOnError: true,
      );

      if (decoded.length > _maxZipEntries) {
        throw Exception('This ZIP contains too many entries (limit: $_maxZipEntries).');
      }

      var expandedBytes = 0;
      final seenPaths = <String>{};
      for (final entry in decoded) {
        if (entry.isSymbolicLink) {
          throw Exception('The ZIP contains a symbolic link. Please use a regular ZIP of files.');
        }
        final safeName = _safeEntryName(entry.name);
        if (safeName == null) {
          throw Exception('The ZIP contains an unsafe file path: ${entry.name}');
        }
        if (!seenPaths.add(safeName.toLowerCase())) {
          throw Exception('The ZIP contains a duplicate file path: $safeName');
        }
        if (!entry.isFile) continue;
        expandedBytes += entry.size;
        if (expandedBytes > _maxZipExpandedBytes) {
          throw Exception('The ZIP expands beyond the 4 GB safety limit.');
        }
        final output = File('${destination.path}/$safeName');
        await output.parent.create(recursive: true);
        final outputStream = OutputFileStream(output.path);
        try {
          entry.writeContent(outputStream);
        } finally {
          outputStream.closeSync();
        }
      }
      return destination;
    } finally {
      // Keep the input stream open until every entry has been written to disk.
      input.closeSync();
    }
  }

  Future<List<_AudioLabPair>> _findPairs(Directory root) async {
    final wavs = <String, File>{};
    final labs = <String, File>{};

    await for (final entity in root.list(recursive: true, followLinks: false)) {
      if (entity is! File) continue;
      final relative = entity.path
          .substring(root.path.length + 1)
          .replaceAll('\\', '/');
      final lower = relative.toLowerCase();
      final isWav = lower.endsWith('.wav');
      final isLab = lower.endsWith('.lab');
      if (!isWav && !isLab) continue;
      final key = relative.substring(0, relative.lastIndexOf('.')).toLowerCase();
      final map = isWav ? wavs : labs;
      if (map.containsKey(key)) {
        throw Exception('More than one ${isWav ? 'WAV' : 'LAB'} file has the same name: $relative');
      }
      map[key] = entity;
    }

    if (wavs.isEmpty && labs.isEmpty) {
      throw Exception('No .wav and .lab files were found in the ZIP.');
    }
    final allKeys = <String>{...wavs.keys, ...labs.keys};
    final unmatched = allKeys.where((key) => !wavs.containsKey(key) || !labs.containsKey(key)).toList()..sort();
    if (unmatched.isNotEmpty) {
      final examples = unmatched.take(8).join(', ');
      throw Exception(
        'Every WAV needs a LAB with the same name (and folder). Unmatched files: $examples${unmatched.length > 8 ? '…' : ''}',
      );
    }

    final keys = wavs.keys.toList()..sort();
    return keys
        .map((key) => _AudioLabPair(key: key, wav: wavs[key]!, lab: labs[key]!))
        .toList();
  }

  Future<String> _runSingleAlignment(
    _AudioLabPair pair,
    String outputPath,
    int refinementSteps,
  ) async {
    if (Platform.isAndroid) {
      return await _channel.invokeMethod<String>('align', {
            'wavPath': pair.wav.path,
            'labPath': pair.lab.path,
            'modelPath': _modelPath,
            'configPath': _configPath,
            'outputPath': outputPath,
            'steps': refinementSteps,
          }) ??
          '';
    }
    if (Platform.isLinux) {
      final executableDir = File(Platform.resolvedExecutable).parent;
      final engine = File('${executableDir.path}/VocAlign-engine');
      if (!engine.existsSync()) {
        throw Exception(
          'The VocAlign Linux engine was not found beside the app. Download and extract the complete Linux app package.',
        );
      }
      final result = await Process.run(
        engine.path,
        [
          'align',
          '--wav', pair.wav.path,
          '--lab', pair.lab.path,
          '--model', _modelPath!,
          '--config', _configPath!,
          '--output', outputPath,
          '--steps', refinementSteps.toString(),
        ],
        runInShell: false,
      );
      if (result.exitCode != 0) {
        final message = (result.stderr as String).trim();
        throw Exception(message.isEmpty
            ? 'Alignment engine exited with code ${result.exitCode}.'
            : message);
      }
      return await File(outputPath).readAsString();
    }
    throw UnsupportedError('VocAlign alignment is currently supported on Android and Linux.');
  }

  Future<void> _alignZip() async {
    if (!_canAlign) return;
    final selectedSteps = _refinementSteps;
    setState(() {
      _busy = true;
      _error = null;
      _resultSummary = null;
      _status = 'Opening ZIP and finding matching files…';
    });

    Directory? workDirectory;
    try {
      final tempDir = await getTemporaryDirectory();
      workDirectory = Directory(
        '${tempDir.path}/vocalign-${DateTime.now().microsecondsSinceEpoch}',
      );
      final inputDirectory = Directory('${workDirectory.path}/files');
      await inputDirectory.create(recursive: true);
      await _extractInputZip(_zipPath!, inputDirectory);
      final pairs = await _findPairs(inputDirectory);

      var succeeded = 0;
      final failures = <String>[];
      for (var index = 0; index < pairs.length; index++) {
        final pair = pairs[index];
        if (!mounted) return;
        setState(() {
          _status = 'Aligning ${index + 1}/${pairs.length}: ${pair.key} · $selectedSteps refinement steps';
        });
        try {
          final tempOutput = File(
            '${workDirectory.path}/aligned-${index + 1}.lab',
          );
          final contents = await _runSingleAlignment(pair, tempOutput.path, selectedSteps);
          if (contents.trim().isEmpty) {
            throw Exception('The alignment engine returned an empty LAB.');
          }
          await pair.lab.writeAsString(contents, flush: true);
          succeeded++;
        } catch (e) {
          failures.add('${pair.key}: ${e.toString().replaceFirst('Exception: ', '')}');
        }
      }

      if (succeeded == 0) {
        throw Exception(
          'None of the ${pairs.length} pairs could be aligned. First error: ${failures.isEmpty ? 'Unknown alignment error.' : failures.first}',
        );
      }

      final report = StringBuffer()
        ..writeln('VocAlign alignment report')
        ..writeln('Successful: $succeeded/${pairs.length}')
        ..writeln('Refinement steps: $selectedSteps (step 1 is the full-clip pass; later steps re-align overlapping local windows)')
        ..writeln('Failed: ${failures.length}');
      if (failures.isNotEmpty) {
        report
          ..writeln()
          ..writeln('Files that were not aligned (their original LAB files were kept):');
        for (final failure in failures) {
          report.writeln('- $failure');
        }
      }
      await File('${inputDirectory.path}/VocAlign-report.txt')
          .writeAsString(report.toString(), flush: true);

      if (!mounted) return;
      setState(() => _status = 'Packing aligned files into a ZIP…');
      final outputZip = File(
        '${workDirectory.path}/${_baseName(_zipName ?? 'audio')}_aligned.zip',
      );
      final encoder = ZipFileEncoder();
      encoder.create(outputZip.path);
      await encoder.addDirectory(inputDirectory, includeDirName: false);
      await encoder.close();

      final saved = await FilePicker.saveFileFromStream(
        dialogTitle: 'Save aligned VocAlign ZIP',
        fileName: outputZip.uri.pathSegments.last,
        mimeType: 'application/zip',
        data: outputZip.openRead().map(Uint8List.fromList),
      );
      if (!mounted) return;
      setState(() {
        _resultSummary = '$succeeded of ${pairs.length} files aligned';
        _status = saved == null
            ? 'Alignment finished. ZIP export was cancelled.'
            : 'Finished. Aligned ZIP saved to ${saved.toString()}.';
        if (failures.isNotEmpty) {
          _status += ' See VocAlign-report.txt inside the ZIP for skipped files.';
        }
      });
    } on PlatformException catch (e) {
      final details = e.details;
      final trace = details is String
          ? details.split('\n').take(8).join('\n')
          : null;
      final diagnostic = e.message ?? e.code;
      _showError(trace == null || trace.isEmpty
          ? diagnostic
          : '$diagnostic\n\nDiagnostic trace:\n$trace');
    } catch (e) {
      _showError(e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (workDirectory != null && await workDirectory.exists()) {
        try {
          await workDirectory.delete(recursive: true);
        } catch (_) {
          // Temporary cleanup should not hide an alignment/export result.
        }
      }
      if (mounted) setState(() => _busy = false);
    }
  }

  String _baseName(String name) {
    final index = name.lastIndexOf('.');
    return index > 0 ? name.substring(0, index) : name;
  }

  void _showError(String message) {
    if (!mounted) return;
    setState(() {
      _error = message;
      _status = 'Something went wrong.';
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 20,
        title: Row(
          children: [
            Image.asset('assets/brand/vocalign-mark.png', width: 32, height: 32, filterQuality: FilterQuality.high),
            const SizedBox(width: 10),
            const Text('VocAlign', style: TextStyle(fontWeight: FontWeight.w800, letterSpacing: -0.4)),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'About VocAlign',
            onPressed: () => showAboutDialog(
              context: context,
              applicationName: 'VocAlign',
              applicationVersion: '0.2.9',
              applicationLegalese: 'A community Flutter frontend for SOFA singing forced alignment.',
              children: const [
                SizedBox(height: 12),
                Text('VocAlign can generate model-compatible Japanese phoneme LAB files from lyrics, then align them to singing audio.'),
              ],
            ),
            icon: const Icon(Icons.info_outline),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 28),
            children: [
              Text(
                'Singing phoneme alignment',
                style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.8,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Choose one ZIP containing matching WAV and untimed phoneme LAB files. VocAlign aligns every pair and returns one ZIP with the timed LAB files.',
                style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                  color: scheme.onSurfaceVariant,
                  height: 1.45,
                ),
              ),
              const SizedBox(height: 22),
              _ModelCard(
                ready: _modelReady,
                modelName: _modelReady ? 'SOFA ONNX model installed' : 'No SOFA model installed',
                configName: _configPath == null ? 'Matching config.yaml not installed' : 'config.yaml installed',
                onModel: () => _installModelFile(isModel: true),
                onConfig: () => _installModelFile(isModel: false),
              ),
              const SizedBox(height: 16),
              LyricsToLabCard(configPath: _configPath),
              const SizedBox(height: 16),
              Text(
                'INPUT PACKAGE',
                style: Theme.of(context).textTheme.labelLarge?.copyWith(
                  letterSpacing: 1.2,
                  color: scheme.primary,
                ),
              ),
              const SizedBox(height: 10),
              _FileCard(
                icon: Icons.folder_zip_rounded,
                title: 'WAV + LAB ZIP',
                subtitle: _zipName ?? 'Choose a ZIP containing matching file pairs',
                selected: _zipPath != null,
                onTap: _busy ? null : _pickZip,
              ),
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: const Color(0xFF1A1C26),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('ZIP example', style: TextStyle(color: scheme.onSurfaceVariant, fontWeight: FontWeight.w700, fontSize: 12)),
                    const SizedBox(height: 8),
                    const Text(
                      'song1.wav\nsong1.lab\nsong2.wav\nsong2.lab',
                      style: TextStyle(fontFamily: 'monospace', height: 1.5),
                    ),
                    const SizedBox(height: 7),
                    Text(
                      'Each WAV must have a .lab with the same name. LAB files should contain untimed DiffSinger-style phoneme tokens.',
                      style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12, height: 1.4),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              Card(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(Icons.tune_rounded, color: scheme.primary),
                          const SizedBox(width: 10),
                          const Expanded(
                            child: Text(
                              'REFINEMENT STEPS',
                              style: TextStyle(fontWeight: FontWeight.w800, letterSpacing: 1.0),
                            ),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
                            decoration: BoxDecoration(
                              color: scheme.primaryContainer,
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Text(
                              '$_refinementSteps / 10',
                              style: TextStyle(color: scheme.onPrimaryContainer, fontWeight: FontWeight.w800),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'Each extra step runs SOFA again on overlapping audio windows guided by the previous timing result.',
                        style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12, height: 1.4),
                      ),
                      Slider(
                        value: _refinementSteps.toDouble(),
                        min: 1,
                        max: 10,
                        divisions: 9,
                        label: '$_refinementSteps steps',
                        onChanged: _busy
                            ? null
                            : (value) => setState(() => _refinementSteps = value.round()),
                      ),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text('Faster', style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 11)),
                          Text('More refinement · longer processing', style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 11)),
                        ],
                      ),
                      const SizedBox(height: 5),
                      Text(
                        '1 = initial full-clip pass only. 2–10 = total passes (one initial pass plus 1–9 local refinements). Higher values take longer and do not guarantee better timings.',
                        style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 11, height: 1.35),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: _canAlign ? _alignZip : null,
                icon: _busy
                    ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.align_horizontal_left_rounded),
                label: Text(_busy ? 'Working…' : 'Align ZIP and export'),
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(54),
                  textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                ),
              ),
              const SizedBox(height: 14),
              _StatusCard(status: _status, error: _error, busy: _busy),
              if (_resultSummary != null) ...[
                const SizedBox(height: 14),
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: const Color(0xFF172A25),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.check_circle_rounded, color: Colors.greenAccent),
                      const SizedBox(width: 10),
                      Expanded(child: Text(_resultSummary!, style: const TextStyle(fontWeight: FontWeight.w700))),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 22),
              Text(
                'The returned ZIP keeps the WAV files and replaces each successfully aligned LAB with its timed version.',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ModelCard extends StatelessWidget {
  const _ModelCard({required this.ready, required this.modelName, required this.configName, required this.onModel, required this.onConfig});
  final bool ready;
  final String modelName;
  final String configName;
  final VoidCallback onModel;
  final VoidCallback onConfig;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(Icons.memory_rounded, color: ready ? Colors.greenAccent : scheme.primary),
            const SizedBox(width: 10),
            Expanded(child: Text('ALIGNMENT MODEL', style: Theme.of(context).textTheme.labelLarge?.copyWith(letterSpacing: 1.1))),
            Icon(ready ? Icons.check_circle_rounded : Icons.warning_amber_rounded, color: ready ? Colors.greenAccent : Colors.amber),
          ]),
          const SizedBox(height: 12),
          Text(modelName, style: const TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(height: 3),
          Text(configName, style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12)),
          const SizedBox(height: 14),
          Row(children: [
            Expanded(child: OutlinedButton.icon(onPressed: onModel, icon: const Icon(Icons.upload_file), label: const Text('Choose ONNX'))),
            const SizedBox(width: 10),
            Expanded(child: OutlinedButton.icon(onPressed: onConfig, icon: const Icon(Icons.settings_suggest), label: const Text('Choose config'))),
          ]),
        ]),
      ),
    );
  }
}

class _FileCard extends StatelessWidget {
  const _FileCard({required this.icon, required this.title, required this.subtitle, required this.selected, required this.onTap});
  final IconData icon;
  final String title;
  final String subtitle;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
          child: Row(children: [
            Container(width: 44, height: 44, decoration: BoxDecoration(color: scheme.primaryContainer, borderRadius: BorderRadius.circular(12)), child: Icon(icon, color: scheme.onPrimaryContainer)),
            const SizedBox(width: 13),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
              const SizedBox(height: 4),
              Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12)),
            ])),
            const SizedBox(width: 8),
            Icon(selected ? Icons.check_circle : Icons.add_circle_outline, color: selected ? Colors.greenAccent : scheme.primary),
          ]),
        ),
      ),
    );
  }
}

class _StatusCard extends StatelessWidget {
  const _StatusCard({required this.status, required this.error, required this.busy});
  final String status;
  final String? error;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final hasError = error != null;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: hasError ? const Color(0xFF351D25) : const Color(0xFF1A1C26),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(hasError ? Icons.error_outline : Icons.info_outline, color: hasError ? Colors.redAccent : scheme.primary),
        const SizedBox(width: 10),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(status, style: const TextStyle(fontWeight: FontWeight.w600)),
          if (hasError) ...[
            const SizedBox(height: 5),
            SelectableText(error!, style: const TextStyle(fontSize: 12, height: 1.4)),
          ],
        ])),
        if (busy) const Padding(padding: EdgeInsets.only(left: 8, top: 3), child: SizedBox(width: 15, height: 15, child: CircularProgressIndicator(strokeWidth: 2))),
      ]),
    );
  }
}
