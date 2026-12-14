import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

void main() => runApp(const VocalignApp());

class VocalignApp extends StatelessWidget {
  const VocalignApp({super.key});

  @override
  Widget build(BuildContext context) {
    const seed = Color(0xFF8B80F9);
    return MaterialApp(
      title: 'Vocalign',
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

class AlignmentPage extends StatefulWidget {
  const AlignmentPage({super.key});

  @override
  State<AlignmentPage> createState() => _AlignmentPageState();
}

class _AlignmentPageState extends State<AlignmentPage> {
  static const _channel = MethodChannel('com.vocalign/sofa');

  String? _wavPath;
  String? _labPath;
  String? _wavName;
  String? _labName;
  String? _outputText;
  String? _outputName;
  String? _modelPath;
  String? _configPath;
  bool _busy = false;
  String _status = 'Install a SOFA ONNX model to get started.';
  String? _error;

  bool get _modelReady =>
      _modelPath != null && _configPath != null &&
      File(_modelPath!).existsSync() && File(_configPath!).existsSync();

  bool get _canAlign =>
      !_busy && _modelReady && _wavPath != null && _labPath != null;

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


  Future<String> _materializePickedFile(PlatformFile picked, String folder, String suffix) async {
    final sourcePath = picked.path;
    if (sourcePath != null && File(sourcePath).existsSync()) return sourcePath;
    final tempDir = await getTemporaryDirectory();
    final targetDir = Directory('${tempDir.path}/$folder');
    await targetDir.create(recursive: true);
    final target = File('${targetDir.path}/${DateTime.now().microsecondsSinceEpoch}.$suffix');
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
      final picked = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: isModel ? ['onnx'] : ['yaml', 'yml'],
      );
      if (picked == null) return;
      final dir = await getApplicationSupportDirectory();
      final modelDir = Directory('${dir.path}/sofa');
      await modelDir.create(recursive: true);
      final destination = File(
        '${modelDir.path}/${isModel ? 'model.onnx' : 'config.yaml'}',
      );
      // Copy from the picked file path when possible. This streams large ONNX
      // files to disk instead of loading the whole model into Dart memory.
      if (picked.path != null && File(picked.path!).existsSync()) {
        final source = File(picked.path!);
        if (await source.length() == 0) throw Exception('The selected file is empty.');
        await source.copy(destination.path);
      } else {
        final copiedPath = await _materializePickedFile(
          picked, 'vocalign-model-import', isModel ? 'onnx' : 'yaml',
        );
        final source = File(copiedPath);
        if (await source.length() == 0) throw Exception('The selected file is empty.');
        await source.copy(destination.path);
      }
      if (!mounted) return;
      setState(() {
        if (isModel) {
          _modelPath = destination.path;
        } else {
          _configPath = destination.path;
        }
        _status = isModel
            ? 'ONNX model installed. Add its matching config.yaml too.'
            : 'SOFA config installed.';
        _error = null;
      });
    } catch (e) {
      _showError('Could not install model file: $e');
    }
  }

  Future<void> _pickAudio() async {
    try {
      final file = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: ['wav'],
      );
      if (file == null) return;
      final path = await _materializePickedFile(file, 'vocalign-inputs', 'wav');
      if (!mounted) return;
      setState(() {
        _wavPath = path;
        _wavName = file.name;
        _outputText = null;
        _status = 'Audio selected.';
        _error = null;
      });
    } catch (e) {
      _showError('Could not open the WAV file: $e');
    }
  }

