import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:kuroshiro/kuroshiro.dart';
import 'package:path_provider/path_provider.dart';
import 'package:yaml/yaml.dart';

/// UI and conversion pipeline for Japanese lyrics -> untimed SOFA LAB files.
///
/// Output tokens are checked against the selected model's config.yaml vocabulary.
/// No timestamps or SP tokens are written here; the existing SOFA engine inserts
/// SP boundaries when it reads the untimed LAB sequence.
class LyricsToLabCard extends StatefulWidget {
  const LyricsToLabCard({super.key, required this.configPath});

  final String? configPath;

  @override
  State<LyricsToLabCard> createState() => _LyricsToLabCardState();
}

class _LyricsToLabCardState extends State<LyricsToLabCard> {
  static const int _maxZipExpandedBytes = 4 * 1024 * 1024 * 1024;
  static const int _maxZipEntries = 5000;

  final _lyricsController = TextEditingController();
  final _outputNameController = TextEditingController(text: 'lyrics.lab');
  final _previewController = TextEditingController();
  late final Future<Kuroshiro> _readingEngine = _createReadingEngine();

  String? _txtName;
  String? _zipPath;
  String? _zipName;
  bool _busy = false;
  bool _showPreview = false;
  String _status = 'Paste lyrics, import a TXT file, or import a ZIP of TXT files.';
  String? _error;

  Future<Kuroshiro> _createReadingEngine() async {
    final engine = Kuroshiro();
    await engine.init();
    return engine;
  }

  @override
  void dispose() {
    _lyricsController.dispose();
    _outputNameController.dispose();
    _previewController.dispose();
    super.dispose();
  }

  bool get _configReady =>
      widget.configPath != null && File(widget.configPath!).existsSync();

  Future<Map<String, int>> _loadVocabulary() async {
    if (!_configReady) {
      throw const FormatException(
        'Install the matching SOFA config.yaml before generating phonemes.',
      );
    }
    final decoded = loadYaml(
      await File(widget.configPath!).readAsString(encoding: utf8),
    );
    if (decoded is! YamlMap && decoded is! Map) {
      throw const FormatException('The selected config.yaml is not a YAML mapping.');
    }
    final config = decoded as Map;
    final rawVocab = config['vocab'];
    if (rawVocab is! Map) {
      throw const FormatException('config.yaml does not contain a SOFA vocab mapping.');
    }
    final vocab = <String, int>{};
    for (final entry in rawVocab.entries) {
      final token = entry.key.toString();
      if (token == '<vocab_size>') continue;
      final id = entry.value;
      if (id is num) vocab[token] = id.toInt();
    }
    if (vocab.isEmpty || !vocab.containsKey('SP')) {
      throw const FormatException('The selected model vocabulary is empty or has no SP token.');
    }
    if (vocab['SP'] != 0) {
      throw const FormatException('This SOFA model must assign SP to vocabulary ID 0.');
    }
    return vocab;
  }

  Future<void> _pickTxt() async {
    try {
      final picked = await FilePicker.pickFile(type: FileType.any);
      if (picked == null) return;
      if (!picked.name.toLowerCase().endsWith('.txt')) {
        throw const FormatException('Please select a .txt lyrics file.');
      }
      final bytes = await _readPickedBytes(picked);
      final text = _decodeText(bytes);
      if (!mounted) return;
      setState(() {
        _txtName = picked.name;
        _zipPath = null;
        _zipName = null;
        _lyricsController.text = text;
        _outputNameController.text = '${_baseName(picked.name)}.lab';
        _previewController.clear();
        _showPreview = false;
        _error = null;
        _status = 'Loaded ${picked.name}. The exported LAB will keep this filename.';
      });
    } catch (e) {
      _setError(_cleanError(e));
    }
  }

  Future<void> _pickTxtZip() async {
    try {
      final picked = await FilePicker.pickFile(type: FileType.any);
      if (picked == null) return;
      if (!picked.name.toLowerCase().endsWith('.zip')) {
        throw const FormatException('Please select a .zip containing .txt lyrics files.');
      }
      final path = await _materializePickedFile(picked, 'vocalign-lyrics-input', 'zip');
      if (!mounted) return;
      setState(() {
        _zipPath = path;
        _zipName = picked.name;
        _txtName = null;
        _lyricsController.clear();
        _previewController.clear();
        _showPreview = false;
        _error = null;
        _status = 'Loaded ${picked.name}. Every .txt entry will become a matching .lab entry.';
      });
    } catch (e) {
      _setError(_cleanError(e));
    }
  }

