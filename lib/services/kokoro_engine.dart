/// Kokoro v1.0 multilingual through sherpa-onnx 1.13.3.
///
/// IMPORTANT: sherpa-onnx TTS generation is a synchronous native FFI call.
/// It must not run on Flutter's UI isolate: a long Kokoro generation would
/// otherwise freeze navigation/buttons and could trigger watchdog/native
/// memory problems. The TTS engine therefore lives in one dedicated isolate.
library;

import 'dart:async';
import 'dart:isolate';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;


class KokoroEngine {
  static const Map<String, int> voiceToSid = {
    'af_alloy': 0, 'af_aoede': 1, 'af_bella': 2, 'af_heart': 3,
    'af_jessica': 4, 'af_kore': 5, 'af_nicole': 6, 'af_nova': 7,
    'af_river': 8, 'af_sarah': 9, 'af_sky': 10,
    'am_adam': 11, 'am_echo': 12, 'am_eric': 13, 'am_fenrir': 14,
    'am_liam': 15, 'am_michael': 16, 'am_onyx': 17, 'am_puck': 18,
    'am_santa': 19,
    'bf_alice': 20, 'bf_emma': 21, 'bf_isabella': 22, 'bf_lily': 23,
    'bm_daniel': 24, 'bm_fable': 25, 'bm_george': 26, 'bm_lewis': 27,
    'ef_dora': 28, 'em_alex': 29, 'ff_siwis': 30,
    'hf_alpha': 31, 'hf_beta': 32, 'hm_omega': 33, 'hm_psi': 34,
    'if_sara': 35, 'im_nicola': 36,
    'jf_alpha': 37, 'jf_gongitsune': 38, 'jf_nezumi': 39, 'jf_tebukuro': 40,
    'jm_kumo': 41, 'pf_dora': 42, 'pm_alex': 43, 'pm_santa': 44,
    'zf_xiaobei': 45, 'zf_xiaoni': 46, 'zf_xiaoxiao': 47, 'zf_xiaoyi': 48,
    'zm_yunjian': 49, 'zm_yunxi': 50, 'zm_yunxia': 51, 'zm_yunyang': 52,
  };

  Isolate? _isolate;
  SendPort? _send;
  ReceivePort? _receive;
  StreamSubscription? _subscription;
  int _nextId = 0;
  final Map<int, Completer<Float32List>> _pending = {};
  Future<void> _queue = Future.value();
  Completer<void>? _workerStopped;

  static int sidForVoice(String voiceId) {
    final sid = voiceToSid[voiceId];
    if (sid == null) throw StateError('Неизвестный голос Kokoro v1.0: $voiceId');
    return sid;
  }

  Future<void> _ensureWorker() async {
    if (_send != null) return;
    final ready = Completer<SendPort>();
    final receive = ReceivePort();
    _receive = receive;
    _workerStopped = Completer<void>();
    _subscription = receive.listen((message) {
      if (message is List && message.isNotEmpty && message[0] == -2) {
        final stopped = _workerStopped;
        if (stopped != null && !stopped.isCompleted) stopped.complete();
        return;
      }
      if (message is SendPort) {
        if (!ready.isCompleted) ready.complete(message);
        return;
      }
      if (message is List && message.length >= 3 && message[0] is int) {
        final id = message[0] as int;
        final ok = message[1] == true;
        final completer = _pending.remove(id);
        if (completer == null) return;
        if (ok) {
          final td = message[2] as TransferableTypedData;
          completer.complete(td.materialize().asFloat32List());
        } else {
          completer.completeError(StateError('${message[2]}'));
        }
      }
    });
    _isolate = await Isolate.spawn(_workerMain, receive.sendPort, debugName: 'aba_kokoro_tts');
    _send = await ready.future.timeout(const Duration(seconds: 10));
  }

  Future<Float32List> _request({
    required String text,
    required String modelDir,
    required double speed,
    required int sid,
    required bool split,
  }) async {
    await _ensureWorker();
    final id = ++_nextId;
    final c = Completer<Float32List>();
    _pending[id] = c;
    _send!.send(<Object?>[id, text, modelDir, speed, sid, split]);
    return c.future;
  }

  Future<Float32List> synthesize({
    required String text,
    required String modelDir,
    double speed = 0.88,
    String voiceId = 'bf_emma',
  }) {
    return _queue.then((_) => _request(
          text: text,
          modelDir: modelDir,
          speed: speed,
          sid: sidForVoice(voiceId),
          split: false,
        ));
  }

  Future<void> dispose() async {
    final worker = _isolate;
    final stopped = _workerStopped;
    var acknowledged = false;
    try {
      _send?.send(const <Object?>[-1]);
      if (stopped != null) {
        await stopped.future.timeout(const Duration(seconds: 3));
        acknowledged = true;
      }
    } catch (_) {}
    try { await _subscription?.cancel(); } catch (_) {}
    _subscription = null;
    _receive?.close();
    _receive = null;
    _send = null;
    _workerStopped = null;
    // При штатном завершении worker сам вызывает tts.free() и подтверждает
    // остановку. Принудительно убиваем isolate только если подтверждения нет.
    if (!acknowledged) worker?.kill(priority: Isolate.immediate);
    _isolate = null;
    for (final c in _pending.values) {
      if (!c.isCompleted) c.completeError(StateError('Kokoro worker stopped'));
    }
    _pending.clear();
  }

