/// Локальные нейромодели тренажёра (как в userscript 1.25.75).
/// Скачивание с HuggingFace + прогресс в лог.
/// Инференс ONNX — следующий слой (файлы уже на диске).
library;

import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'sherpa_kokoro_models.dart';

class KokoroVoice {
  const KokoroVoice(this.id, this.name, this.accent, this.gender);
  final String id;
  final String name;
  final String accent;
  final String gender;
}

const List<KokoroVoice> kKokoroVoices = [
  KokoroVoice('af_heart', 'Heart', '🇺🇸 Американский', 'женский'),
  KokoroVoice('af_alloy', 'Alloy', '🇺🇸 Американский', 'женский'),
  KokoroVoice('af_aoede', 'Aoede', '🇺🇸 Американский', 'женский'),
  KokoroVoice('af_bella', 'Bella', '🇺🇸 Американский', 'женский'),
  KokoroVoice('af_jessica', 'Jessica', '🇺🇸 Американский', 'женский'),
  KokoroVoice('af_kore', 'Kore', '🇺🇸 Американский', 'женский'),
  KokoroVoice('af_nicole', 'Nicole', '🇺🇸 Американский', 'женский'),
  KokoroVoice('af_nova', 'Nova', '🇺🇸 Американский', 'женский'),
  KokoroVoice('af_river', 'River', '🇺🇸 Американский', 'женский'),
  KokoroVoice('af_sarah', 'Sarah', '🇺🇸 Американский', 'женский'),
  KokoroVoice('af_sky', 'Sky', '🇺🇸 Американский', 'женский'),
  KokoroVoice('am_adam', 'Adam', '🇺🇸 Американский', 'мужской'),
  KokoroVoice('am_echo', 'Echo', '🇺🇸 Американский', 'мужской'),
  KokoroVoice('am_eric', 'Eric', '🇺🇸 Американский', 'мужской'),
  KokoroVoice('am_fenrir', 'Fenrir', '🇺🇸 Американский', 'мужской'),
  KokoroVoice('am_liam', 'Liam', '🇺🇸 Американский', 'мужской'),
  KokoroVoice('am_michael', 'Michael', '🇺🇸 Американский', 'мужской'),
  KokoroVoice('am_onyx', 'Onyx', '🇺🇸 Американский', 'мужской'),
  KokoroVoice('am_puck', 'Puck', '🇺🇸 Американский', 'мужской'),
  KokoroVoice('am_santa', 'Santa', '🇺🇸 Американский', 'мужской'),
  KokoroVoice('bf_alice', 'Alice', '🇬🇧 Британский', 'женский'),
  KokoroVoice('bf_emma', 'Emma', '🇬🇧 Британский', 'женский'),
  KokoroVoice('bf_isabella', 'Isabella', '🇬🇧 Британский', 'женский'),
  KokoroVoice('bf_lily', 'Lily', '🇬🇧 Британский', 'женский'),
  KokoroVoice('bm_daniel', 'Daniel', '🇬🇧 Британский', 'мужской'),
  KokoroVoice('bm_fable', 'Fable', '🇬🇧 Британский', 'мужской'),
  KokoroVoice('bm_george', 'George', '🇬🇧 Британский', 'мужской'),
  KokoroVoice('bm_lewis', 'Lewis', '🇬🇧 Британский', 'мужской'),
];

class DifficultyConfig {
  const DifficultyConfig({
    required this.id,
    required this.passPct,
    required this.phonemeSoft,
    required this.excellent,
    required this.good,
    required this.acceptable,
    required this.needWork,
    required this.wordGood,
    required this.wordMid,
  });
  final String id;
  final int passPct;
  final double phonemeSoft;
  final int excellent;
  final int good;
  final int acceptable;
  final int needWork;
  final double wordGood;
  final double wordMid;

  static DifficultyConfig of(String id) {
    switch (id) {
      case 'easy':
        return const DifficultyConfig(
          id: 'easy',
          passPct: 40,
          phonemeSoft: 0.72,
          excellent: 70,
          good: 55,
          acceptable: 40,
          needWork: 25,
          wordGood: 0.62,
          wordMid: 0.38,
        );
      case 'mid':
        return const DifficultyConfig(
          id: 'mid',
          passPct: 50,
          phonemeSoft: 0.85,
          excellent: 80,
          good: 65,
          acceptable: 50,
          needWork: 35,
          wordGood: 0.75,
          wordMid: 0.50,
        );
      default:
        return const DifficultyConfig(
          id: 'high',
          passPct: 60,
          phonemeSoft: 1.0,
          excellent: 88,
          good: 75,
          acceptable: 60,
          needWork: 45,
          wordGood: 0.85,
          wordMid: 0.60,
        );
    }
  }