  Future<Uint8List> _readPickedBytes(PlatformFile picked) async {
    final path = picked.path;
    if (path != null && await File(path).exists()) {
      return await File(path).readAsBytes();
    }
    final builder = BytesBuilder(copy: false);
    await for (final chunk in picked.readAsByteStream()) {
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  Future<String> _materializePickedFile(
    PlatformFile picked,
    String folder,
    String suffix,
  ) async {
    final path = picked.path;
    if (path != null && await File(path).exists()) return path;
    final temp = await getTemporaryDirectory();
    final dir = Directory('${temp.path}/$folder');
    await dir.create(recursive: true);
    final file = File('${dir.path}/${DateTime.now().microsecondsSinceEpoch}.$suffix');
    await file.writeAsBytes(await _readPickedBytes(picked), flush: true);
    return file.path;
  }

  String _decodeText(List<int> bytes) {
    var text = utf8.decode(bytes, allowMalformed: false);
    if (text.startsWith('\uFEFF')) text = text.substring(1);
    return text.replaceAll('\r\n', '\n').replaceAll('\r', '\n').trim();
  }

  String _baseName(String name) {
    final slash = name.replaceAll('\\', '/').split('/').last;
    final dot = slash.lastIndexOf('.');
    return dot > 0 ? slash.substring(0, dot) : slash;
  }

  String? _safeEntryName(String rawName) {
    final normalized = rawName.replaceAll('\\', '/');
    if (normalized.isEmpty ||
        normalized.startsWith('/') ||
        RegExp(r'^[A-Za-z]:').hasMatch(normalized)) {
      return null;
    }
    final parts = normalized.split('/').where((part) => part.isNotEmpty).toList();
    if (parts.isEmpty || parts.any((part) => part == '.' || part == '..')) return null;
    return parts.join('/');
  }

  Future<String> _toHiragana(String source) async {
    final trimmed = source.trim();
    if (trimmed.isEmpty) throw const FormatException('Enter some lyrics first.');
    final hasJapaneseScript = RegExp(r'[\u3040-\u30ff\u3400-\u9fff]').hasMatch(trimmed);
    if (!hasJapaneseScript) return JapaneseG2p.romajiToHiragana(trimmed);

    final engine = await _readingEngine;
    var kana = await engine.convert(trimmed, to: ConvertTo.hiragana);
    // Let users mix kanji/kana with romaji in the same lyrics field.
    kana = kana.replaceAllMapped(
      RegExp(r"[A-Za-zāīūēōĀĪŪĒŌ']+"),
      (match) => JapaneseG2p.romajiToHiragana(match.group(0)!),
    );
    return kana;
  }

  Future<List<String>> _convertText(String lyrics, Map<String, int> vocab) async {
    final kana = await _toHiragana(lyrics);
    return JapaneseG2p.kanaToModelTokens(kana, vocab);
  }

  Future<void> _generatePreview() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
      _status = 'Resolving Japanese readings and converting to the selected model vocabulary…';
      _showPreview = false;
    });
    try {
      final vocab = await _loadVocabulary();
      final tokens = await _convertText(_lyricsController.text, vocab);
      if (!mounted) return;
      setState(() {
        _previewController.text = tokens.join(' ');
        _showPreview = true;
        _status = 'Generated ${tokens.length} model-compatible phoneme tokens. Review or edit before exporting.';
      });
    } catch (e) {
      _setError(_cleanError(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _exportSingleLab() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
      _status = 'Validating and exporting the LAB file…';
    });
    try {
      final vocab = await _loadVocabulary();
      final preview = _previewController.text.trim();
      if (preview.isEmpty) throw const FormatException('There are no phoneme tokens to export.');
      final tokens = preview.split(RegExp(r'\s+'));
      _validateTokens(tokens, vocab);
      var name = _outputNameController.text.trim();
      if (name.isEmpty) name = _txtName == null ? 'lyrics.lab' : '${_baseName(_txtName!)}.lab';
      if (!name.toLowerCase().endsWith('.lab')) name = '$name.lab';
      final temp = await getTemporaryDirectory();
      final file = File('${temp.path}/vocalign-${DateTime.now().microsecondsSinceEpoch}.lab');
      await file.writeAsString('${tokens.join(' ')}\n', encoding: utf8, flush: true);
      final saved = await FilePicker.saveFileFromStream(
        dialogTitle: 'Save untimed phoneme LAB',
        fileName: name,
        mimeType: 'text/plain',
        data: file.openRead().map(Uint8List.fromList),
      );
      if (!mounted) return;
      setState(() {
        _status = saved == null
            ? 'LAB export cancelled.'
            : 'Exported ${saved.toString()}. It is ready to use with a matching WAV file.';
      });
    } catch (e) {
      _setError(_cleanError(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _convertTxtZip() async {
    final zipPath = _zipPath;
    if (zipPath == null || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
      _status = 'Reading TXT files and generating LAB files…';
    });
    Directory? work;
    try {
      final vocab = await _loadVocabulary();
      final temp = await getTemporaryDirectory();
      work = Directory('${temp.path}/vocalign-lyrics-${DateTime.now().microsecondsSinceEpoch}');
      final sourceDir = Directory('${work.path}/source');
      final outputDir = Directory('${work.path}/labs');
      await sourceDir.create(recursive: true);
      await outputDir.create(recursive: true);
      await _extractTxtZip(zipPath, sourceDir);

      final txtFiles = <File>[];
      await for (final entity in sourceDir.list(recursive: true, followLinks: false)) {
        if (entity is File && entity.path.toLowerCase().endsWith('.txt')) txtFiles.add(entity);
      }
      txtFiles.sort((a, b) => a.path.compareTo(b.path));
      if (txtFiles.isEmpty) throw const FormatException('The ZIP contains no .txt files.');

      var succeeded = 0;
      final failures = <String>[];
      for (final txt in txtFiles) {
        final relative = txt.path.substring(sourceDir.path.length + 1).replaceAll('\\', '/');
        final labRelative = '${relative.substring(0, relative.length - 4)}.lab';
        try {
          final lyrics = _decodeText(await txt.readAsBytes());
          final tokens = await _convertText(lyrics, vocab);
          final destination = File('${outputDir.path}/$labRelative');
          await destination.parent.create(recursive: true);
          await destination.writeAsString('${tokens.join(' ')}\n', encoding: utf8, flush: true);
          succeeded++;
        } catch (e) {
          failures.add('$relative: ${_cleanError(e)}');
        }
        if (mounted) {
          setState(() => _status = 'Converted $succeeded/${txtFiles.length} TXT files…');
        }
      }
      if (succeeded == 0) {
        throw FormatException('No LAB files were generated. First error: ${failures.isEmpty ? 'Unknown conversion error.' : failures.first}');
      }
      if (failures.isNotEmpty) {
        final report = File('${outputDir.path}/VocAlign-Lyrics-Report.txt');
        await report.writeAsString(
          'VocAlign lyrics conversion report\nConverted: $succeeded/${txtFiles.length}\nFailed: ${failures.length}\n\n${failures.join('\n')}\n',
          encoding: utf8,
          flush: true,
        );
      }
      final base = _baseName(_zipName ?? 'lyrics');
      final outputZip = File('${work.path}/${base}_labs.zip');
      final encoder = ZipFileEncoder()..create(outputZip.path);
      await encoder.addDirectory(outputDir, includeDirName: false);
      await encoder.close();
      final saved = await FilePicker.saveFileFromStream(
        dialogTitle: 'Save generated LAB ZIP',
        fileName: outputZip.uri.pathSegments.last,
        mimeType: 'application/zip',
        data: outputZip.openRead().map(Uint8List.fromList),
      );
      if (!mounted) return;
      setState(() {
        _status = saved == null
            ? 'Converted $succeeded/${txtFiles.length} files. ZIP export cancelled.'
            : 'Exported $succeeded/${txtFiles.length} LAB files to ${saved.toString()}.';
        if (failures.isNotEmpty) _status += ' See VocAlign-Lyrics-Report.txt in the ZIP for skipped files.';
      });
    } catch (e) {
      _setError(_cleanError(e));
    } finally {
      if (work != null && await work.exists()) {
        try {
          await work.delete(recursive: true);
        } catch (_) {}
      }
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _extractTxtZip(String zipPath, Directory destination) async {
    final input = InputFileStream(zipPath);
    try {
      final decoded = ZipDecoder().decodeStream(input, verify: true, throwOnError: true);
      if (decoded.length > _maxZipEntries) {
        throw FormatException('The ZIP contains too many entries (limit: $_maxZipEntries).');
      }
      var expanded = 0;
      final seen = <String>{};
      for (final entry in decoded) {
        if (entry.isSymbolicLink) throw const FormatException('Symbolic links are not allowed in lyrics ZIPs.');
        final safe = _safeEntryName(entry.name);
        if (safe == null) throw FormatException('Unsafe ZIP path: ${entry.name}');
        if (!seen.add(safe.toLowerCase())) throw FormatException('Duplicate ZIP entry: $safe');
        if (!entry.isFile) continue;
        expanded += entry.size;
        if (expanded > _maxZipExpandedBytes) throw const FormatException('The ZIP expands beyond 4 GB.');
        final output = File('${destination.path}/$safe');
        await output.parent.create(recursive: true);
        final stream = OutputFileStream(output.path);
        try {
          entry.writeContent(stream);
        } finally {
          stream.closeSync();
        }
      }
    } finally {
      input.closeSync();
    }
  }

  void _validateTokens(List<String> tokens, Map<String, int> vocab) {
    final allowed = vocab.keys.toSet();
    final missing = tokens.where((token) => !allowed.contains(token)).toSet().toList();
    if (missing.isNotEmpty) {
      throw FormatException('These edited tokens are not in the selected SOFA vocabulary: ${missing.take(12).join(', ')}');
    }
  }

  String _cleanError(Object error) => error.toString().replaceFirst('FormatException: ', '').replaceFirst('Exception: ', '');

  void _setError(String message) {
    if (!mounted) return;
    setState(() {
      _error = message;
      _status = 'Lyrics conversion failed.';
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final batchMode = _zipPath != null;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(Icons.lyrics_rounded, color: scheme.primary),
            const SizedBox(width: 10),
            const Expanded(child: Text('LYRICS → LAB GENERATOR', style: TextStyle(fontWeight: FontWeight.w800, letterSpacing: 0.8))),
            if (_configReady)
              const Icon(Icons.check_circle_rounded, color: Colors.greenAccent)
            else
              const Icon(Icons.warning_amber_rounded, color: Colors.amber),
          ]),
          const SizedBox(height: 8),
          Text(
            _configReady
                ? 'Enter Japanese lyrics in kanji, hiragana, katakana, or romaji. VocAlign resolves readings and checks every output token against this model.'
                : 'Install the matching model.onnx and config.yaml above to enable model-aware phoneme generation.',
            style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12, height: 1.45),
          ),
          const SizedBox(height: 14),
          if (!batchMode) ...[
            TextField(
              controller: _lyricsController,
              minLines: 3,
              maxLines: 7,
              enabled: !_busy,
              onChanged: (_) {
                if (_showPreview) setState(() => _showPreview = false);
              },
              decoration: const InputDecoration(
                labelText: 'Lyrics',
                hintText: '例えば君が / きみのことが好き / kimi no koto ga suki',
                border: OutlineInputBorder(),
                alignLabelWithHint: true,
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _outputNameController,
              enabled: !_busy,
              decoration: const InputDecoration(
                labelText: 'Output LAB filename',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
            const SizedBox(height: 10),
          ] else ...[
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: scheme.surfaceContainerHighest, borderRadius: BorderRadius.circular(10)),
              child: Row(children: [
                const Icon(Icons.folder_zip_rounded),
                const SizedBox(width: 10),
                Expanded(child: Text(_zipName ?? 'TXT ZIP selected', maxLines: 2, overflow: TextOverflow.ellipsis)),
                IconButton(tooltip: 'Clear ZIP selection', onPressed: _busy ? null : () => setState(() { _zipPath = null; _zipName = null; }), icon: const Icon(Icons.close)),
              ]),
            ),
            const SizedBox(height: 8),
            Text('Folder paths and base filenames are preserved; each .txt becomes a .lab.', style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12)),
            const SizedBox(height: 10),
          ],
          Wrap(spacing: 8, runSpacing: 8, children: [
            OutlinedButton.icon(onPressed: _busy ? null : _pickTxt, icon: const Icon(Icons.description_outlined), label: const Text('Import .TXT')),
            OutlinedButton.icon(onPressed: _busy ? null : _pickTxtZip, icon: const Icon(Icons.folder_zip_outlined), label: const Text('Import TXT ZIP')),
            if (_txtName != null) Chip(avatar: const Icon(Icons.description, size: 16), label: Text(_txtName!, overflow: TextOverflow.ellipsis)),
          ]),
          if (_showPreview) ...[
            const SizedBox(height: 13),
            Text('PHONEME PREVIEW · EDITABLE', style: TextStyle(color: scheme.primary, fontWeight: FontWeight.w800, fontSize: 11, letterSpacing: 0.8)),
            const SizedBox(height: 7),
            TextField(
              controller: _previewController,
              minLines: 2,
              maxLines: 5,
              enabled: !_busy,
              decoration: const InputDecoration(border: OutlineInputBorder(), hintText: 'Space-separated SOFA phoneme tokens'),
              style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
            ),
          ],
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: !_configReady || _busy
                  ? null
                  : batchMode
                      ? _convertTxtZip
                      : _showPreview
                          ? _exportSingleLab
                          : _generatePreview,
              icon: _busy
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  : Icon(batchMode ? Icons.folder_zip_rounded : _showPreview ? Icons.save_alt_rounded : Icons.auto_fix_high_rounded),
              label: Text(_busy
                  ? 'Working…'
                  : batchMode
                      ? 'Convert TXT ZIP → LAB ZIP'
                      : _showPreview
                          ? 'Export .LAB'
                          : 'Generate phonemes'),
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
            ),
          ),
          const SizedBox(height: 10),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(11),
            decoration: BoxDecoration(
              color: _error == null ? scheme.surfaceContainerHighest : const Color(0xFF351D25),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Icon(_error == null ? Icons.info_outline : Icons.error_outline, size: 18, color: _error == null ? scheme.primary : Colors.redAccent),
              const SizedBox(width: 8),
              Expanded(child: Text(_error ?? _status, style: TextStyle(fontSize: 12, height: 1.4, color: _error == null ? scheme.onSurface : Colors.redAccent))),
            ]),
          ),
        ]),
      ),
    );
  }
}