  Future<void> _pickLab() async {
    try {
      final file = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: ['lab', 'txt'],
      );
      if (file == null) return;
      final path = await _materializePickedFile(file, 'vocalign-inputs', 'lab');
      if (!mounted) return;
      setState(() {
        _labPath = path;
        _labName = file.name;
        _outputText = null;
        _status = 'Untimed phoneme label selected.';
        _error = null;
      });
    } catch (e) {
      _showError('Could not open the LAB file: $e');
    }
  }

  Future<void> _align() async {
    if (!_canAlign) return;
    setState(() {
      _busy = true;
      _error = null;
      _outputText = null;
      _status = 'Preparing audio and phonemes…';
    });

    try {
      final tempDir = await getTemporaryDirectory();
      final outputPath = '${tempDir.path}/vocalign-${DateTime.now().microsecondsSinceEpoch}.lab';
      String contents;

      if (Platform.isAndroid) {
        setState(() => _status = 'Running SOFA locally on this device…');
        contents = await _channel.invokeMethod<String>('align', {
          'wavPath': _wavPath,
          'labPath': _labPath,
          'modelPath': _modelPath,
          'configPath': _configPath,
          'outputPath': outputPath,
        }) ?? '';
      } else if (Platform.isLinux) {
        setState(() => _status = 'Running the local SOFA engine…');
        final executableDir = File(Platform.resolvedExecutable).parent;
        final engine = File('${executableDir.path}/vocalign-engine');
        if (!engine.existsSync()) {
          throw Exception('The Vocalign Linux engine was not found beside the app. Re-download the complete Linux build artifact.');
        }
        final result = await Process.run(
          engine.path,
          [
            'align',
            '--wav', _wavPath!,
            '--lab', _labPath!,
            '--model', _modelPath!,
            '--config', _configPath!,
            '--output', outputPath,
          ],
          runInShell: false,
        );
        if (result.exitCode != 0) {
          throw Exception((result.stderr as String).trim().isEmpty
              ? 'Alignment engine exited with code ${result.exitCode}.'
              : (result.stderr as String).trim());
        }
        contents = await File(outputPath).readAsString();
      } else {
        throw UnsupportedError('Vocalign alignment is currently supported on Android and Linux.');
      }

      if (contents.trim().isEmpty) throw Exception('SOFA returned an empty label file.');
      if (!mounted) return;
      setState(() {
        _outputText = contents;
        _outputName = '${_baseName(_wavName ?? 'aligned')}.lab';
        _status = 'Alignment finished. Review the timed LAB before using it.';
      });
    } on PlatformException catch (e) {
      _showError(e.message ?? e.code);
    } catch (e) {
      _showError(e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _baseName(String name) {
    final index = name.lastIndexOf('.');
    return index > 0 ? name.substring(0, index) : name;
  }

  Future<void> _saveOutput() async {
    final contents = _outputText;
    if (contents == null) return;
    try {
      final saved = await FilePicker.saveFile(
        dialogTitle: 'Save timed phoneme LAB',
        fileName: _outputName ?? 'aligned.lab',
        bytes: Uint8List.fromList(utf8.encode(contents)),
      );
      if (!mounted) return;
      if (saved != null) {
        setState(() => _status = 'Saved timed LAB: $saved');
      }
    } catch (e) {
      _showError('Could not save output: $e');
    }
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
        title: const Row(
          children: [
            Icon(Icons.graphic_eq_rounded, size: 27),
            SizedBox(width: 10),
            Text('Vocalign', style: TextStyle(fontWeight: FontWeight.w800, letterSpacing: -0.4)),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'About Vocalign',
            onPressed: () => showAboutDialog(
              context: context,
              applicationName: 'Vocalign',
              applicationVersion: '0.1.0',
              applicationLegalese: 'A community Flutter frontend for SOFA singing forced alignment.',
              children: const [
                SizedBox(height: 12),
                Text('Vocalign aligns an existing phoneme sequence to a singing WAV. It does not generate phonemes from lyrics or synthesize vocals.'),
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
                'Give SOFA a WAV and an untimed phoneme LAB. Vocalign estimates when each phoneme is sung — entirely on your device.',
                style: Theme.of(context).textTheme.bodyLarge?.copyWith(color: scheme.onSurfaceVariant, height: 1.45),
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
              Text('INPUT FILES', style: Theme.of(context).textTheme.labelLarge?.copyWith(letterSpacing: 1.2, color: scheme.primary)),
              const SizedBox(height: 10),
              _FileCard(
                icon: Icons.graphic_eq_rounded,
                title: 'Singing audio',
                subtitle: _wavName ?? 'Choose a PCM WAV file',
                selected: _wavPath != null,
                onTap: _busy ? null : _pickAudio,
              ),
              const SizedBox(height: 10),
              _FileCard(
                icon: Icons.subtitles_rounded,
                title: 'Untimed phoneme LAB',
                subtitle: _labName ?? 'Choose a phoneme sequence (no timestamps)',
                selected: _labPath != null,
                onTap: _busy ? null : _pickLab,
              ),
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: _canAlign ? _align : null,
                icon: _busy
                    ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.align_horizontal_left_rounded),
                label: Text(_busy ? 'Aligning…' : 'Align phonemes'),
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(54),
                  textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                ),
              ),
              const SizedBox(height: 14),
              _StatusCard(status: _status, error: _error, busy: _busy),
              if (_outputText != null) ...[
                const SizedBox(height: 18),
                Row(
                  children: [
                    Expanded(child: Text('TIMED LAB OUTPUT', style: Theme.of(context).textTheme.labelLarge?.copyWith(letterSpacing: 1.2, color: scheme.primary))),
                    Text('${_outputText!.trim().split('\n').length} intervals', style: Theme.of(context).textTheme.labelMedium?.copyWith(color: scheme.onSurfaceVariant)),
                  ],
                ),
                const SizedBox(height: 9),
                Container(
                  constraints: const BoxConstraints(maxHeight: 260),
                  decoration: BoxDecoration(
                    color: const Color(0xFF0C0D12),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.4)),
                  ),
                  padding: const EdgeInsets.all(14),
                  child: SingleChildScrollView(
                    child: SelectableText(
                      _outputText!,
                      style: const TextStyle(fontFamily: 'monospace', fontSize: 12.5, height: 1.5),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                FilledButton.tonalIcon(
                  onPressed: _saveOutput,
                  icon: const Icon(Icons.save_alt_rounded),
                  label: const Text('Save timed LAB'),
                  style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)),
                ),
              ],
              const SizedBox(height: 24),
              Text(
                'Vocalign uses SOFA for alignment. It does not train models, export ONNX files, or replace DiffSinger.',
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