  String levelFromPct(int pct) {
    if (pct >= excellent) return 'Отлично';
    if (pct >= good) return 'Хорошо';
    if (pct >= acceptable) return 'Приемлемо';
    if (pct >= needWork) return 'Нужно поработать';
    return 'Слабо';
  }

  bool analysisPassed(int? pct) => pct != null && pct >= passPct;
}

class AlignResult {
  AlignResult(this.distance, this.ops);
  final int distance;
  final List<String> ops;
}

AlignResult alignTokens(List<String> a, List<String> b) {
  final n = a.length, m = b.length;
  final dp = List.generate(n + 1, (_) => List<int>.filled(m + 1, 0));
  final bt = List.generate(n + 1, (_) => List<String?>.filled(m + 1, null));
  for (var i = 0; i <= n; i++) {
    dp[i][0] = i;
    if (i > 0) bt[i][0] = 'd';
  }
  for (var j = 0; j <= m; j++) {
    dp[0][j] = j;
    if (j > 0) bt[0][j] = 'i';
  }
  for (var i = 1; i <= n; i++) {
    for (var j = 1; j <= m; j++) {
      final same = a[i - 1] == b[j - 1];
      var best = dp[i - 1][j - 1] + (same ? 0 : 1);
      var op = same ? 'o' : 's';
      if (dp[i - 1][j] + 1 < best) {
        best = dp[i - 1][j] + 1;
        op = 'd';
      }
      if (dp[i][j - 1] + 1 < best) {
        best = dp[i][j - 1] + 1;
        op = 'i';
      }
      dp[i][j] = best;
      bt[i][j] = op;
    }
  }
  final ops = <String>[];
  var i = n, j = m;
  while (i > 0 || j > 0) {
    final op = bt[i][j] ?? 'o';
    ops.add(op);
    if (op == 'o' || op == 's') {
      i--;
      j--;
    } else if (op == 'd') {
      i--;
    } else {
      j--;
    }
  }
  return AlignResult(dp[n][m], ops.reversed.toList());
}


class AlignRow {
  const AlignRow({required this.op, this.ref, this.mine});
  final String op;
  final String? ref;
  final String? mine;
}

List<AlignRow> alignTokenRows(List<String> a, List<String> b) {
  final n = a.length, m = b.length;
  final dp = List.generate(n + 1, (_) => List<int>.filled(m + 1, 0));
  final bt = List.generate(n + 1, (_) => List<String?>.filled(m + 1, null));
  for (var i = 0; i <= n; i++) { dp[i][0] = i; if (i > 0) bt[i][0] = 'd'; }
  for (var j = 0; j <= m; j++) { dp[0][j] = j; if (j > 0) bt[0][j] = 'i'; }
  for (var i = 1; i <= n; i++) {
    for (var j = 1; j <= m; j++) {
      final same = a[i - 1] == b[j - 1];
      var best = dp[i - 1][j - 1] + (same ? 0 : 1);
      var op = same ? 'o' : 's';
      if (dp[i - 1][j] + 1 < best) { best = dp[i - 1][j] + 1; op = 'd'; }
      if (dp[i][j - 1] + 1 < best) { best = dp[i][j - 1] + 1; op = 'i'; }
      dp[i][j] = best; bt[i][j] = op;
    }
  }
  final rows = <AlignRow>[];
  var i = n, j = m;
  while (i > 0 || j > 0) {
    final op = bt[i][j] ?? 'o';
    if (op == 'o' || op == 's') { rows.add(AlignRow(op: op, ref: a[i - 1], mine: b[j - 1])); i--; j--; }
    else if (op == 'd') { rows.add(AlignRow(op: op, ref: a[i - 1])); i--; }
    else { rows.add(AlignRow(op: op, mine: b[j - 1])); j--; }
  }
  return rows.reversed.toList();
}

int phonemePct(AlignResult ar, int refLen, int hypLen, double soft) {
  final den = (refLen > hypLen ? refLen : hypLen);
  if (den <= 0) return 100;
  final softDist = ar.distance * soft;
  final pct = ((1 - softDist / den) * 100).round();
  return pct < 0 ? 0 : pct;
}

class ModelFileSpec {
  const ModelFileSpec(this.url, this.relPath, {this.optional = false});
  final String url;
  final String relPath;
  final bool optional;
}