/// Japanese kana/romaji G2P with model-vocabulary-aware token selection.
///
/// A complete mora token (for example `ga`) wins when present in the model;
/// otherwise the mora is decomposed into consonant + vowel phone tokens.
class JapaneseG2p {
  static const Map<String, String> _romaji = {
    'kya':'きゃ','kyu':'きゅ','kyo':'きょ','gya':'ぎゃ','gyu':'ぎゅ','gyo':'ぎょ',
    'sha':'しゃ','shu':'しゅ','sho':'しょ','ja':'じゃ','ju':'じゅ','jo':'じょ',
    'cha':'ちゃ','chu':'ちゅ','cho':'ちょ','nya':'にゃ','nyu':'にゅ','nyo':'にょ',
    'hya':'ひゃ','hyu':'ひゅ','hyo':'ひょ','bya':'びゃ','byu':'びゅ','byo':'びょ',
    'pya':'ぴゃ','pyu':'ぴゅ','pyo':'ぴょ','mya':'みゃ','myu':'みゅ','myo':'みょ',
    'rya':'りゃ','ryu':'りゅ','ryo':'りょ','dya':'ぢゃ','dyu':'ぢゅ','dyo':'ぢょ',
    'sya':'しゃ','syu':'しゅ','syo':'しょ','tya':'ちゃ','tyu':'ちゅ','tyo':'ちょ',
    'shi':'し','chi':'ち','tsu':'つ','fu':'ふ','ji':'じ','dzi':'ぢ',
    'kwa':'くぁ','kwi':'くぃ','kwe':'くぇ','kwo':'くぉ','gwa':'ぐぁ','gwi':'ぐぃ','gwe':'ぐぇ','gwo':'ぐぉ',
    'fa':'ふぁ','fi':'ふぃ','fe':'ふぇ','fo':'ふぉ','va':'ゔぁ','vi':'ゔぃ','vu':'ゔ','ve':'ゔぇ','vo':'ゔぉ',
    'ti':'てぃ','di':'でぃ','tu':'とぅ','du':'どぅ','wi':'うぃ','we':'うぇ','wo':'を',
    'ka':'か','ki':'き','ku':'く','ke':'け','ko':'こ','ga':'が','gi':'ぎ','gu':'ぐ','ge':'げ','go':'ご',
    'sa':'さ','si':'し','su':'す','se':'せ','so':'そ','za':'ざ','zi':'じ','zu':'ず','ze':'ぜ','zo':'ぞ',
    'ta':'た','te':'て','to':'と','da':'だ','de':'で','do':'ど',
    'na':'な','ni':'に','nu':'ぬ','ne':'ね','no':'の','ha':'は','hi':'ひ','hu':'ふ','he':'へ','ho':'ほ',
    'ba':'ば','bi':'び','bu':'ぶ','be':'べ','bo':'ぼ','pa':'ぱ','pi':'ぴ','pu':'ぷ','pe':'ぺ','po':'ぽ',
    'ma':'ま','mi':'み','mu':'む','me':'め','mo':'も','ya':'や','yu':'ゆ','yo':'よ',
    'ra':'ら','ri':'り','ru':'る','re':'れ','ro':'ろ','wa':'わ',
    'a':'あ','i':'い','u':'う','e':'え','o':'お',
  };

