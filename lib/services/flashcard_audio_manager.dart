import 'dart:typed_data';

import 'package:flutter_tts/flutter_tts.dart';
import 'package:just_audio/just_audio.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'kokoro_engine.dart';
import 'sherpa_kokoro_models.dart';
import '../widgets/dictionary_voice_picker.dart' show kBrowserTtsVoiceId;

/// WAV из памяти для just_audio.
class _MemoryWavSource extends StreamAudioSource {
  _MemoryWavSource(this.bytes);
  final Uint8List bytes;

  @override
  Future<StreamAudioResponse> request([int? start, int? end]) async {
    start ??= 0;
    end ??= bytes.length;
    return StreamAudioResponse(
      sourceLength: bytes.length,
      contentLength: end - start,
      offset: start,
      stream: Stream.value(bytes.sublist(start, end)),
      contentType: 'audio/wav',
    );
  }
}

class FlashcardAudioManager {
  FlashcardAudioManager();

  final KokoroEngine _kokoro = KokoroEngine();
  final SherpaKokoroModels _models = SherpaKokoroModels();
  final AudioPlayer _player = AudioPlayer();
  final FlutterTts _tts = FlutterTts();
  bool _ttsReady = false;

  final Map<String, Uint8List> _cache = {};
  final List<String> _order = [];
  final Map<String, Future<void>> _inFlight = {};

  static const int maxCached = 10;
  String voiceId = kBrowserTtsVoiceId;
  double speed = 0.88;
  bool _disposed = false;

  static const _voiceKey = 'pronunciation-trainer-voice-v1';
  static const _dictionaryVoiceKey = 'dictionary-card-voice-v1';
  static const _neuralRateKey = 'pronunciation-trainer-neural-speed-v1';

  bool get isBrowserTts => voiceId == kBrowserTtsVoiceId;

  /// Голос карточек словаря хранится отдельно от голоса тренажёра.
  Future<void> loadFromDictionarySettings() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final nextVoiceId = prefs.getString(_dictionaryVoiceKey) ?? kBrowserTtsVoiceId;
      if (voiceId != nextVoiceId) {
        _cache.clear();
        _order.clear();
        await stop();
      }
      voiceId = nextVoiceId;
      speed =
          (prefs.getDouble(_neuralRateKey) ?? 0.88).clamp(0.5, 1.2).toDouble();
    } catch (_) {
      voiceId = kBrowserTtsVoiceId;
      speed = 0.88;
    }
  }

  Future<void> loadFromTrainerSettings() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      voiceId = prefs.getString(_voiceKey) ?? 'bf_emma';
      speed =
          (prefs.getDouble(_neuralRateKey) ?? 0.88).clamp(0.5, 1.2).toDouble();
    } catch (_) {
      voiceId = 'bf_emma';
      speed = 0.88;
    }
  }

  Future<void> _ensureBrowserTts() async {
    if (_ttsReady) return;
    try {
      await _tts.setLanguage('en-US');
      await _tts.setSpeechRate(0.45);
      await _tts.awaitSpeakCompletion(true);
    } catch (_) {}
    _ttsReady = true;
  }

  String _cacheKey(String english) =>
      '${voiceId}|${english.trim().toLowerCase()}';

  int get cachedCount => _cache.length;
  Future<bool> get isModelReady async {
    if (isBrowserTts) return true;
    return _models.isReady();
  }

  Future<void> ensurePrepared(List<String> englishWords) async {
    if (_disposed) return;
    await loadFromDictionarySettings();
    if (isBrowserTts) return; // браузерная озвучка не кэширует WAV
    final unique = <String, String>{};
    for (final word in englishWords) {
      final text = word.trim();
      final wordKey = text.toLowerCase();
      if (wordKey.isEmpty) continue;
      final key = _cacheKey(text);
      if (unique.containsKey(key) || _cache.containsKey(key)) continue;
      unique[key] = text;
      if (_cache.length + unique.length >= maxCached) break;
    }

    for (final entry in unique.entries) {
      if (_disposed) return;
      final existing = _inFlight[entry.key];
      if (existing != null) {
        await existing;
        continue;
      }
      final task = _prepareOne(entry.key, entry.value);
      _inFlight[entry.key] = task;
      try {
        await task;
      } finally {
        _inFlight.remove(entry.key);
      }
    }
  }

  Future<void> _prepareOne(String key, String text) async {
    if (_disposed || _cache.containsKey(key)) return;
    final synthesisVoice = voiceId;
    final synthesisSpeed = speed;
    if (!await _models.isReady()) return;
    final dir = await _models.modelDir();
    if (_disposed) return;
    try {
      final samples = await _kokoro.synthesize(
        text: text,
        modelDir: dir.path,
        speed: synthesisSpeed,
        voiceId: synthesisVoice,
      );
      if (_disposed) return;
      _put(key, KokoroEngine.floatToWav(samples));
    } catch (_) {}
  }

  void _put(String key, Uint8List wav) {
    while (_cache.length >= maxCached && _order.isNotEmpty) {
      final old = _order.removeAt(0);
      _cache.remove(old);
    }
    _cache[key] = wav;
    _order.remove(key);
    _order.add(key);
  }

  Uint8List? peek(String english) => _cache[_cacheKey(english)];

  Future<void> play(String english) async {
    if (_disposed) return;
    try {
      await loadFromDictionarySettings();
      final text = english.trim();
      if (text.isEmpty) return;

      if (isBrowserTts) {
        await stop();
        await _ensureBrowserTts();
        if (_disposed) return;
        await _tts.speak(text);
        return;
      }

      final key = _cacheKey(text);
      if (!_cache.containsKey(key)) await ensurePrepared([text]);
      final bytes = _cache[key];
      if (bytes == null || _disposed) return;
      await _player.stop();
      await _player.setAudioSource(_MemoryWavSource(bytes));
      if (!_disposed) await _player.play();
    } catch (_) {}
  }

  Future<void> stop() async {
    try {
      await _player.stop();
    } catch (_) {}
    try {
      await _tts.stop();
    } catch (_) {}
  }

  void retainOnly(Iterable<String> englishWords) {
    final keep = englishWords.map((e) => e.trim().toLowerCase()).toSet();
    final drop = _cache.keys.where((key) {
      final separator = key.indexOf('|');
      final word = separator < 0 ? key : key.substring(separator + 1);
      return !keep.contains(word);
    }).toList();
    for (final key in drop) {
      _cache.remove(key);
      _order.remove(key);
    }
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    try {
      await _player.stop();
    } catch (_) {}
    try {
      await _player.dispose();
    } catch (_) {}
    try {
      await _tts.stop();
    } catch (_) {}
    if (_inFlight.isNotEmpty) {
      await Future.wait(
        _inFlight.values.map((future) => future.catchError((_) {})),
      );
    }
    _cache.clear();
    _order.clear();
  }
}
