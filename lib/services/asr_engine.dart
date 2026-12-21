import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:onnxruntime_v2/onnxruntime_v2.dart';

class AsrResult {
  const AsrResult({required this.tokens, required this.text});
  final List<String> tokens;
  final String text;
}

/// Local Wav2Vec2 CTC inference matching the userscript model:
/// onnx-community/wav2vec2-ljspeech-gruut-ONNX.
///
/// ONNX Runtime is kept in a dedicated isolate. Creating the session and
/// running CTC are native operations and must not block Flutter's UI isolate.
class AsrEngine {
  Isolate? _isolate;
  SendPort? _send;
  ReceivePort? _receive;
  StreamSubscription? _subscription;
  int _nextId = 0;
  final Map<int, Completer<AsrResult>> _pending = {};
  Future<void> _startFuture = Future.value();

  Future<void> _ensureWorker({required String onnxPath, required String vocabPath}) async {
    if (_send != null) return;
    final ready = Completer<SendPort>();
    final receive = ReceivePort();
    _receive = receive;
    _subscription = receive.listen((message) {
      if (message is SendPort) {
        if (!ready.isCompleted) ready.complete(message);
        return;
      }
      if (message is List && message.length >= 3 && message[0] is int) {
        final id = message[0] as int;
        final ok = message[1] == true;
        final c = _pending.remove(id);
        if (c == null) return;
        if (ok) {
          final payload = message[2];
          if (payload is List) {
            final tokens = payload.map((e) => '$e').toList();
            c.complete(AsrResult(tokens: tokens, text: tokens.join(' ')));
          } else {
            c.completeError(StateError('ASR worker: неверный ответ'));
          }
        } else {
          c.completeError(StateError('${message[2]}'));
        }
      }
    });
    _isolate = await Isolate.spawn(
      _workerMain,
      <Object?>[receive.sendPort, onnxPath, vocabPath],
      debugName: 'aba_asr_ctc',
    );
    _send = await ready.future.timeout(const Duration(seconds: 20));
  }

  Future<void> load({required String onnxPath, required String vocabPath}) async {
    final future = _startFuture.then((_) => _ensureWorker(onnxPath: onnxPath, vocabPath: vocabPath));
    _startFuture = future;
    await future;
  }

  Future<AsrResult> infer(Float32List audio16k) async {
    await _startFuture;
    final send = _send;
    if (send == null) throw StateError('ASR Session не готов');
    if (audio16k.isEmpty) throw StateError('ASR: пустое аудио');
    final id = ++_nextId;
    final c = Completer<AsrResult>();
    _pending[id] = c;
    send.send(<Object?>[id, TransferableTypedData.fromList([audio16k])]);
    return c.future;
  }

  Future<void> dispose() async {
    try { await _startFuture; } catch (_) {}
    try { _send?.send(const <Object?>[-1]); } catch (_) {}
    try { await _subscription?.cancel(); } catch (_) {}
    _subscription = null;
    _receive?.close();
    _receive = null;
    _send = null;
    _isolate?.kill(priority: Isolate.immediate);
    _isolate = null;
    for (final c in _pending.values) {
      if (!c.isCompleted) c.completeError(StateError('ASR worker stopped'));
    }
    _pending.clear();
    _startFuture = Future.value();
  }

  static Future<void> _workerMain(List<Object?> args) async {
    final mainPort = args[0] as SendPort;
    final onnxPath = args[1] as String;
    final vocabPath = args[2] as String;
    final receive = ReceivePort();
    mainPort.send(receive.sendPort);

    OrtEnv.instance.init();
    final vocabRaw = jsonDecode(await File(vocabPath).readAsString());
    if (vocabRaw is! Map) throw StateError('ASR vocab.json имеет неверный формат');
    final rev = <int, String>{};
    for (final e in vocabRaw.entries) {
      final id = int.tryParse('${e.value}');
      if (id != null) rev[id] = '${e.key}';
    }
    final blankId = vocabRaw['[PAD]'] is num
        ? (vocabRaw['[PAD]'] as num).toInt()
        : (_findId(vocabRaw, '<pad>') ?? 42);

    final opts = OrtSessionOptions();
    opts.setIntraOpNumThreads(1);
    opts.setSessionExecutionMode(OrtSessionExecutionMode.ortSequential);
    try { opts.appendXnnpackProvider(); } catch (_) {}
    final session = OrtSession.fromFile(File(onnxPath), opts);
    opts.release();

    Float32List normalize(Float32List input) {
      if (input.isEmpty) return input;
      var mean = 0.0;
      for (final x in input) mean += x;
      mean /= input.length;
      var sum = 0.0;
      for (final x in input) {
        final d = x - mean;
        sum += d * d;
      }
      final std = math.sqrt(sum / input.length);
      final den = std < 1e-7 ? 1.0 : std;
      final out = Float32List(input.length);
      for (var i = 0; i < input.length; i++) out[i] = (input[i] - mean) / den;
      return out;
    }

    Future<List<String>> run(Float32List inputAudio) async {
      final audio = normalize(inputAudio);
      final inputName = session.inputNames.isNotEmpty ? session.inputNames.first : 'input_values';
      final input = OrtValueTensor.createTensorWithDataList(audio, [1, audio.length]);
      final runOpts = OrtRunOptions();
      try {
        final outputs = await session.runAsyncWithTimeout(
          runOpts,
          {inputName: input},
          const Duration(seconds: 90),
        ) ?? const <OrtValue?>[];
        if (outputs.isEmpty || outputs.first == null) throw StateError('ASR: пустой logits');
        final out = outputs.first!;
        final flat = <double>[];
        void walk(dynamic x) {
          if (x is num) {
            flat.add(x.toDouble());
          } else if (x is Float32List) {
            for (final v in x) flat.add(v.toDouble());
          } else if (x is List) {
            for (final v in x) walk(v);
          }
        }
        walk(out.value);
        for (final o in outputs) { o?.release(); }
        if (flat.isEmpty) throw StateError('ASR: logits пусты');

        var maxId = 44;
        for (final id in rev.keys) { if (id > maxId) maxId = id; }
        final vocabSize = maxId + 1;
        final time = flat.length ~/ vocabSize;
        if (time <= 0) throw StateError('ASR: неверная форма logits');
        final ids = <int>[];
        var prev = -1;
        for (var t = 0; t < time; t++) {
          var best = 0;
          var bestVal = -double.infinity;
          final off = t * vocabSize;
          for (var v = 0; v < vocabSize; v++) {
            final x = flat[off + v];
            if (x > bestVal) { bestVal = x; best = v; }
          }
          if (best != blankId && best != prev) ids.add(best);
          prev = best;
        }
        return [
          for (final id in ids)
            if (rev[id] != null && rev[id] != '<unk>' && rev[id] != '<pad>' && rev[id] != '<s>' && rev[id] != '</s>')
              rev[id]!,
        ];
      } finally {
        input.release();
        runOpts.release();
      }
    }

    await for (final msg in receive) {
      if (msg is List && msg.isNotEmpty && msg[0] == -1) break;
      if (msg is! List || msg.length < 2) continue;
      final id = msg[0] as int;
      try {
        final td = msg[1] as TransferableTypedData;
        final audio = td.materialize().asFloat32List();
        final tokens = await run(audio);
        mainPort.send(<Object?>[id, true, tokens]);
      } catch (e) {
        mainPort.send(<Object?>[id, false, '$e']);
      }
    }
    try { session.release(); } catch (_) {}
  }

  static int? _findId(Map raw, String key) {
    final v = raw[key];
    return v is num ? v.toInt() : int.tryParse('$v');
  }
}