  static const Map<String, String> _kanaMora = {
    'あ':'a','い':'i','う':'u','え':'e','お':'o',
    'ぁ':'a','ぃ':'i','ぅ':'u','ぇ':'e','ぉ':'o',
    'か':'ka','き':'ki','く':'ku','け':'ke','こ':'ko','が':'ga','ぎ':'gi','ぐ':'gu','げ':'ge','ご':'go',
    'さ':'sa','し':'shi','す':'su','せ':'se','そ':'so','ざ':'za','じ':'ji','ず':'zu','ぜ':'ze','ぞ':'zo',
    'た':'ta','ち':'chi','つ':'tsu','て':'te','と':'to','だ':'da','ぢ':'ji','づ':'zu','で':'de','ど':'do',
    'な':'na','に':'ni','ぬ':'nu','ね':'ne','の':'no','は':'ha','ひ':'hi','ふ':'fu','へ':'he','ほ':'ho',
    'ば':'ba','び':'bi','ぶ':'bu','べ':'be','ぼ':'bo','ぱ':'pa','ぴ':'pi','ぷ':'pu','ぺ':'pe','ぽ':'po',
    'ま':'ma','み':'mi','む':'mu','め':'me','も':'mo','や':'ya','ゆ':'yu','よ':'yo',
    'ら':'ra','り':'ri','る':'ru','れ':'re','ろ':'ro','わ':'wa','ゐ':'wi','ゑ':'we','を':'o','ゔ':'vu',
    'きゃ':'kya','きゅ':'kyu','きょ':'kyo','ぎゃ':'gya','ぎゅ':'gyu','ぎょ':'gyo',
    'ぢゃ':'ja','ぢゅ':'ju','ぢょ':'jo','じゃ':'ja','じゅ':'ju','じょ':'jo',
    'しゃ':'sha','しゅ':'shu','しょ':'sho',
    'ちゃ':'cha','ちゅ':'chu','ちょ':'cho','にゃ':'nya','にゅ':'nyu','にょ':'nyo',
    'ひゃ':'hya','ひゅ':'hyu','ひょ':'hyo','びゃ':'bya','びゅ':'byu','びょ':'byo',
    'ぴゃ':'pya','ぴゅ':'pyu','ぴょ':'pyo','みゃ':'mya','みゅ':'myu','みょ':'myo',
    'りゃ':'rya','りゅ':'ryu','りょ':'ryo','ふぁ':'fa','ふぃ':'fi','ふぇ':'fe','ふぉ':'fo',
    'てぃ':'ti','でぃ':'di','とぅ':'tu','どぅ':'du','うぃ':'wi','うぇ':'we','くぁ':'kwa','ぐぁ':'gwa',
  };

