/// Downloader for the exact Kokoro package used by VoxSherpa:
/// Kokoro multi-lang v1.0 + sherpa-onnx.
library;

import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

class SherpaKokoroModels {
  static const _hfBase =
      'https://huggingface.co/csukuangfj/kokoro-multi-lang-v1_0/resolve/main';

  static const modelUrl = '$_hfBase/model.onnx';
  static const voicesUrl = '$_hfBase/voices.bin';
  static const tokensUrl = '$_hfBase/tokens.txt';
  static const usLexiconUrl = '$_hfBase/lexicon-us-en.txt';
  static const gbLexiconUrl = '$_hfBase/lexicon-gb-en.txt';
  static const espeakArchiveUrl =
      'https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/espeak-ng-data.tar.bz2';

  static const modelFolder = 'kokoro-multi-lang-v1_0';

  Directory? _root;
  bool _busy = false;

  Future<Directory> rootDir() async {
    if (_root != null) return _root!;
    final docs = await getApplicationDocumentsDirectory();
    _root = Directory(p.join(docs.path, 'pronunciation_models_v1', 'sherpa_tts'));
    if (!await _root!.exists()) await _root!.create(recursive: true);
    return _root!;
  }

  Future<Directory> modelDir() async {
    final root = await rootDir();
    final d = Directory(p.join(root.path, modelFolder));
    if (!await d.exists()) await d.create(recursive: true);
    return d;
  }

  Future<bool> isReady() async {
    final d = await modelDir();
    final model = File(p.join(d.path, 'model.onnx'));
    final voices = File(p.join(d.path, 'voices.bin'));
    final tokens = File(p.join(d.path, 'tokens.txt'));
    final us = File(p.join(d.path, 'lexicon-us-en.txt'));
    final gb = File(p.join(d.path, 'lexicon-gb-en.txt'));
    final espeak = Directory(p.join(d.path, 'espeak-ng-data'));
    return await model.exists() && await model.length() > 100 * 1024 * 1024 &&
        await voices.exists() && await voices.length() > 100 * 1024 &&
        await tokens.exists() && await tokens.length() > 100 &&
        await us.exists() && await us.length() > 100000 &&
        await gb.exists() && await gb.length() > 100000 &&
        await espeak.exists();
  }

  Future<int> diskBytes() async {
    final root = await rootDir();
    var total = 0;
    if (!await root.exists()) return 0;
    await for (final e in root.list(recursive: true, followLinks: false)) {
      if (e is File) total += await e.length();
    }
    return total;
  }

  Future<void> clear() async {
    final root = await rootDir();
    if (await root.exists()) await root.delete(recursive: true);
    _root = null;
  }

  Future<void> _downloadFile({
    required String url, required File destination, required String label,
    void Function(String message)? onLog,
    void Function(int loaded, int total)? onProgress, int minBytes = 1,
  }) async {
    if (await destination.exists() && await destination.length() >= minBytes) { onLog?.call('✓ $label уже есть: ${await destination.length()} bytes'); return; }
    final part = File('${destination.path}.part');
    var offset = await part.exists() ? await part.length() : 0;
    onLog?.call(offset > 0 ? '↻ $label: продолжаю с ${offset} bytes' : '↓ $label');
    http.StreamedResponse res;
    final req = http.Request('GET', Uri.parse(url));
    req.headers['User-Agent'] = 'ABA-Films-Native/1.0';
    if (offset > 0) req.headers['Range'] = 'bytes=$offset-';
    res = await req.send().timeout(const Duration(minutes: 60));
    if (offset > 0 && res.statusCode == 416) {
      await part.delete(); offset = 0;
      final retry = http.Request('GET', Uri.parse(url));
      retry.headers['User-Agent'] = 'ABA-Films-Native/1.0';
      res = await retry.send().timeout(const Duration(minutes: 60));
    }
    final resumed = offset > 0 && res.statusCode == 206;
    if (res.statusCode != 200 && res.statusCode != 206) throw StateError('HTTP ${res.statusCode} при загрузке $label');
    if (!resumed) offset = 0;
    final total = res.contentLength == null || res.contentLength! <= 0 ? 0 : (resumed ? offset + res.contentLength! : res.contentLength!);
    var loaded = offset;
    final sink = part.openWrite(mode: resumed ? FileMode.append : FileMode.write);
    try {
      await for (final chunk in res.stream) { sink.add(chunk); loaded += chunk.length; onProgress?.call(loaded, total); }
    } finally { await sink.close(); }
    if (loaded < minBytes) throw StateError('$label скачан не полностью: $loaded bytes');
    if (await destination.exists()) await destination.delete();
    await part.rename(destination.path);
    onLog?.call('✓ $label: $loaded bytes');
  }