/// Минимальный набор для локальной работы (quantized, без всех вариантов fp16/q4).
const asrModelId = 'onnx-community/wav2vec2-ljspeech-gruut-ONNX';
const ttsModelId = 'onnx-community/Kokoro-82M-v1.0-ONNX';

List<ModelFileSpec> asrEssentialFiles() {
  const base = 'https://huggingface.co/$asrModelId/resolve/main';
  return const [
    ModelFileSpec('$base/config.json', 'asr/config.json'),
    ModelFileSpec('$base/preprocessor_config.json', 'asr/preprocessor_config.json'),
    ModelFileSpec('$base/vocab.json', 'asr/vocab.json'),
    ModelFileSpec('$base/tokenizer_config.json', 'asr/tokenizer_config.json'),
    ModelFileSpec('$base/onnx/model_q4.onnx', 'asr/onnx/model_q4.onnx'),
  ];
}

List<ModelFileSpec> ttsEssentialFiles({String voiceId = 'bf_emma'}) {
  const base = 'https://huggingface.co/$ttsModelId/resolve/main';
  return [
    const ModelFileSpec('$base/config.json', 'tts/config.json'),
    const ModelFileSpec('$base/tokenizer.json', 'tts/tokenizer.json'),
    const ModelFileSpec('$base/tokenizer_config.json', 'tts/tokenizer_config.json'),
    const ModelFileSpec(
        '$base/onnx/model_quantized.onnx', 'tts/onnx/model_quantized.onnx'),
    ModelFileSpec('$base/voices/$voiceId.bin', 'tts/voices/$voiceId.bin'),
  ];
}

class PronunciationModelsStatus {
  const PronunciationModelsStatus({
    this.ttsReady = false,
    this.asrReady = false,
    this.progressText = '',
    this.bytesLoaded = 0,
    this.bytesTotal = 0,
    this.downloading = false,
    this.downloadStage = '',
    this.error = '',
  });
  final bool ttsReady;
  final bool asrReady;
  final String progressText;
  final int bytesLoaded;
  final int bytesTotal;
  final bool downloading;
  final String downloadStage; // 'tts' | 'asr' | ''
  final String error;

  double get fraction =>
      bytesTotal > 0 ? (bytesLoaded / bytesTotal).clamp(0.0, 1.0) : 0.0;

  String get pctLabel {
    if (bytesTotal <= 0) return bytesLoaded > 0 ? _fmt(bytesLoaded) : '—';
    final pct = (fraction * 100).clamp(0, 100).toStringAsFixed(0);
    return '$pct% · ${_fmt(bytesLoaded)} / ${_fmt(bytesTotal)}';
  }

  static String _fmt(int b) {
    if (b < 1024) return '${b} B';
    if (b < 1024 * 1024) return '${(b / 1024).toStringAsFixed(1)} KB';
    return '${(b / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
}

typedef ModelsLogFn = void Function(String msg, {int level});

class PronunciationModelsService {
  PronunciationModelsStatus status = const PronunciationModelsStatus();
  ModelsLogFn? onLog;
  void Function()? onStatus;

  Directory? _root;
  Future<void>? _ensureFuture;
  final SherpaKokoroModels _sherpaTts = SherpaKokoroModels();

  void _emit(String msg, {int level = 1}) {
    onLog?.call(msg, level: level);
  }

  void _set(PronunciationModelsStatus s) {
    status = s;
    onStatus?.call();
  }

  Future<Directory> rootDir() async {
    if (_root != null) return _root!;
    final docs = await getApplicationDocumentsDirectory();
    _root = Directory(p.join(docs.path, 'pronunciation_models_v1'));
    if (!await _root!.exists()) await _root!.create(recursive: true);
    return _root!;
  }

  Future<File> fileFor(String rel) async {
    final r = await rootDir();
    return File(p.join(r.path, rel));
  }

  Future<bool> _fileOk(String rel, {int minBytes = 8}) async {
    final f = await fileFor(rel);
    if (!await f.exists()) return false;
    final len = await f.length();
    return len >= minBytes;
  }

  Future<void> refreshReady({String voiceId = 'bf_emma'}) async {
    // config.json у Kokoro ~44 B — не завышать minBytes
    final asr = await _fileOk('asr/onnx/model_q4.onnx', minBytes: 1000000) &&
        await _fileOk('asr/vocab.json', minBytes: 8) &&
        await _fileOk('asr/config.json', minBytes: 8);
    final tts = await _sherpaTts.isReady();
    if (!tts) {
      _emit('Sherpa Kokoro ready check: модель на диске=$tts', level: 2);
    }
    _set(PronunciationModelsStatus(
      asrReady: asr,
      ttsReady: tts,
      progressText: asr && tts
          ? 'Модели на диске (локально)'
          : 'Модели: ASR ${asr ? "✓" : "—"} · TTS ${tts ? "✓" : "—"}',
      downloading: false,
    ));
  }