  // SOFA configs may use plain phoneme labels or stress-marked ARPABET.
  // Include all three ARPABET stress levels (0/1/2); omitting e.g. AA1
  // makes a Japanese `a` vowel fail even when the installed model supports it.
  static const Map<String, List<String>> _vowels = {
    'a': [
      'a', 'aa', 'ah', 'AA',
      'AA0', 'AA1', 'AA2', 'AH0', 'AH1', 'AH2',
    ],
    'i': [
      'i', 'iy', 'ih', 'IY',
      'IY0', 'IY1', 'IY2', 'IH0', 'IH1', 'IH2',
    ],
    'u': [
      'u', 'uw', 'uh', 'UW',
      'UW0', 'UW1', 'UW2', 'UH0', 'UH1', 'UH2',
    ],
    'e': [
      'e', 'eh', 'ey', 'EH',
      'EH0', 'EH1', 'EH2', 'EY0', 'EY1', 'EY2',
    ],
    'o': [
      'o', 'ow', 'ao', 'OW',
      'OW0', 'OW1', 'OW2', 'AO0', 'AO1', 'AO2',
    ],
  };

  static const Map<String, List<String>> _consonants = {
    'k':['k','K'],'g':['g','G'],'s':['s','S'],'sh':['sh','SH'],'z':['z','Z'],
    'j':['j','jh','JH'],'ch':['ch','CH'],'ts':['ts','TS'],'t':['t','T'],'d':['d','D'],
    'n':['n','N','ng','NG'],'h':['h','hh','HH'],'f':['f','F'],'b':['b','B'],'p':['p','P'],
    'm':['m','M'],'y':['y','Y'],'r':['r','R'],'w':['w','W'],'v':['v','V'],
  };