  Future<void> _ensureEspeak({
    required Directory d,
    void Function(String message)? onLog,
    void Function(int loaded, int total)? onProgress,
  }) async {
    final espeak = Directory(p.join(d.path, 'espeak-ng-data'));
    final phondata = File(p.join(espeak.path, 'phondata'));
    final phontab = File(p.join(espeak.path, 'phontab'));
    final phonindex = File(p.join(espeak.path, 'phonindex'));
    if (await phondata.exists() && await phontab.exists() && await phonindex.exists()) {
      onLog?.call('✓ espeak-ng-data уже распакован');
      return;
    }

    final archive = File(p.join(d.path, 'espeak-ng-data.tar.bz2'));
    await _downloadFile(
      url: espeakArchiveUrl,
      destination: archive,
      label: 'espeak-ng-data.tar.bz2',
      onLog: onLog,
      onProgress: onProgress,
      minBytes: 1000000,
    );
    onLog?.call('→ Распаковываю espeak-ng-data…');
    await extractFileToDisk(archive.path, d.path, bufferSize: 1024 * 1024);
    await archive.delete();
    if (!await phondata.exists()) {
      throw StateError('После распаковки не найден espeak-ng-data/phondata');
    }
    onLog?.call('✓ espeak-ng-data готов');
  }

  Future<Directory> ensure({
    void Function(String message)? onLog,
    void Function(int loaded, int total)? onProgress,
  }) async {
    if (await isReady()) return modelDir();
    if (_busy) throw StateError('Загрузка sherpa Kokoro уже идёт');
    _busy = true;

    try {
      final d = await modelDir();
      onLog?.call('Kokoro: используем точный комплект VoxSherpa — multi-lang v1.0.');
      onLog?.call('Kokoro v1.0: 53 голоса · 24 kHz · English + Chinese.');
      onLog?.call('Загрузка идёт отдельными файлами, без большого tar.bz2.');

      await _downloadFile(
        url: modelUrl,
        destination: File(p.join(d.path, 'model.onnx')),
        label: 'model.onnx (~310 MB)',
        onLog: onLog,
        onProgress: onProgress,
        minBytes: 100 * 1024 * 1024,
      );
      await _downloadFile(
        url: voicesUrl,
        destination: File(p.join(d.path, 'voices.bin')),
        label: 'voices.bin (~26 MB)',
        onLog: onLog,
        onProgress: onProgress,
        minBytes: 100 * 1024,
      );
      await _downloadFile(
        url: tokensUrl,
        destination: File(p.join(d.path, 'tokens.txt')),
        label: 'tokens.txt',
        onLog: onLog,
        onProgress: onProgress,
        minBytes: 100,
      );
      await _downloadFile(
        url: usLexiconUrl,
        destination: File(p.join(d.path, 'lexicon-us-en.txt')),
        label: 'lexicon-us-en.txt (~5.6 MB)',
        onLog: onLog,
        onProgress: onProgress,
        minBytes: 100000,
      );
      await _downloadFile(
        url: gbLexiconUrl,
        destination: File(p.join(d.path, 'lexicon-gb-en.txt')),
        label: 'lexicon-gb-en.txt (~6.0 MB)',
        onLog: onLog,
        onProgress: onProgress,
        minBytes: 100000,
      );
      await _ensureEspeak(d: d, onLog: onLog, onProgress: onProgress);

      if (!await isReady()) throw StateError('Kokoro v1.0: комплект файлов неполный');
      onLog?.call('✓ Kokoro multi-lang v1.0 полностью готов на диске.');
      return d;
    } finally {
      _busy = false;
    }
  }
}