  Future<int> modelsDirBytes() async {
    final r = await rootDir();
    var total = 0;
    if (!await r.exists()) return 0;
    await for (final e in r.list(recursive: true, followLinks: false)) {
      if (e is File) total += await e.length();
    }
    return total;
  }

  Future<void> clearModels() async {
    final r = await rootDir();
    if (await r.exists()) await r.delete(recursive: true);
    await _sherpaTts.clear();
    _root = null;
    _set(const PronunciationModelsStatus(progressText: 'Модели удалены'));
    _emit('Модели удалены с диска');
  }

  /// Скачать ASR и официальный sherpa-onnx Kokoro.
  /// Wait until any shared model download finishes before deletion.
  Future<void> waitForIdle() async {
    final running = _ensureFuture;
    if (running != null) {
      try { await running; } catch (_) {}
    }
  }

  Future<void> ensureModels({
    String voiceId = 'bf_emma',
    bool asr = true,
    bool tts = true,
  }) {
    final running = _ensureFuture;
    if (running != null) {
      _emit('Загрузка моделей уже идёт — ожидаю тот же процесс…');
      return running;
    }
    final future = _ensureModelsImpl(
      voiceId: voiceId,
      asr: asr,
      tts: tts,
    );
    _ensureFuture = future;
    return future.whenComplete(() {
      if (identical(_ensureFuture, future)) _ensureFuture = null;
    });
  }

  Future<void> _ensureModelsImpl({
    required String voiceId,
    required bool asr,
    required bool tts,
  }) async {
    try {
      await refreshReady(voiceId: voiceId);

      // 1. TTS: теперь это официальный sherpa-onnx Kokoro package.
      if (tts && !status.ttsReady) {
        _emit('↓ Sherpa Kokoro: загружаю официальный пакет…');
        await _sherpaTts.ensure(
          onLog: (m) => _emit(m),
          onProgress: (loaded, total) {
            _set(PronunciationModelsStatus(
              asrReady: status.asrReady,
              ttsReady: false,
              downloading: true,
              downloadStage: 'tts',
              bytesLoaded: loaded,
              bytesTotal: total,
              progressText: total > 0
                  ? 'Sherpa Kokoro: ${(loaded / total * 100).toStringAsFixed(0)}%'
                  : 'Sherpa Kokoro: ${PronunciationModelsStatus._fmt(loaded)}',
            ));
          },
        );
        _emit('✓ Sherpa Kokoro установлен');
        await refreshReady(voiceId: voiceId);
      }

      // 2. ASR остаётся прежним — его мы пока не трогаем.
      if (asr) {
        final need = <ModelFileSpec>[];
        for (final spec in asrEssentialFiles()) {
          if (!await _fileOk(
            spec.relPath,
            minBytes: spec.relPath.endsWith('.onnx') ? 1000000 : 8,
          )) {
            need.add(spec);
          }
        }

        if (need.isNotEmpty) {
          _emit('Нужно скачать ASR-файлов: ${need.length}');
          var totalKnown = 0;
          final sizes = <int>[];
          for (final spec in need) {
            var sz = 0;
            try {
              final head = await http
                  .head(Uri.parse(spec.url))
                  .timeout(const Duration(seconds: 12));
              sz = int.tryParse(head.headers['content-length'] ?? '') ?? 0;
            } catch (_) {}
            sizes.add(sz);
            totalKnown += sz;
          }

          var loadedAll = 0;
          for (var i = 0; i < need.length; i++) {
            final spec = need[i];
            _emit('↓ ${spec.relPath} …');
            final ok = await _downloadOne(
              spec,
              onBytes: (n, fileTotal) {
                final overall = loadedAll + n;
                final total = totalKnown > 0
                    ? totalKnown
                    : (fileTotal > 0 ? loadedAll + fileTotal : 0);
                _set(PronunciationModelsStatus(
                  asrReady: status.asrReady,
                  ttsReady: status.ttsReady,
                  downloading: true,
                  downloadStage: 'asr',
                  bytesLoaded: overall,
                  bytesTotal: total,
                  progressText:
                      'ASR ${i + 1}/${need.length}: ${spec.relPath}',
                ));
              },
            );
            if (!ok) {
              throw StateError('Не удалось скачать ${spec.relPath}');
            }
            final f = await fileFor(spec.relPath);
            final got = await f.length();
            loadedAll += sizes[i] > 0 ? sizes[i] : got;
            _emit('✓ ${spec.relPath} · ${PronunciationModelsStatus._fmt(got)}');
          }
        }
      }

      // Remove the obsolete FP16-GELU ASR variant once the float32 q4 model is present.
      final legacyAsr = await fileFor('asr/onnx/model_q4f16.onnx');
      final currentAsr = await fileFor('asr/onnx/model_q4.onnx');
      if (await currentAsr.exists() && await legacyAsr.exists()) {
        try {
          await legacyAsr.delete();
          _emit('✓ удалён старый ASR model_q4f16.onnx');
        } catch (_) {}
      }

      await refreshReady(voiceId: voiceId);
      final disk = await modelsDirBytes();
      final sherpaDisk = await _sherpaTts.diskBytes();
      _emit(
        'Готово. ASR=${status.asrReady} TTS=${status.ttsReady} · '
        'модели ${PronunciationModelsStatus._fmt(disk + sherpaDisk)}',
      );
    } finally {
      // The shared Future is cleared by ensureModels().
    }
  }