  static String romajiToHiragana(String input) {
    var text = input.toLowerCase()
        .replaceAll('ā','aa').replaceAll('ī','ii').replaceAll('ū','uu')
        .replaceAll('ē','ee').replaceAll('ō','ou');
    final keys = _romaji.keys.toList()..sort((a, b) => b.length.compareTo(a.length));
    final output = StringBuffer();
    var i = 0;
    while (i < text.length) {
      final char = text[i];
      if (RegExp(r'\s').hasMatch(char) || RegExp(r'[、。,.!?！？:;"“”()（）\-]').hasMatch(char)) {
        i++;
        continue;
      }
      if (char == "'") { i++; continue; }
      if (char == 'n') {
        final next = i + 1 < text.length ? text[i + 1] : '';
        final next2 = i + 2 < text.length ? text[i + 2] : '';
        if (next == "'") { output.write('ん'); i += 2; continue; }
        if (next == 'n' && next2.isEmpty) {
          output.write('ん'); i += 2; continue;
        }
        if (next == 'n' && 'aiueo'.contains(next2)) {
          output.write('ん'); i++; continue;
        }
        if (next.isEmpty || (!'aiueo'.contains(next) && next != 'y')) {
          output.write('ん'); i++; continue;
        }
      }
      if (i + 1 < text.length && char == text[i + 1] && RegExp(r'[bcdfghjklmpqrstvwxyz]').hasMatch(char) && char != 'n') {
        output.write('っ');
        i++;
        continue;
      }
      String? matched;
      for (final key in keys) {
        if (text.startsWith(key, i)) { matched = key; break; }
      }
      if (matched == null) {
        final snippetEnd = i + 4 < text.length ? i + 4 : text.length;
        throw FormatException('Cannot interpret romaji near "${text.substring(i, snippetEnd)}". Check the spelling or enter kana.');
      }
      output.write(_romaji[matched]);
      i += matched.length;
    }
    return output.toString();
  }