  static Future<void> _workerMain(SendPort mainPort) async {
    final receive = ReceivePort();
    mainPort.send(receive.sendPort);
    sherpa.initBindings();
    sherpa.OfflineTts? tts;
    String? loadedDir;

    Future<void> load(String modelDir) async {
      if (tts != null && loadedDir == modelDir) return;
      tts?.free();
      tts = null;
      loadedDir = null;
      final dir = Directory(modelDir);
      if (!await dir.exists()) throw StateError('Kokoro model directory not found: $modelDir');
      final model = File('$modelDir/model.onnx');
      final voices = File('$modelDir/voices.bin');
      final tokens = File('$modelDir/tokens.txt');
      final dataDir = Directory('$modelDir/espeak-ng-data');
      final us = File('$modelDir/lexicon-us-en.txt');
      final gb = File('$modelDir/lexicon-gb-en.txt');
      for (final f in [model, voices, tokens, us, gb]) {
        if (!await f.exists()) throw StateError('Отсутствует файл Kokoro: ${f.path}');
      }
      if (!await dataDir.exists()) throw StateError('Отсутствует espeak-ng-data: ${dataDir.path}');
      final config = sherpa.OfflineTtsConfig(
        model: sherpa.OfflineTtsModelConfig(
          kokoro: sherpa.OfflineTtsKokoroModelConfig(
            model: model.path,
            voices: voices.path,
            tokens: tokens.path,
            dataDir: dataDir.path,
            lexicon: '${us.path},${gb.path}',
            lang: 'en-us',
          ),
          // Один поток заметно снижает пиковую нагрузку на слабых телефонах.
          numThreads: 1,
          provider: 'cpu',
          debug: false,
        ),
        maxNumSenetences: 1,
        silenceScale: 0.2,
      );
      tts = sherpa.OfflineTts(config);
      loadedDir = modelDir;
    }

    List<String> splitText(String text) {
      final src = text.trim();
      if (src.isEmpty) return <String>[];
      final re = RegExp(r'([.!?]|[,;:—])\\s+');
      final out = <String>[];
      var start = 0;
      for (final m in re.allMatches(src)) {
        final end = m.start + 1;
        final part = src.substring(start, end).trim();
        if (part.isNotEmpty) out.add(part);
        start = m.end;
      }
      final tail = src.substring(start).trim();
      if (tail.isNotEmpty) out.add(tail);
      return out.isEmpty ? <String>[src] : out;
    }

    Future<Float32List> generate(String text, String modelDir, double speed, int sid, bool split) async {
      if (text.trim().isEmpty) throw StateError('Пустой текст для TTS');
      await load(modelDir);
      final engine = tts!;
      final chunks = split ? splitText(text) : <String>[text];
      final pieces = <Float32List>[];
      var sampleRate = 0;
      for (final chunk in chunks) {
        final audio = engine.generate(text: chunk, sid: sid, speed: speed.clamp(0.5, 2.0));
        if (audio.samples.isEmpty || audio.sampleRate <= 0) {
          throw StateError('Sherpa Kokoro вернул пустой PCM для: $chunk');
        }
        sampleRate = audio.sampleRate;
        pieces.add(Float32List.fromList(audio.samples));
      }
      final total = pieces.fold<int>(0, (n, a) => n + a.length);
      final silence = sampleRate > 0 ? (sampleRate * 0.11).round() : 0;
      final out = Float32List(total + math.max(0, silence * (pieces.length - 1)));
      var pos = 0;
      for (var i = 0; i < pieces.length; i++) {
        out.setRange(pos, pos + pieces[i].length, pieces[i]);
        pos += pieces[i].length;
        if (i + 1 < pieces.length) pos += silence;
      }
      return out;
    }

    await for (final msg in receive) {
      if (msg is List && msg.isNotEmpty && msg[0] == -1) break;
      if (msg is! List || msg.length < 6) continue;
      final id = msg[0] as int;
      final text = msg[1] as String;
      final modelDir = msg[2] as String;
      final speed = (msg[3] as num).toDouble();
      final sid = msg[4] as int;
      final split = msg[5] == true;
      try {
        final audio = await generate(text, modelDir, speed, sid, split);
        mainPort.send(<Object?>[id, true, TransferableTypedData.fromList([audio])]);
      } catch (e) {
        mainPort.send(<Object?>[id, false, '$e']);
      }
    }
    try { tts?.free(); } catch (_) {}
    mainPort.send(const <Object?>[-2]);
  }

  static Uint8List floatToWav(Float32List samples, {int sampleRate = 24000}) {
    final dataSize = samples.length * 2;
    final bytes = BytesBuilder();
    void u32(int v) => bytes.add([v & 255, (v >> 8) & 255, (v >> 16) & 255, (v >> 24) & 255]);
    void u16(int v) => bytes.add([v & 255, (v >> 8) & 255]);
    bytes.add('RIFF'.codeUnits); u32(36 + dataSize); bytes.add('WAVE'.codeUnits);
    bytes.add('fmt '.codeUnits); u32(16); u16(1); u16(1); u32(sampleRate);
    u32(sampleRate * 2); u16(2); u16(16); bytes.add('data'.codeUnits); u32(dataSize);
    for (final s in samples) {
      final v = (s.clamp(-1.0, 1.0) * 32767).round();
      final x = v < 0 ? v + 65536 : v;
      bytes.add([x & 255, (x >> 8) & 255]);
    }
    return bytes.toBytes();
  }
}