  Future<bool> _downloadOne(ModelFileSpec spec, {required void Function(int loaded, int fileTotal) onBytes}) async {
    final out = await fileFor(spec.relPath);
    await out.parent.create(recursive: true);
    final tmp = File('${out.path}.part');
    var offset = await tmp.exists() ? await tmp.length() : 0;
    try {
      http.StreamedResponse res;
      final req = http.Request('GET', Uri.parse(spec.url));
      req.headers['User-Agent'] = 'ABA-Films-Native/1.0';
      if (offset > 0) req.headers['Range'] = 'bytes=$offset-';
      res = await req.send().timeout(const Duration(minutes: 45));
      if (offset > 0 && res.statusCode == 416) {
        await tmp.delete(); offset = 0;
        final retry = http.Request('GET', Uri.parse(spec.url));
        retry.headers['User-Agent'] = 'ABA-Films-Native/1.0';
        res = await retry.send().timeout(const Duration(minutes: 45));
      }
      final resumed = offset > 0 && res.statusCode == 206;
      if (res.statusCode != 200 && res.statusCode != 206) { _emit('HTTP ${res.statusCode} для ${spec.relPath} (${spec.url})'); return false; }
      if (!resumed) offset = 0;
      final total = res.contentLength == null || res.contentLength! <= 0 ? 0 : (resumed ? offset + res.contentLength! : res.contentLength!);
      final sink = tmp.openWrite(mode: resumed ? FileMode.append : FileMode.write);
      var loaded = offset; var lastLog = DateTime.now();
      await for (final chunk in res.stream) {
        sink.add(chunk); loaded += chunk.length; onBytes(loaded, total);
        final now = DateTime.now();
        if (now.difference(lastLog).inMilliseconds > 800) {
          lastLog = now;
          final pct = total > 0 ? ((loaded / total) * 100).toStringAsFixed(0) : '?';
          _emit('  … $pct% · ${PronunciationModelsStatus._fmt(loaded)}${total > 0 ? " / ${PronunciationModelsStatus._fmt(total)}" : ""}', level: 2);
        }
      }
      await sink.close();
      if (await tmp.length() <= 0) return false;
      if (await out.exists()) await out.delete();
      await tmp.rename(out.path);
      return await out.length() > 0;
    } catch (e) {
      _emit('download error: $e');
      // Не удаляем .part: следующий запуск продолжит с уже скачанного места.
      return false;
    }
  }

  String? onnxPath() {
    // relative under root
    return null;
  }

  Future<Directory> sherpaTtsModelDir() => _sherpaTts.modelDir();

  // Deprecated compatibility helpers. The current Kokoro engine no longer
  // consumes the old onnx-community model files directly.
  Future<File?> ttsOnnxFile() async => null;
  Future<File?> voiceFile(String voiceId) async => null;
  Future<File?> asrOnnxFile() async => fileFor('asr/onnx/model_q4.onnx');
  Future<File?> asrVocabFile() async => fileFor('asr/vocab.json');

  Future<List<double>?> generateTts(String text,
      {required String voice,
      required double speed}) async {
    return null; // use KokoroEngine from screen
  }

  Future<List<String>?> asrInfer(List<double> samples16k) async {
    return null;
  }
}