  static List<String> kanaToModelTokens(String kana, Map<String, int> vocab) {
    final lower = <String, String>{};
    for (final token in vocab.keys) { lower.putIfAbsent(token.toLowerCase(), () => token); }
    String? find(List<String> candidates) {
      for (final candidate in candidates) {
        if (vocab.containsKey(candidate)) return candidate;
        final found = lower[candidate.toLowerCase()];
        if (found != null) return found;
      }
      return null;
    }

    final runes = kana.runes.toList();
    final morae = <String>[];
    for (var i = 0; i < runes.length; i++) {
      final char = String.fromCharCode(runes[i]);
      if (char == 'っ') { morae.add('__geminate__'); continue; }
      if (char == 'ー') { morae.add('__long__'); continue; }
      if (char == 'ん') { morae.add('n'); continue; }
      if (RegExp(r'[\s、。,.!?！？:;"“”()（）「」『』\[\]{}]').hasMatch(char)) continue;
      final next = i + 1 < runes.length ? String.fromCharCode(runes[i + 1]) : '';
      final pair = '$char$next';
      if (_kanaMora.containsKey(pair)) { morae.add(_kanaMora[pair]!); i++; continue; }
      if (_kanaMora.containsKey(char)) { morae.add(_kanaMora[char]!); continue; }
      if (RegExp(r'[0-9]').hasMatch(char)) continue;
      throw FormatException('Unrecognized kana character "$char" in the resolved reading.');
    }

    List<String> resolveMora(String mora, {bool forceSplit = false}) {
      if (mora == 'n') {
        final nasal = find(_consonants['n']!);
        if (nasal == null) throw const FormatException('The model vocabulary has no Japanese nasal phoneme (N/n).');
        return [nasal];
      }
      if (!forceSplit) {
        final direct = find([mora, mora.toUpperCase()]);
        if (direct != null) return [direct];
      }
      final vowel = mora.substring(mora.length - 1);
      final onset = mora.substring(0, mora.length - 1);
      final result = <String>[];
      if (onset.isNotEmpty) {
        final directOnset = find(_consonants[onset] ?? [onset, onset.toUpperCase()]);
        if (directOnset != null) {
          result.add(directOnset);
        } else if (onset.length > 1) {
          // Palatalized morae such as kya may be represented as k + y + a.
          for (final part in onset.split('')) {
            final phone = find(_consonants[part] ?? [part, part.toUpperCase()]);
            if (phone == null) throw FormatException('The model vocabulary cannot represent the consonant "$part" in "$mora".');
            result.add(phone);
          }
        } else {
          throw FormatException('The model vocabulary cannot represent the consonant "$onset" in "$mora".');
        }
      }
      final vowelPhone = find(_vowels[vowel] ?? [vowel, vowel.toUpperCase()]);
      if (vowelPhone == null) throw FormatException('The model vocabulary has no matching "$vowel" vowel for "$mora".');
      result.add(vowelPhone);
      return result;
    }

    final output = <String>[];
    var geminate = false;
    String? lastVowel;
    for (var i = 0; i < morae.length; i++) {
      final mora = morae[i];
      if (mora == '__geminate__') { geminate = true; continue; }
      if (mora == '__long__') {
        final token = lastVowel == null ? null : find(_vowels[lastVowel] ?? [lastVowel]);
        if (token != null) output.add(token);
        continue;
      }
      // Japanese spelling commonly writes long vowels as おう / えい (and
      // repeated vowels). Render these as a second copy of the spoken vowel.
      if (!geminate && mora.length == 1 && 'aiueo'.contains(mora) && lastVowel != null) {
        final extendsPrevious = mora == lastVowel ||
            (lastVowel == 'o' && mora == 'u') ||
            (lastVowel == 'e' && mora == 'i');
        if (extendsPrevious) {
          final token = find(_vowels[lastVowel] ?? [lastVowel]);
          if (token != null) output.add(token);
          continue;
        }
      }
      final closure = geminate ? find(['Q', 'q', 'cl', 'CL', 'closure']) : null;
      final phones = resolveMora(mora, forceSplit: geminate && closure == null);
      if (closure != null) {
        output.add(closure);
      } else if (geminate && phones.length > 1) {
        output.add(phones.first);
      } else if (geminate && phones.length == 1 && mora.length > 1) {
        final consonant = find(_consonants[mora.substring(0, mora.length - 1)] ?? []);
        if (consonant != null) output.add(consonant);
      }
      output.addAll(phones);
      lastVowel = mora == 'n' ? null : mora.substring(mora.length - 1);
      geminate = false;
    }
    if (output.isEmpty) throw const FormatException('No phonemes were found in the lyrics.');
    final missing = output.where((token) => !vocab.containsKey(token)).toSet();
    if (missing.isNotEmpty) throw FormatException('Generated tokens are missing from the model vocabulary: ${missing.join(', ')}');
    return output;
  }
}
