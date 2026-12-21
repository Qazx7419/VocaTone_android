import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:http/http.dart' as http;
import 'dart:convert';
import '../services/pronunciation_models.dart';
import '../services/kokoro_engine.dart';
import '../services/asr_engine.dart';
import '../services/kokoro_audio_cache.dart';
import '../services/kokoro_voice_preview_cache.dart';
import '../services/dictionary_store.dart';
import '../services/dictionary_sync_service.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:flutter_background/flutter_background.dart';

/// Тренажёр произношения — UI/логика по userscript 1.25.75.
/// TTS: Kokoro v1.0 via sherpa-onnx | ASR: wav2vec2-ljspeech-gruut.
///
/// Auto (браузер): TTS → пауза → сигнал → запись (VAD) → полное «Я» → повтор TTS → next
/// В Auto запись всегда проигрывается до конца до следующего TTS.
class PronunciationScreen extends StatefulWidget {
  const PronunciationScreen({super.key, this.onBack});

  /// Выход в основное окно (стрелка «назад»). На Android из MainShell.
  final VoidCallback? onBack;

  @override
  State<PronunciationScreen> createState() => _PronunciationScreenState();
}


class _MemoryWavSource extends StreamAudioSource {
  _MemoryWavSource(this._bytes);
  final Uint8List _bytes;

  @override
  Future<StreamAudioResponse> request([int? start, int? end]) async {
    final from = (start ?? 0).clamp(0, _bytes.length).toInt();
    final to = (end ?? _bytes.length).clamp(from, _bytes.length).toInt();
    return StreamAudioResponse(
      sourceLength: _bytes.length,
      contentLength: to - from,
      offset: from,
      stream: Stream.value(_bytes.sublist(from, to)),
      contentType: 'audio/wav',
    );
  }
}

class _Phrase {
  _Phrase(this.text, {this.ipa = '', this.translation = ''});
  final String text;
  final String ipa;
  String translation;
}

class _PronunciationScreenState extends State<PronunciationScreen> {
  static const _phrasesKey = 'pronunciation-trainer-phrases-v1';
  static const _pasteSkipDupKey = 'pronunciation-trainer-paste-skip-dup-v1';
  static const _posKey = 'pronunciation-trainer-position-v1';
  static const _modeKey = 'pronunciation-trainer-mode-v1';
  static const _listenRateKey = 'pronunciation-trainer-speed-v1';
  static const _neuralRateKey = 'pronunciation-trainer-neural-speed-v1';
  static const _neuralRateLockKey = 'pronunciation-trainer-neural-speed-lock-v1';
  static const _pauseScaleKey = 'pronunciation-trainer-pause-scale-v1';
  static const _autoPlayRecKey = 'pronunciation-trainer-auto-play-record-v1';
  static const _analysisStyleKey = 'pronunciation-trainer-analysis-style-v1';
  static const _diffKey = 'pronunciation-trainer-difficulty-v1';
  static const _compareKey = 'pronunciation-trainer-compare-unit-v2';
  static const _keepKey = 'pronunciation-trainer-neural-keep-v1';
  static const _micSensKey = 'pronunciation-trainer-mic-sens-v1';
  static const _micAgcKey = 'pronunciation-trainer-mic-agc-v1';
  static const _beepKey = 'pronunciation-trainer-record-beep-v1';
  static const _asrVolKey = 'pronunciation-trainer-asr-volume-match-v1';
  static const _logKey = 'pronunciation-trainer-log-v1';
  static const _voiceKey = 'pronunciation-trainer-voice-v1';
  static const _vocabProgressKey = 'pronunciation-vocabulary-progress-v1';
  static const _translationsKey = 'pronunciation-trainer-translations-v1';

  static const _bg = Color(0xFF111111);
  static const _card = Color(0xFF1A1A1A);
  static const _border = Color(0xFF2A2A2A);
  static const _accent = Color(0xFFFF9800);
  static const _ok = Color(0xFF65D69B);
  static const _muted = Color(0xFF888888);
  static const _text = Color(0xFFEEEEEE);

  final _tts = FlutterTts();
  final _recorder = AudioRecorder();
  final _playback = AudioPlayer();
  final _beepPlayer = AudioPlayer();

  List<_Phrase> _phrases = [
    _Phrase("Hello, how are you today?"),
    _Phrase("I would like to practice my pronunciation."),
    _Phrase("Could you repeat that more slowly, please?"),
  ];
  int _index = 0;
  bool _vocabularyRunning = false;
  bool _vocabShuffle = false;
  bool _vocabSavedShuffle = false;
  int _vocabCycle = 1;
  List<int> _vocabOrder = [];
  String _vocabFingerprint = '';
  int _vocabPosition = 0;

  bool _browserMode = true;
  bool _pasteSkipDuplicates = true;
  double _listenRate = 1.0;
  double _neuralRate = 0.88;
  bool _neuralRateLocked = false;
  // Общий множитель длительности пауз; 1.30 = исходные паузы +30%.
  double _pauseScale = 1.30;
  bool _analysisSimple = true;
  bool _autoPlayRecorded = true;

  // Settings from userscript
  String _difficulty = 'mid'; // easy | mid | high
  String _compareUnit = 'phoneme'; // phoneme | word
  String _neuralKeep = 'all'; // pair | all
  double _micSens = 1.0; // 0..1 — порог детектора речи (VAD), не gain микрофона
  bool _micAgc = true;
  bool _recordBeep = true;
  bool _asrVolumeMatch = true;
  int _logLevel = 0; // 0 off, 1 normal, 2 extended — по умолчанию вкл. для нейро

  String _status = '';
  String _recStatus = '';
  String _logLine = '';
  bool _autoRunning = false;
  bool _autoStopRequested = false;
  int _autoToken = 0;
  bool _recording = false;
  bool _ttsActive = false;
  bool _ttsPaused = false;
  bool _playingMine = false;

  String? _lastRecordPath;
  final _log = <String>[];

  String _curInd = '—';
  String _nextInd = '—';
  Color _curIndColor = _muted;
  Color _nextIndColor = _muted;

  bool _ttsModelReady = false;
  bool _asrFilesReady = false;
  bool _asrModelReady = false;
  bool _modelsInitializing = true;
  String _voiceId = 'bf_emma';
  String get _voiceName {
    final v = kKokoroVoices.where((e) => e.id == _voiceId);
    return v.isEmpty ? 'Emma' : v.first.name;
  }
  final _models = PronunciationModelsService();
  final _kokoro = KokoroEngine();
  final _asr = AsrEngine();
  final _audioCache = KokoroAudioCache();
  // Отдельный постоянный кэш пробников голосов. Он намеренно не входит
  // в кэш фраз и никогда не чистится кнопками очистки нейро-аудио.
  final _voicePreviewCache = KokoroVoicePreviewCache();
  int _voicePreviewToken = 0;
  // RAM-кэш — именно тот кэш, который должен давать мгновенное воспроизведение.
  // В режиме «2 файла» здесь находятся только текущая и следующая фразы.
  final Map<String, CachedWav> _ramAudioCache = {};
  final Map<String, Future<File?>> _generationFutures = {};
  Future<void>? _modelsInitFuture;
  Future<void>? _asrLoadFuture;
  Timer? _analysisAnimTimer;
  int _analysisAnimPhase = 0;
  int _audioCacheCount = 0;
  int _audioCacheBytes = 0;
  Float32List? _neuralReference16k;
  Float32List? _myAudio16k;
  bool _analysisRunning = false;
  int _asrActiveJobs = 0;
  String _analysisResult = '';
  String _translation = '';
  String _ipa = '';
  bool _translationVisible = false;
  int _transReq = 0;
  int? _lastScorePct;
  String _lastScoreLevel = '';

  // Быстрая индикация активности «как светодиод диска».
  // 140 мс заметно отличается от медленного сердечного пульса и почти не
  // создаёт нагрузки: setState вызывается только когда хотя бы один процесс занят.
  Timer? _activityBlinkTimer;
  bool _activityBlinkOn = false;
  bool _speedPanelExpanded = false;

  // Навигация по фразам: короткая визуальная вспышка + debounce генерации.
  Timer? _navFlashTimer;
  Timer? _neuralPrepareTimer;
  Timer? _idlePrefetchTimer;
  Timer? _asrPrepareTimer;
  int _navFlash = 0; // -1 = назад, +1 = вперёд
  int _phraseGenerationToken = 0;
  int _cacheEpoch = 0;
  int _indicatorToken = 0;
  bool _prefetchRunning = false;
  bool _backgroundDownloadEnabled = false;
  Future<void>? _stopFuture;
  Future<void>? _ttsShutdownFuture;

  StreamSubscription<Amplitude>? _ampSub;
  double _liveLevel = -160; // dBFS live
  double _recPeakDb = -160;
  String _micTestHint = '';

  @override
  void initState() {
    super.initState();
    _activityBlinkTimer = Timer.periodic(const Duration(milliseconds: 140), (_) {
      if (!mounted) return;
      final busy = _models.status.downloading ||
          _ttsActive ||
          _generationFutures.isNotEmpty ||
          _analysisRunning ||
          _asrLoadFuture != null;
      if (busy) {
        setState(() => _activityBlinkOn = !_activityBlinkOn);
      }
    });
    _modelsInitFuture = _init();
  }

  Future<void> _init() async {
    _log.clear(); // каждый запуск — чистый лог
    await _tts.setLanguage('en-US');
    await _tts.awaitSpeakCompletion(true);
    final p = await SharedPreferences.getInstance();
    final raw = p.getString(_phrasesKey);
    if (raw != null && raw.trim().isNotEmpty) {
      final lines = raw
          .split('\n')
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .toList();
      if (lines.isNotEmpty) {
        _phrases = lines.map((t) => _Phrase(t)).toList();
      }
    }
    final translationsRaw = p.getString(_translationsKey);
    if (translationsRaw != null) {
      try { final m = jsonDecode(translationsRaw) as Map<String, dynamic>; for (final phrase in _phrases) { phrase.translation = '${m[phrase.text] ?? ''}'; } } catch (_) {}
    }
    _index = (p.getInt(_posKey) ?? 0).clamp(0, _phrases.length - 1);
    final savedVocab = p.getString(_vocabProgressKey);
    if (savedVocab != null) {
      try {
        final v = jsonDecode(savedVocab) as Map<String, dynamic>;
        final fp = _fingerprint(_phrases);
        if (v['fingerprint'] == fp && v['order'] is List) {
          _vocabFingerprint = fp;
          _vocabCycle = (v['cycle'] as num? ?? 1).toInt().clamp(1, 3);
          _vocabPosition = (v['position'] as num? ?? 0).toInt().clamp(0, _phrases.length);
          _vocabShuffle = v['shuffle'] == true; _vocabSavedShuffle = _vocabShuffle;
          _vocabOrder = (v['order'] as List).whereType<num>().map((e) => e.toInt()).where((e) => e >= 0 && e < _phrases.length).toList();
          if (_vocabOrder.length != _phrases.length) _vocabFingerprint = '';
        }
      } catch (_) {}
    }
    _browserMode = p.getString(_modeKey) != 'neural';
    _pasteSkipDuplicates = p.getBool(_pasteSkipDupKey) ?? true;
    _listenRate = (p.getDouble(_listenRateKey) ?? 1.0).clamp(0.5, 1.0);
    _neuralRate = (p.getDouble(_neuralRateKey) ?? 0.88).clamp(0.5, 1.2);
    _neuralRateLocked = p.getBool(_neuralRateLockKey) ?? false;
    _pauseScale = (p.getDouble(_pauseScaleKey) ?? 1.30).clamp(0.5, 3.0);
    _autoPlayRecorded = p.getString(_autoPlayRecKey) != '0';
    _analysisSimple = p.getString(_analysisStyleKey) != 'detail';
    _difficulty = p.getString(_diffKey) ?? 'mid';
    _compareUnit = p.getString(_compareKey) ?? 'phoneme';
    _neuralKeep = p.getString(_keepKey) ?? 'all';
    _micSens = (p.getDouble(_micSensKey) ?? 1.0).clamp(0.0, 1.0);
    _micAgc = p.getString(_micAgcKey) != '0';
    // true по умолчанию; миграция со старого string '0'/'1'
    try {
      if (p.containsKey(_beepKey)) {
        final b = p.getBool(_beepKey);
        if (b != null) {
          _recordBeep = b;
        } else {
          final s = p.getString(_beepKey);
          _recordBeep = s != '0';
        }
      } else {
        _recordBeep = true;
      }
    } catch (_) {
      _recordBeep = true;
    }
    _asrVolumeMatch = p.getString(_asrVolKey) != '0';
    _logLevel = p.getInt(_logKey) ?? 0;
    _voiceId = p.getString(_voiceKey) ?? 'bf_emma';
    if (mounted) setState(() {});
    _refreshNeuralIndicators();
    _onPhraseChanged();
    // прогрев сигнала, чтобы первый ручной Record не молчал
    try {
      await _beepPlayer.setAsset('assets/blim.wav');
    } catch (_) {}
    // заранее спрашиваем микрофон — иначе Auto молчит до первого захода в настройки
    try {
      final ok = await _recorder.hasPermission();
      if (!ok) {
        _logMsg('микрофон: нет разрешения (запросится при записи)', level: 1);
      }
    } catch (e) {
      _logMsg('mic perm: $e', level: 1);
    }
    try {
      await _tts.setSpeechRate((_listenRate * 0.55).clamp(0.2, 0.9));
    } catch (_) {}

    _models.onLog = (msg, {int level = 1}) => _logMsg(msg, level: level);
    _models.onStatus = () {
      if (!mounted) return;
      setState(() {
        _ttsModelReady = _models.status.ttsReady;
        _asrFilesReady = _models.status.asrReady;
        if (_models.status.progressText.isNotEmpty) {
          _status = _models.status.progressText;
        }
      });
    };
    await _models.refreshReady(voiceId: _voiceId);
    _ttsModelReady = _models.status.ttsReady;
    _asrFilesReady = _models.status.asrReady;

    // Если при прошлом запуске был выбран «Нейро», не ждём переключения
    // Браузерный → Нейро. Сразу поднимаем модели, ASR и кэш.
    if (!_browserMode) {
      if (!_ttsModelReady || !_asrFilesReady) {
        await _startBackgroundDownloadGuard();
        try {
          await _models.ensureModels(voiceId: _voiceId);
        } catch (e) {
          _logMsg('ensureModels error: $e', level: 0);
          // После первой загрузки native иногда падает — не держим «Нейро».
          _browserMode = true;
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString(_modeKey, 'browser');
        } finally {
          await _stopBackgroundDownloadGuard();
        }
        _ttsModelReady = _models.status.ttsReady;
        _asrFilesReady = _models.status.asrReady;
      }
      // ASR загружаем лениво — только перед первым реальным сравнением.
    }

    await _onPhraseChanged(prepareNeural: false);
    await _refreshAudioCacheStats();
    _modelsInitializing = false;
    if (mounted) setState(() {});

    // Прогрев Kokoro — только после короткой паузы и в try/catch.
    // Сразу после первой распаковки моделей нативный runtime на части
    // устройств падал при немедленном generate().
    if (!_browserMode && _ttsModelReady && mounted) {
      Future<void>.delayed(const Duration(milliseconds: 800), () async {
        if (!mounted || _browserMode || !_ttsModelReady) return;
        try {
          await _runIdlePrefetch(_phraseGenerationToken);
        } catch (e) {
          _logMsg('neural prefetch crash-guard: $e', level: 0);
          if (!mounted) return;
          setState(() {
            _browserMode = true;
            _status = 'Нейро недоступен, включён браузерный режим';
          });
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString(_modeKey, 'browser');
        }
      });
    }
  }

  Future<void> _refreshAudioCacheStats() async {
    try {
      final n = await _audioCache.count();
      final b = await _audioCache.bytes();
      if (!mounted) return;
      setState(() {
        _audioCacheCount = n;
        _audioCacheBytes = b;
      });
    } catch (_) {}
  }

  Future<void> _activateNeuralMode() async {
    final init = _modelsInitFuture;
    if (init != null) await init;
    if (_browserMode) return;
    if (!_ttsModelReady || !_asrFilesReady) {
      try {
        await _downloadModels();
      } catch (e) {
        _logMsg('downloadModels error: $e', level: 0);
        if (!mounted) return;
        setState(() {
          _browserMode = true;
          _status = 'Не удалось загрузить нейромодели';
        });
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(_modeKey, 'browser');
        return;
      }
    }
    // Прогрев с задержкой и защитой от native-crash после первой установки.
    if (_ttsModelReady) {
      Future<void>.delayed(const Duration(milliseconds: 800), () async {
        if (!mounted || _browserMode || !_ttsModelReady) return;
        try {
          await _runIdlePrefetch(_phraseGenerationToken);
        } catch (e) {
          _logMsg('activateNeural prefetch: $e', level: 0);
          if (!mounted) return;
          setState(() {
            _browserMode = true;
            _status = 'Нейро недоступен, включён браузерный режим';
          });
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString(_modeKey, 'browser');
        }
      });
    }
    if (mounted) setState(() {});
  }

  Future<void> _waitForNativeWorkBeforeModelReset() async {
    _cacheEpoch++;
    _phraseGenerationToken++;
    _neuralPrepareTimer?.cancel();
    _neuralPrepareTimer = null;
    _idlePrefetchTimer?.cancel();
    _idlePrefetchTimer = null;
    _prefetchRunning = false;
    try { await _playback.stop(); } catch (_) {}
    try { await _tts.stop(); } catch (_) {}
    _ttsActive = false;
    _ttsPaused = false;

    // Не освобождаем native Kokoro, пока его generate() ещё работает.
    // Иначе именно на очистке/перезагрузке можно получить native crash.
    final pendingTts = List<Future<File?>>.from(_generationFutures.values);
    if (pendingTts.isNotEmpty) {
      if (mounted) setState(() => _status = 'Завершаю текущую генерацию…');
      try { await Future.wait(pendingTts, eagerError: false); } catch (_) {}
    }

    if (_models.status.downloading) {
      if (mounted) setState(() => _status = 'Жду завершения загрузки моделей…');
    }
    await _models.waitForIdle();
    try {
      await _asrLoadFuture;
    } catch (_) {}
    try { await _asr.dispose(); } catch (_) {}
    _asrModelReady = false;
    _neuralReference16k = null;
    _lastRefAsr = null;
    _lastRefAsrAudio = null;
    _lastMineAsr = null;
    _lastMineAsrAudio = null;
    try { await _kokoro.dispose(); } catch (_) {}
  }

  Future<void> _startBackgroundDownloadGuard() async {
    if (!Platform.isAndroid || _backgroundDownloadEnabled) return;
    try {
      final initialized = await FlutterBackground.initialize(
        androidConfig: FlutterBackgroundAndroidConfig(
          notificationTitle: 'VocaTone — загрузка нейромоделей',
          notificationText: 'Загрузка продолжится в фоне',
          notificationImportance: AndroidNotificationImportance.normal,
          notificationIcon: const AndroidResource(
            name: 'ic_launcher',
            defType: 'mipmap',
          ),
          enableWifiLock: true,
          shouldRequestBatteryOptimizationsOff: true,
        ),
      );
      if (!initialized) {
        _logMsg('Фоновая загрузка: не удалось включить режим фоновой работы', level: 1);
        return;
      }
      final enabled = await FlutterBackground.enableBackgroundExecution();
      _backgroundDownloadEnabled = enabled;
      if (enabled) {
        _logMsg('✓ Фоновая загрузка включена', level: 1);
      } else {
        _logMsg('Фоновая загрузка не включена — продолжаю в обычном режиме', level: 1);
      }
    } catch (e) {
      _logMsg('Фоновая загрузка: $e', level: 1);
    }
  }

  Future<void> _stopBackgroundDownloadGuard() async {
    if (!Platform.isAndroid || !_backgroundDownloadEnabled) return;
    try {
      await FlutterBackground.disableBackgroundExecution();
    } catch (_) {}
    _backgroundDownloadEnabled = false;
  }

  Future<void> _downloadModels({bool forceReload = false}) async {
    // Never start a second model load while the screen is still initializing.
    final init = _modelsInitFuture;
    if (init != null) await init;
    if (forceReload) {
      _asrFilesReady = false;
      _ttsModelReady = false;
      await _waitForNativeWorkBeforeModelReset();
      await _models.clearModels();
    }
    await _startBackgroundDownloadGuard();
    setState(() {
      if (_logLevel < 1) _logLevel = 1;
      _status = 'Загрузка нейромоделей…';
    });
    await _persist();
    try {
      await _models.ensureModels(voiceId: _voiceId);
    } finally {
      await _stopBackgroundDownloadGuard();
    }
    _asrFilesReady = _models.status.asrReady;
    if (mounted) {
      setState(() {
        _ttsModelReady = _models.status.ttsReady;
        _asrFilesReady = _models.status.asrReady;
        _status = _models.status.error.isNotEmpty
            ? _models.status.error
            : (_models.status.ttsReady && _models.status.asrReady
                ? 'Модели готовы (ASR-файлы ✓ · TTS ✓, ASR Session загружается в фоне)'
                : _models.status.progressText);
      });
    }
    if (_ttsModelReady && !_browserMode) _scheduleNeuralIdleWork();
  }

  Future<void> _loadAsrSession() {
    if (_asrModelReady) return Future<void>.value();
    final running = _asrLoadFuture;
    if (running != null) return running;
    final future = _loadAsrSessionImpl();
    _asrLoadFuture = future;
    return future.whenComplete(() {
      if (identical(_asrLoadFuture, future)) _asrLoadFuture = null;
    });
  }

  Future<void> _loadAsrSessionImpl() async {
    try {
      final onnx = await _models.asrOnnxFile();
      final vocab = await _models.asrVocabFile();
      if (onnx == null || vocab == null) throw StateError('ASR files not found');
      _logMsg('ASR: загрузка ONNX Session…');
      await _asr.load(onnxPath: onnx.path, vocabPath: vocab.path);
      _asrModelReady = true;
      _logMsg('✓ ASR ONNX Session готов');
      if (_neuralReference16k != null) {
        unawaited(_preAnalyzeReference());
      }
    } catch (e) {
      _asrModelReady = false;
      _logMsg('ASR Session error: $e');
    }
    if (mounted) setState(() {});
  }

  Future<void> _persist() async {
    final p = await SharedPreferences.getInstance();
    final previous = (p.getString(_phrasesKey) ?? '')
        .split('\n')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    final current = _phrases.map((e) => e.text.trim()).where((s) => s.isNotEmpty).toList();
    final currentSet = current.map((s) => s.toLowerCase()).toSet();
    final previousSet = previous.map((s) => s.toLowerCase()).toSet();
    for (final oldPhrase in previous) {
      if (!currentSet.contains(oldPhrase.toLowerCase())) {
        await DictionarySyncService.instance.notePhraseDeleted(oldPhrase);
      }
    }
    for (final phrase in current) {
      if (!previousSet.contains(phrase.toLowerCase())) {
        await DictionarySyncService.instance.notePhraseAdded(phrase);
      }
    }
    await p.setString(_phrasesKey, current.join('\n'));
    await p.setString('abaTrainerSyncUpdatedAtV1', DateTime.now().toUtc().toIso8601String());
    DictionarySyncService.instance.scheduleSync();
    await p.setString(_translationsKey, jsonEncode({for (final e in _phrases) e.text: e.translation}));
    await p.setInt(_posKey, _index);
    await p.setString(_modeKey, _browserMode ? 'browser' : 'neural');
    await p.setBool(_pasteSkipDupKey, _pasteSkipDuplicates);
    await p.setDouble(_listenRateKey, _listenRate);
    await p.setDouble(_neuralRateKey, _neuralRate);
    await p.setBool(_neuralRateLockKey, _neuralRateLocked);
    await p.setDouble(_pauseScaleKey, _pauseScale);
    await p.setString(_autoPlayRecKey, _autoPlayRecorded ? '1' : '0');
    await p.setString(_analysisStyleKey, _analysisSimple ? 'simple' : 'detail');
    await p.setString(_diffKey, _difficulty);
    await p.setString(_compareKey, _compareUnit);
    await p.setString(_keepKey, _neuralKeep);
    await p.setDouble(_micSensKey, _micSens);
    await p.setString(_micAgcKey, _micAgc ? '1' : '0');
    await p.setBool(_beepKey, _recordBeep);
    await p.setString(_asrVolKey, _asrVolumeMatch ? '1' : '0');
    await p.setInt(_logKey, _logLevel);
    await p.setString(_voiceKey, _voiceId);
  }

  _Phrase get _current =>
      _phrases.isEmpty ? _Phrase('') : _phrases[_index.clamp(0, _phrases.length - 1)];

  void _logMsg(String s, {int level = 1}) {
    if (_logLevel < level) return;
    _log.add(s);
    if (_log.length > 200) _log.removeAt(0);
    if (mounted) setState(() => _logLine = s);
  }

  Future<CachedWav?> _loadRamOrDiskCache({required String text}) async {
    final key = _audioCache.key(
      text: text,
      voiceId: _voiceId,
      speed: _neuralRate,
    );
    final ram = _ramAudioCache[key];
    if (ram != null) return ram;
    final file = await _audioCache.get(
      text: text,
      voiceId: _voiceId,
      speed: _neuralRate,
    );
    if (file == null) return null;
    final wav = await _audioCache.read(file);
    // «Все» сохраняет все WAV на диске, но в RAM удерживаем только
    // текущую и следующую фразы — как в Windows-версии тренажёра.
    if (_allowedRamCacheKeys().contains(key)) {
      _ramAudioCache[key] = wav;
    }
    return wav;
  }

  Set<String> _allowedRamCacheKeys() {
    if (_phrases.isEmpty) return <String>{};
    final ids = <int>{_index};
    if (_phrases.length > 1) ids.add((_index + 1) % _phrases.length);
    return ids.map((i) => _audioCache.key(
      text: _phrases[i].text.trim(),
      voiceId: _voiceId,
      speed: _neuralRate,
    )).toSet();
  }

  Set<String> _allowedCacheKeys() {
    if (_phrases.isEmpty) return <String>{};
    if (_neuralKeep == 'all') {
      return _phrases.map((p) => _audioCache.key(
        text: p.text.trim(),
        voiceId: _voiceId,
        speed: _neuralRate,
      )).toSet();
    }
    final ids = <int>{_index, (_index + 1) % _phrases.length};
    return ids.map((i) => _audioCache.key(
      text: _phrases[i].text.trim(),
      voiceId: _voiceId,
      speed: _neuralRate,
    )).toSet();
  }

  void _pruneRamCache() {
    // Политика «Все» относится к дисковому кэшу, а не к оперативной памяти.
    final allowed = _allowedRamCacheKeys();
    _ramAudioCache.removeWhere((key, _) => !allowed.contains(key));
  }

  Future<void> _refreshNeuralIndicators() async {
    final request = ++_indicatorToken;
    if (_browserMode || _phrases.isEmpty) {
      if (!mounted) return;
      setState(() {
        _curInd = '—'; _nextInd = '—';
        _curIndColor = _muted; _nextIndColor = _muted;
      });
      return;
    }

    final texts = <String>[_current.text.trim()];
    if (_phrases.length > 1) {
      texts.add(_phrases[(_index + 1) % _phrases.length].text.trim());
    }
    final states = <String>[];
    for (final text in texts) {
      final key = _audioCache.key(
        text: text, voiceId: _voiceId, speed: _neuralRate,
      );
      if (_generationFutures.containsKey(key)) {
        states.add('⏳ …');
        continue;
      }
      if (_ramAudioCache.containsKey(key)) {
        states.add('✓ готов');
        continue;
      }
      final file = await _audioCache.get(
        text: text, voiceId: _voiceId, speed: _neuralRate,
      );
      states.add(file != null ? '✓ готов' : '—');
      if (request != _indicatorToken) return;
    }
    while (states.length < 2) states.add('—');
    if (!mounted || request != _indicatorToken) return;
    setState(() {
      _curInd = states[0];
      _nextInd = states[1];
      _curIndColor = states[0].startsWith('✓') ? _ok : states[0].startsWith('⏳') ? _accent : _muted;
      _nextIndColor = states[1].startsWith('✓') ? _ok : states[1].startsWith('⏳') ? _accent : _muted;
    });
  }

  bool _canBackgroundPrefetch() {
    // TTS generation lives in the dedicated Kokoro worker. Playback, recording,
    // ASR comparison and Auto are independent UI/native jobs and must not
    // prevent the worker from preparing the next phrase.
    return mounted &&
        !_browserMode &&
        _ttsModelReady &&
        !_models.status.downloading &&
        _phrases.isNotEmpty;
  }

  void _scheduleAsrIdleLoad() {
    _asrPrepareTimer?.cancel();
    _asrPrepareTimer = null;
    if (_browserMode || !_asrFilesReady || _asrModelReady || !mounted) return;
    _asrPrepareTimer = Timer(const Duration(seconds: 3), () async {
      _asrPrepareTimer = null;
      if (!mounted || _browserMode || !_asrFilesReady || _asrModelReady) return;
      if (_models.status.downloading || _generationFutures.isNotEmpty || _ttsActive || _recording || _analysisRunning) {
        _scheduleAsrIdleLoad();
        return;
      }
      _logMsg('ASR: свободное время — загружаю ONNX Session…');
      await _loadAsrSession();
    });
  }

  void _scheduleNeuralIdleWork() {
    _neuralPrepareTimer?.cancel();
    _neuralPrepareTimer = null;
    _idlePrefetchTimer?.cancel();
    _idlePrefetchTimer = null;
    final token = _phraseGenerationToken;
    if (_browserMode || !_ttsModelReady || _phrases.isEmpty) return;

    // В Auto генерация должна идти независимо от воспроизведения/записи,
    // поэтому запускаем подготовку сразу. В ручной навигации оставляем
    // короткий debounce, чтобы быстрый скролл не создавал лишние запросы.
    if (_autoRunning) {
      unawaited(_runIdlePrefetch(token));
      return;
    }
    _neuralPrepareTimer = Timer(const Duration(seconds: 1), () {
      if (token != _phraseGenerationToken || !_canBackgroundPrefetch()) return;
      unawaited(_runIdlePrefetch(token));
    });
  }

  Future<void> _runIdlePrefetch(int token) async {
    if (_prefetchRunning || token != _phraseGenerationToken || !_canBackgroundPrefetch()) return;
    _prefetchRunning = true;
    try {
      await _applyCachePolicy();
      if (token != _phraseGenerationToken || !_canBackgroundPrefetch()) return;
      // Сначала всегда текущая и следующая. Это нужно даже в режиме «Все».
      final first = _index;
      await _ensureCachedPhrase(first, background: false, token: token);
      if (token != _phraseGenerationToken || !_canBackgroundPrefetch()) return;
      if (_phrases.length > 1) {
        await _ensureCachedPhrase((_index + 1) % _phrases.length, background: true, token: token);
      }

      // В режиме «Все» последовательно проверяем весь список: существующие WAV
      // остаются на диске и не генерируются повторно, отсутствующие создаются.
      // В RAM при этом удерживается только текущая и следующая фразы.
      if (_neuralKeep == 'all' && token == _phraseGenerationToken) {
        for (var offset = 2; offset < _phrases.length; offset++) {
          if (token != _phraseGenerationToken || !_canBackgroundPrefetch()) return;
          final idx = (_index + offset) % _phrases.length;
          await _ensureCachedPhrase(idx, background: true, token: token);
        }
      }
    } finally {
      _prefetchRunning = false;
      if (mounted && token == _phraseGenerationToken) {
        if (_neuralKeep == 'all') {
          unawaited(_shutdownTtsIfAllPhrasesCached(token));
        }
        unawaited(_refreshNeuralIndicators());
        _scheduleAsrIdleLoad();
      }
    }
  }

  Future<void> _shutdownTtsIfAllPhrasesCached(int token) async {
    if (_neuralKeep != 'all' || token != _phraseGenerationToken ||
        _phrases.isEmpty || _generationFutures.isNotEmpty) return;

    // Проверяем наличие файлов без чтения WAV/PCM в RAM.
    for (final phrase in _phrases) {
      if (token != _phraseGenerationToken || !mounted) return;
      final file = await _audioCache.get(
        text: phrase.text.trim(), voiceId: _voiceId,
        speed: _neuralRate,
      );
      if (file == null) return;
    }
    // Повторная проверка после await: пользователь мог добавить/заменить фразы
    // или сменить голос, пока проверялся дисковый кэш.
    if (token != _phraseGenerationToken || _generationFutures.isNotEmpty ||
        _neuralKeep != 'all') return;

    final existing = _ttsShutdownFuture;
    if (existing != null) {
      try { await existing; } catch (_) {}
      return;
    }
    _logMsg('Все фразы сохранены на диске — освобождаю ресурсы нейро TTS');
    final shutdown = _kokoro.dispose();
    _ttsShutdownFuture = shutdown;
    try {
      await shutdown;
      _logMsg('Нейро TTS остановлен до следующего набора фраз или смены голоса');
    } catch (e) {
      _logMsg('Ошибка остановки нейро TTS: $e', level: 0);
    } finally {
      if (identical(_ttsShutdownFuture, shutdown)) _ttsShutdownFuture = null;
    }
  }

  Future<void> _stopTtsWorkerAfterPendingGeneration() async {
    _neuralPrepareTimer?.cancel();
    _neuralPrepareTimer = null;
    _idlePrefetchTimer?.cancel();
    _idlePrefetchTimer = null;
    final pending = List<Future<File?>>.from(_generationFutures.values);
    if (pending.isNotEmpty) {
      try { await Future.wait(pending, eagerError: false); } catch (_) {}
    }
    final shutdown = _ttsShutdownFuture;
    if (shutdown != null) {
      try { await shutdown; } catch (_) {}
    }
    try { await _kokoro.dispose(); } catch (_) {}
  }


  Future<void> _applyCachePolicy() async {
    if (_phrases.isEmpty) return;
    // Дисковая политика зависит от режима, RAM-политика — никогда:
    // в памяти остаются только текущая и следующая фразы.
    _pruneRamCache();
    if (_neuralKeep == 'pair') {
      await _audioCache.pruneToKeys(_allowedCacheKeys());
      await _refreshAudioCacheStats();
    }
  }

  Future<void> _prepareNeuralCache({int? token}) async {
    // Старые вызовы из UI/настроек оставляем совместимыми, но они больше
    // не имеют права запускать весь список. Фактическая работа — через idle.
    if (token != null && token != _phraseGenerationToken) return;
    _scheduleNeuralIdleWork();
  }

  Future<File?> _ensureCachedPhrase(int idx, {bool background = false, int? token}) async {
    if (_browserMode || !_ttsModelReady || _phrases.isEmpty) return null;
    final generationToken = token ?? _phraseGenerationToken;
    final cacheEpoch = _cacheEpoch;
    if (generationToken != _phraseGenerationToken) return null;
    final text = _phrases[idx].text.trim();
    if (text.isEmpty) return null;
    final voiceId = _voiceId;
    final speed = _neuralRate;
    final key = _audioCache.key(text: text, voiceId: voiceId, speed: speed);
    final existingFuture = _generationFutures[key];
    if (existingFuture != null) {
      if (!background) await existingFuture;
      return existingFuture;
    }

    final existingFile = await _audioCache.get(
      text: text, voiceId: voiceId, speed: speed,
    );
    if (existingFile != null) {
      // При проверке всего списка не загружаем каждый WAV в PCM. В RAM читаем
      // только текущую/следующую фразу, если её ещё нет в оперативном кэше.
      if (_allowedRamCacheKeys().contains(key) && !_ramAudioCache.containsKey(key)) {
        final wav = await _audioCache.read(existingFile);
        if (generationToken == _phraseGenerationToken && cacheEpoch == _cacheEpoch &&
            _allowedRamCacheKeys().contains(key)) {
          _ramAudioCache[key] = wav;
        }
      }
      await _refreshNeuralIndicators();
      return existingFile;
    }

    final future = () async {
      if (mounted) setState(() {
        if (idx == _index) { _curInd = '⏳ …'; _curIndColor = _accent; }
        if (idx == (_index + 1) % _phrases.length) { _nextInd = '⏳ …'; _nextIndColor = _accent; }
      });
      try {
        final shuttingDown = _ttsShutdownFuture;
        if (shuttingDown != null) {
          try { await shuttingDown; } catch (_) {}
        }
        if (generationToken != _phraseGenerationToken || cacheEpoch != _cacheEpoch) return null;
        _logMsg('${background ? 'фон' : 'текущая'}: генерирую «$text»');
        final modelDir = await _models.sherpaTtsModelDir();
        final t0 = DateTime.now();
        final samples = await _kokoro.synthesize(
          text: text, modelDir: modelDir.path, speed: speed,
          voiceId: voiceId,
        );
        // Если пользователь успел перелистнуть фразы, не превращаем старый
        // результат в «готовый» для новой пары и не раздуваем кэш.
        final stillRelevant = _allowedCacheKeys().contains(key);
        if (cacheEpoch != _cacheEpoch ||
            !stillRelevant ||
            voiceId != _voiceId ||
            speed != _neuralRate) {
          _logMsg('TTS результат устарел — не сохраняю «$text»', level: 2);
          return null;
        }
        final file = await _audioCache.put(
          text: text, voiceId: voiceId, speed: speed,
          samples: samples, sampleRate: 24000,
        );
        if (_allowedRamCacheKeys().contains(key)) {
          _ramAudioCache[key] = CachedWav(samples, 24000);
        }
        _logMsg('CACHE STORE: «$text» · ${(DateTime.now().difference(t0).inMilliseconds / 1000).toStringAsFixed(1)} s');
        await _refreshAudioCacheStats();
        return file;
      } catch (e) {
        _logMsg('CACHE generation error: $e');
        return null;
      } finally {
        _generationFutures.remove(key);
        _pruneRamCache();
        await _refreshNeuralIndicators();
      }
    }();
    _generationFutures[key] = future;
    return future;
  }

  int _autoPauseMs(String text) {
    final words =
        text.trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).length;
    double sec;
    if (words <= 3) {
      sec = 0.7;
    } else if (words >= 20) {
      sec = 6;
    } else {
      sec = 0.7 + (words - 3) * (5.3 / 17);
    }
    sec = (sec * 10).round() / 10;
    return (sec * 1000 * _pauseScale).round();
  }

  Future<bool> _sleepMs(int ms) async {
    final step = 100;
    var left = ms;
    while (left > 0) {
      if (_autoStopRequested) return false;
      final d = left > step ? step : left;
      await Future<void>.delayed(Duration(milliseconds: d));
      left -= d;
    }
    return !_autoStopRequested;
  }

  Future<void> _speakBrowser(String text) async {
    if (text.isEmpty) return;
    final stop = _stopFuture;
    if (stop != null) { try { await stop; } catch (_) {} }
    setState(() {
      _ttsActive = true;
      _ttsPaused = false;
      _status = 'Браузерный TTS…';
    });
    await _tts.setSpeechRate((_listenRate * 0.55).clamp(0.2, 0.9));
    await _tts.speak(text);
    if (mounted) {
      setState(() {
        _ttsActive = false;
        _status = '';
      });
    }
  }

  Future<void> _speakRussian(String text) async {
    if (text.trim().isEmpty) return;
    try { await _tts.setLanguage('ru-RU'); } catch (_) {}
    await _speakBrowser(text);
    try { await _tts.setLanguage('en-US'); } catch (_) {}
  }

  Future<void> _stopSpeak() async {
    await _tts.stop();
    if (mounted) setState(() => _ttsActive = false);
  }

  Future<void> _toggleSpeechPlayback() async {
    if (!_ttsActive) return;
    try {
      if (_browserMode) {
        if (_ttsPaused) {
          // flutter_tts не имеет отдельного resume на Android; повторный
          // speak после pause продолжает текущую очередь TTS на поддерживаемых
          // движках.
          _ttsPaused = false;
          await _tts.speak(_current.text);
          if (mounted) setState(() => _status = 'Браузерный TTS…');
        } else {
          await _tts.pause();
          _ttsPaused = true;
          if (mounted) setState(() => _status = 'Пауза');
        }
      } else {
        if (_playback.playing) {
          await _playback.pause();
          _ttsPaused = true;
          if (mounted) setState(() => _status = 'Пауза');
        } else {
          _ttsPaused = false;
          await _playback.play();
          if (mounted) setState(() => _status = 'Нейро TTS…');
        }
      }
    } catch (e) {
      _logMsg('pause/resume: $e', level: 2);
    }
  }

  Future<bool> _playNeural() async {
    if (_ttsActive) return false;
    final init = _modelsInitFuture;
    if (init != null) await init;
    if (_browserMode) return false;
    if (!_ttsModelReady) {
      if (mounted) setState(() => _status = 'Нейро-модель ещё не готова');
      return false;
    }
    final text = _current.text.trim();
    if (text.isEmpty) return false;
    final stop = _stopFuture;
    if (stop != null) { try { await stop; } catch (_) {} }

    setState(() { _ttsActive = true; _ttsPaused = false; _status = 'Нейро TTS…'; });
    final key = _audioCache.key(text: text, voiceId: _voiceId, speed: _neuralRate);
    try {
      CachedWav? cached = _ramAudioCache[key];
      if (cached != null) {
        _logMsg('CACHE HIT RAM: «$text»');
      } else {
        cached = await _loadRamOrDiskCache(text: text);
        if (cached != null) _logMsg('CACHE HIT DISK → RAM: «$text»');
      }
      if (cached == null) {
        final file = await _ensureCachedPhrase(_index);
        if (file == null) return false;
        cached = _ramAudioCache[key] ?? await _loadRamOrDiskCache(text: text);
        if (cached == null) throw StateError('Кэш создан, но аудио не прочиталось');
      }

      _neuralReference16k = _resample(cached.samples, cached.sampleRate, 16000);
      _lastRefAsr = null; _lastRefAsrAudio = null;
      _lastMineAsr = null; _lastMineAsrAudio = null;
      _analysisResult = '';
      if (_asrModelReady) unawaited(_preAnalyzeReference());

      // В RAM уже лежит PCM — никаких повторных чтений диска и генерации перед Play.
      final wav = KokoroEngine.floatToWav(cached.samples, sampleRate: cached.sampleRate);
      // Воспроизводим прямо из RAM-кэша. Файл kokoro_play_*.wav больше не
      // создаётся перед каждым нажатием — это убирает лишнюю задержку.
      await _playback.stop();
      await _playback.setAudioSource(_MemoryWavSource(wav));
      await _playback.setVolume(1.0);
      // Listen speed is playback-only: it does not change the generated/cache
      // variant. just_audio/ExoPlayer keeps pitch at the normal playback pitch.
      await _playback.setSpeed(_listenRate);
      await _playback.play();
      await _playback.playerStateStream.firstWhere((s) =>
        s.processingState == ProcessingState.completed || s.processingState == ProcessingState.idle,
      ).timeout(const Duration(seconds: 120), onTimeout: () => _playback.playerState);
      if (mounted) setState(() => _status = 'Нейро TTS ✓');
      return true;
    } catch (e, st) {
      _logMsg('Kokoro error: $e');
      _logMsg('$st', level: 2);
      if (mounted) setState(() => _status = 'Нейро TTS ошибка: $e');
      return false;
    } finally {
      if (mounted) setState(() { _ttsActive = false; _ttsPaused = false; });
    }
  }

  /// Сигнал перед записью — assets/blim.wav (короткий, из вложения пользователя).
  Future<void> _playBeep() async {
    try {
      await _beepPlayer.stop();
      // Копируем asset во временный файл каждый раз, чтобы не залипал старый кэш just_audio
      final bytes = await rootBundle.load('assets/blim.wav');
      final dir = await getTemporaryDirectory();
      final path = '${dir.path}/blim_beep_v2.wav';
      final f = File(path);
      await f.writeAsBytes(
        bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
        flush: true,
      );
      await _beepPlayer.setFilePath(path);
      await _beepPlayer.setVolume(1.0);
      await _beepPlayer.seek(Duration.zero);
      await _beepPlayer.play();
      await _beepPlayer.playerStateStream
          .firstWhere(
            (s) =>
                s.processingState == ProcessingState.completed ||
                s.processingState == ProcessingState.idle,
          )
          .timeout(const Duration(seconds: 3), onTimeout: () => _beepPlayer.playerState);
      await Future<void>.delayed(const Duration(milliseconds: 40));
    } catch (e) {
      _logMsg('beep: $e', level: 1);
      try {
        // fallback: второй asset-путь
        await _beepPlayer.setAsset('assets/blim.wav');
        await _beepPlayer.play();
        await Future<void>.delayed(const Duration(milliseconds: 700));
      } catch (e2) {
        _logMsg('beep fallback: $e2', level: 1);
        try {
          SystemSound.play(SystemSoundType.alert);
        } catch (_) {}
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
    }
  }

  /// Колокольчик: фундаментала + обертоны с экспоненциальным затуханием.
  Uint8List _makeBellWav() {
    const sampleRate = 22050;
    final samples = <int>[];
    void chime(List<double> partials, int ms, double vol) {
      final n = (sampleRate * ms / 1000).round();
      for (var i = 0; i < n; i++) {
        final t = i / sampleRate;
        final env = math.exp(-t * 4.5) * (1 - math.exp(-t * 80));
        var s = 0.0;
        for (var p = 0; p < partials.length; p++) {
          final amp = 1.0 / (p + 1);
          s += math.sin(2 * math.pi * partials[p] * t) * amp;
        }
        final v = (s * vol * env * 28000).round();
        samples.add(v.clamp(-32768, 32767));
      }
    }
    // два удара «колокольчика»
    chime([1046.5, 2093.0, 3139.5], 280, 0.85); // C6
    for (var i = 0; i < (sampleRate * 0.08).round(); i++) {
      samples.add(0);
    }
    chime([784.0, 1568.0, 2352.0], 420, 0.7); // G5

    final dataSize = samples.length * 2;
    final bytes = BytesBuilder();
    void u32(int v) {
      bytes.add([v & 0xff, (v >> 8) & 0xff, (v >> 16) & 0xff, (v >> 24) & 0xff]);
    }
    void u16(int v) {
      bytes.add([v & 0xff, (v >> 8) & 0xff]);
    }
    bytes.add('RIFF'.codeUnits);
    u32(36 + dataSize);
    bytes.add('WAVE'.codeUnits);
    bytes.add('fmt '.codeUnits);
    u32(16);
    u16(1);
    u16(1);
    u32(sampleRate);
    u32(sampleRate * 2);
    u16(2);
    u16(16);
    bytes.add('data'.codeUnits);
    u32(dataSize);
    for (final s in samples) {
      final v = s < 0 ? s + 65536 : s;
      bytes.add([v & 0xff, (v >> 8) & 0xff]);
    }
    return bytes.toBytes();
  }

  /// VAD: ждём начало речи, пишем, режем по тишине ~1.2 с.
  Future<bool> _runRecordingSession({required bool auto}) async {
    if (_recording) return false;
    try {
      final hasPerm = await _recorder.hasPermission();
      if (!hasPerm) {
        setState(() => _recStatus = 'Нет доступа к микрофону');
        return false;
      }

      final needBeep = auto || _recordBeep;
      if (needBeep) {
        setState(() => _recStatus = 'Сигнал…');
        await _playBeep();
        if (_autoStopRequested) return false;
      }

      final dir = await getTemporaryDirectory();
      final path =
          '${dir.path}/pron_rec_${DateTime.now().millisecondsSinceEpoch}.wav';

      setState(() {
        _recording = true;
        _recStatus = 'Жду голос…';
        _micTestHint = 'Жду голос…';
        _recPeakDb = -160;
        _liveLevel = -160;
      });

      await _recorder.start(
        const RecordConfig(
          encoder: AudioEncoder.wav,
          sampleRate: 16000,
          numChannels: 1,
        ),
        path: path,
      );

      // Порог: при чувствительности 1.0 ≈ -28 dB, при 0.0 ≈ -12 dB (строже = тише игнор)
      // Порог начала записи: 100% → легче ловит речь (−48 dB); 0% → только громкая (−12 dB)
      final thresholdDb = -48 + (1.0 - _micSens) * 36;
      const silenceMs = 1200;
      const preRollMs = 12000;
      const maxMs = 45000;

      var speechStarted = false;
      var lastSpeechAt = DateTime.now();
      final t0 = DateTime.now();

      final ampCompleter = Completer<void>();
      await _ampSub?.cancel();
      _ampSub = _recorder
          .onAmplitudeChanged(const Duration(milliseconds: 80))
          .listen((amp) {
        if (!_recording || _autoStopRequested) return;
        final level = amp.current; // dBFS
        final now = DateTime.now();
        final elapsed = now.difference(t0).inMilliseconds;

        _liveLevel = level;
        if (level > _recPeakDb) _recPeakDb = level;
        if (level >= thresholdDb) {
          if (!speechStarted) {
            speechStarted = true;
            if (mounted) {
              setState(() {
                _recStatus = 'Запись… говорите';
                _micTestHint = 'Голос обнаружен';
              });
            }
          } else if (mounted) {
            // лёгкое обновление индикатора уровня
            setState(() {});
          }
          lastSpeechAt = now;
        }

        if (!speechStarted && elapsed > preRollMs) {
          // не дождались голоса
          if (!ampCompleter.isCompleted) ampCompleter.complete();
          return;
        }
        if (speechStarted &&
            now.difference(lastSpeechAt).inMilliseconds >= silenceMs) {
          if (!ampCompleter.isCompleted) ampCompleter.complete();
          return;
        }
        if (elapsed >= maxMs) {
          if (!ampCompleter.isCompleted) ampCompleter.complete();
        }
      });

      // fallback если amplitude stream не сработает
      final fallback = Future<void>.delayed(const Duration(milliseconds: maxMs));
      await Future.any([ampCompleter.future, fallback]);

      await _ampSub?.cancel();
      _ampSub = null;

      String? outPath;
      try {
        outPath = await _recorder.stop();
      } catch (_) {}
      outPath ??= path;

      if (!speechStarted) {
        if (mounted) {
          setState(() {
            _recording = false;
            _recStatus = 'Голос не обнаружен';
          });
        }
        try {
          if (outPath != null) File(outPath).deleteSync();
        } catch (_) {}
        return false;
      }

      Float32List? recordedPcm;
      try {
        if (outPath != null && File(outPath).existsSync()) {
          recordedPcm = await _readWavPcm16(File(outPath));
          recordedPcm = _trimSilenceForAsr(recordedPcm);
        }
      } catch (e) {
        _logMsg('ASR: чтение WAV: $e');
      }
      if (recordedPcm != null) {
        _logMsg('запись для ASR: ${(recordedPcm.length / 16000).toStringAsFixed(2)} с после обрезки тишины', level: 2);
      }
      if (mounted) {
        setState(() {
          _recording = false;
          _lastRecordPath = outPath;
          _myAudio16k = recordedPcm;
          _lastMineAsr = null;
          _lastMineAsrAudio = null;
          _recStatus = recordedPcm != null ? '✓ записано · PCM 16 кГц' : '✓ записано';
        });
      }

      final forcePlay = auto || _autoPlayRecorded;
      if (forcePlay && outPath != null && File(outPath).existsSync()) {
        await _playMyRecording(outPath);
      }

      if (!_browserMode && _asrModelReady && _neuralReference16k != null && _myAudio16k != null) {
        await _startAnalysis();
      }

      return true;
    } catch (e) {
      await _ampSub?.cancel();
      _ampSub = null;
      if (mounted) {
        setState(() {
          _recording = false;
          _recStatus = 'Ошибка записи: $e';
        });
      }
      _logMsg('rec: $e');
      return false;
    }
  }

  Future<void> _playMyRecording([String? path]) async {
    final p = path ?? _lastRecordPath;
    if (p == null || !File(p).existsSync()) {
      _logMsg('play mine: файл не найден');
      return;
    }
    setState(() {
      _playingMine = true;
      _recStatus = '▶️ играет…';
    });
    try {
      await _playback.stop();
      await _playback.setFilePath(p);
      // «Я» всегда воспроизводится в исходной скорости записи.
      // Ползунок «Скорость прослушивания» относится только к эталонному
      // аудио: в браузерном режиме — к системному TTS, в нейро-режиме —
      // к сгенерированному нейро-аудио. Запись пользователя не ускоряем.
      await _playback.setSpeed(1.0);
      // Громкость «Я»: нормальная; AGC только слегка выравнивает очень тихие/громкие
      var boost = 1.0;
      if (_micAgc) {
        final peak = _recPeakDb;
        if (peak > -6) {
          boost = 0.7; // чуть тише, если запись очень громкая
        } else if (peak < -32) {
          boost = 1.45; // чуть громче, если запись тихая
        } else if (peak < -22) {
          boost = 1.2;
        }
      }
      await _playback.setVolume(boost);
      _logMsg(
          'Я vol=${boost.toStringAsFixed(2)} peak=${_recPeakDb.toStringAsFixed(1)}dB agc=$_micAgc',
          level: 2);
      await _playback.play();
      await _playback.playerStateStream.firstWhere(
        (s) =>
            s.processingState == ProcessingState.completed ||
            s.processingState == ProcessingState.idle,
      ).timeout(const Duration(seconds: 60), onTimeout: () {
        return _playback.playerState;
      });
    } catch (e) {
      _logMsg('play mine: $e');
      if (mounted) setState(() => _recStatus = 'Ошибка воспроизведения');
    } finally {
      if (mounted) {
        setState(() {
          _playingMine = false;
          if (_recStatus.startsWith('▶️')) _recStatus = '✓';
        });
      }
    }
  }

  Widget _levelBar() {
    // dBFS обычно -60..0; нормируем в 0..1
    final n = ((_liveLevel + 55) / 55).clamp(0.0, 1.0);
    final color = n > 0.7
        ? _ok
        : (n > 0.35 ? const Color(0xFFE6B422) : _muted);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(
            value: _recording ? n : 0,
            minHeight: 8,
            backgroundColor: const Color(0xFF2A2A3A),
            color: color,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          _recording
              ? 'Уровень: ${_liveLevel.isFinite ? _liveLevel.toStringAsFixed(0) : "—"} dB · пик ${_recPeakDb.toStringAsFixed(0)}'
              : (_micTestHint.isEmpty ? ' ' : _micTestHint),
          style: const TextStyle(color: _muted, fontSize: 11),
        ),
      ],
    );
  }

  Future<void> _stopRecording() async {
    if (!_recording) return;
    setState(() => _recording = false);
    await _ampSub?.cancel();
    _ampSub = null;
    try {
      final p = await _recorder.stop();
      if (p != null) {
        _lastRecordPath = p;
        try {
          _myAudio16k = _trimSilenceForAsr(await _readWavPcm16(File(p)));
          _logMsg('запись для ASR: ${(_myAudio16k!.length / 16000).toStringAsFixed(2)} с после обрезки тишины', level: 2);
          _lastMineAsr = null;
          _lastMineAsrAudio = null;
          _recStatus = '✓ записано · PCM 16 кГц';
          if (!_browserMode && _asrModelReady && _neuralReference16k != null) {
            await _startAnalysis();
          }
        } catch (e) {
          _logMsg('ASR: чтение WAV: $e');
        }
      }
    } catch (_) {}
    if (mounted) setState(() {});
  }


  static const _arpabet = {
    'AA': 'ɑ', 'AE': 'æ', 'AH': 'ə', 'AO': 'ɔ', 'AW': 'aʊ', 'AY': 'aɪ',
    'EH': 'ɛ', 'ER': 'ɝ', 'EY': 'eɪ', 'IH': 'ɪ', 'IY': 'i', 'OW': 'oʊ',
    'OY': 'ɔɪ', 'UH': 'ʊ', 'UW': 'u',
    'B': 'b', 'CH': 'tʃ', 'D': 'd', 'DH': 'ð', 'F': 'f', 'G': 'ɡ', 'HH': 'h',
    'JH': 'dʒ', 'K': 'k', 'L': 'l', 'M': 'm', 'N': 'n', 'NG': 'ŋ', 'P': 'p',
    'R': 'ɹ', 'S': 's', 'SH': 'ʃ', 'T': 't', 'TH': 'θ', 'V': 'v', 'W': 'w',
    'Y': 'j', 'Z': 'z', 'ZH': 'ʒ',
  };

  String _arpabetToIpa(String pron) {
    final tokens = pron.trim().split(RegExp(r'\s+')).where((e) => e.isNotEmpty);
    final out = <String>[];
    for (final token in tokens) {
      final m = RegExp(r'^([A-Z]+)([012]?)$').firstMatch(token);
      if (m == null || !_arpabet.containsKey(m.group(1))) return pron;
      final base = m.group(1)!;
      final digit = m.group(2) ?? '';
      var ipa = _arpabet[base]!;
      if (base == 'AH' && digit == '1') ipa = 'ʌ';
      if (base == 'ER' && digit == '0') ipa = 'ɚ';
      if (base == 'ER' && digit == '1') ipa = 'ɝ';
      if (digit == '1') out.add('ˈ');
      if (digit == '2') out.add('ˌ');
      out.add(ipa);
    }
    return out.join();
  }

  Float32List _resample(Float32List input, int from, int to) {
    if (input.isEmpty || from == to) return input;
    final n = math.max(1, (input.length * to / from).round()).toInt();
    final out = Float32List(n);
    final scale = from / to;
    for (var i = 0; i < n; i++) {
      final pos = i * scale;
      final a = pos.floor().clamp(0, input.length - 1).toInt();
      final b = math.min(a + 1, input.length - 1).toInt();
      final f = pos - a;
      out[i] = input[a] * (1 - f) + input[b] * f;
    }
    return out;
  }

  Future<Float32List> _readWavPcm16(File file) async {
    final b = await file.readAsBytes();
    if (b.length < 44 || String.fromCharCodes(b.sublist(0, 4)) != 'RIFF') {
      throw StateError('не WAV PCM');
    }
    final bd = ByteData.sublistView(b);
    var pos = 12;
    var channels = 1;
    var sampleRate = 16000;
    var bits = 16;
    var dataStart = -1, dataLen = 0;
    while (pos + 8 <= b.length) {
      final id = String.fromCharCodes(b.sublist(pos, pos + 4));
      final len = bd.getUint32(pos + 4, Endian.little);
      final start = pos + 8;
      if (id == 'fmt ' && len >= 16 && start + 16 <= b.length) {
        channels = bd.getUint16(start + 2, Endian.little);
        sampleRate = bd.getUint32(start + 4, Endian.little);
        bits = bd.getUint16(start + 14, Endian.little);
      } else if (id == 'data') {
        dataStart = start;
        dataLen = math.min(len, b.length - start).toInt();
        break;
      }
      pos = start + len + (len.isOdd ? 1 : 0);
    }
    if (dataStart < 0 || bits != 16 || channels < 1) {
      throw StateError('неподдерживаемый WAV: channels=$channels bits=$bits');
    }
    final frames = dataLen ~/ (2 * channels);
    final mono = Float32List(frames);
    for (var i = 0; i < frames; i++) {
      var sum = 0.0;
      for (var c = 0; c < channels; c++) {
        final off = dataStart + (i * channels + c) * 2;
        sum += bd.getInt16(off, Endian.little) / 32768.0;
      }
      mono[i] = sum / channels;
    }
    return _resample(mono, sampleRate, 16000);
  }

  AsrResult? _lastRefAsr;
  AsrResult? _lastMineAsr;
  Float32List? _lastRefAsrAudio;
  Float32List? _lastMineAsrAudio;

  DifficultyConfig _difficultyConfig() => DifficultyConfig.of(_difficulty);

  List<Map<String, dynamic>> _wordDetails(List<String> ref, List<String> mine) {
    final refWords = _current.text.trim().split(RegExp(r'\s+'));
    final rows = alignTokenRows(ref, mine);
    final groups = <List<AlignRow>>[];
    var g = <AlignRow>[];
    for (final r in rows) {
      if (r.ref == '|') { groups.add(g); g = <AlignRow>[]; }
      else if (r.mine == '|' && r.ref == null) {
        // inserted delimiter is not a word
      } else { g.add(r); }
    }
    groups.add(g);
    final cfg = _difficultyConfig();
    final out = <Map<String, dynamic>>[];
    for (var i = 0; i < refWords.length; i++) {
      final rs = i < groups.length ? groups[i] : const <AlignRow>[];
      var good = 0, total = 0;
      final phon = <String>[];
      for (final r in rs) {
        if (r.op == 'o') {
          good++; total++; phon.add(r.ref ?? '');
        } else if (r.op == 's') {
          total++; phon.add('${r.ref ?? ''}→${r.mine ?? ''}');
        } else if (r.op == 'd') {
          total++; phon.add('${r.ref ?? ''}→∅');
        } else if (r.op == 'i') {
          total++; phon.add('+${r.mine ?? ''}');
        }
      }
      final score = total == 0 ? 1.0 : good / total;
      out.add({
        'word': refWords[i],
        'score': score,
        'level': score >= cfg.wordGood ? 'good' : score >= cfg.wordMid ? 'mid' : 'bad',
        'phon': phon,
      });
    }
    return out;
  }

  Future<void> _preAnalyzeReference() async {
    if (!_asrModelReady || _neuralReference16k == null) return;
    final ref = _neuralReference16k!;
    if (_lastRefAsr != null && identical(_lastRefAsrAudio, ref)) return;
    _asrActiveJobs++;
    try {
      _logMsg('ASR: заранее анализирую эталон…');
      final result = await _asr.infer(ref);
      if (!mounted || !identical(_neuralReference16k, ref)) return;
      _lastRefAsr = result;
      _lastRefAsrAudio = ref;
      _logMsg('✓ эталонный ASR готов: ${result.tokens.length} токенов', level: 1);
      _logMsg('эталон токены: ${result.tokens.join(' ')}', level: 2);
    } catch (e) {
      _logMsg('preAnalyze: $e', level: 1);
    } finally {
      _asrActiveJobs = math.max(0, _asrActiveJobs - 1);
      if (mounted) setState(() {});
    }
  }

  Future<void> _startAnalysis() async {
    if (_analysisRunning || _neuralReference16k == null || _myAudio16k == null) return;
    if (!_asrModelReady) {
      // ASR поднимается лениво, после записи, а не одновременно с Kokoro.
      await _loadAsrSession();
    }
    if (!_asrModelReady || _analysisRunning || _neuralReference16k == null || _myAudio16k == null) return;
    _analysisRunning = true;
    _asrActiveJobs++;
    _analysisAnimPhase = 0;
    _analysisAnimTimer?.cancel();
    _analysisAnimTimer = Timer.periodic(const Duration(milliseconds: 180), (_) {
      if (!mounted || !_analysisRunning) return;
      setState(() => _analysisAnimPhase++);
    });
    if (mounted) setState(() { _status = 'Анализ произношения…'; _analysisResult = ''; });
    try {
      final ref = _neuralReference16k!;
      final mine = _myAudio16k!;

      AsrResult refResult;
      if (_lastRefAsr != null && identical(_lastRefAsrAudio, ref)) {
        refResult = _lastRefAsr!;
        _logMsg('ASR: эталон взят из кэша');
      } else {
        _logMsg('ASR: анализ эталона…');
        refResult = await _asr.infer(ref);
        if (identical(_neuralReference16k, ref)) {
          _lastRefAsr = refResult;
          _lastRefAsrAudio = ref;
        }
      }

      if (!identical(_myAudio16k, mine)) return;

      AsrResult mineResult;
      if (_lastMineAsr != null && identical(_lastMineAsrAudio, mine)) {
        mineResult = _lastMineAsr!;
        _logMsg('ASR: моя запись взята из кэша');
      } else {
        final mineInput = _asrVolumeMatch ? _prepareMineForAsr(ref, mine) : mine;
        _logMsg('ASR: анализ моей записи…');
        mineResult = await _asr.infer(mineInput);
        if (identical(_myAudio16k, mine)) {
          _lastMineAsr = mineResult;
          _lastMineAsrAudio = mine;
        }
      }

      if (!identical(_neuralReference16k, ref) || !identical(_myAudio16k, mine)) return;

      final ar = alignTokens(refResult.tokens, mineResult.tokens);
      final cfg = _difficultyConfig();
      final words = _wordDetails(refResult.tokens, mineResult.tokens);
      int pct;
      String unitLabel;
      if (_compareUnit == 'word') {
        if (words.isEmpty) {
          pct = 0;
        } else {
          final sum = words.fold<double>(0, (s, w) => s + ((w['score'] as num?)?.toDouble() ?? 0));
          pct = (sum / words.length * 100).round();
        }
        final okWords = words.where((w) => w['level'] == 'good' || w['level'] == 'mid').length;
        unitLabel = 'по словам · $okWords/${words.length}';
      } else {
        pct = phonemePct(ar, refResult.tokens.length, mineResult.tokens.length, cfg.phonemeSoft);
        unitLabel = 'по фонемам';
      }

      final level = cfg.levelFromPct(pct);
      _analysisResult = '$level\n$unitLabel';
      _lastScorePct = pct;
      _lastScoreLevel = level;
      _logMsg('сравнение: $unitLabel · $pct% · $level');
      _logMsg('эталон: ${refResult.text}', level: 2);
      _logMsg('моя запись: ${mineResult.text}', level: 2);
      _logMsg('эталон токены: ${refResult.tokens.join(' ')}', level: 2);
      _logMsg('моя запись токены: ${mineResult.tokens.join(' ')}', level: 2);
    } catch (e) {
      _analysisResult = 'Ошибка анализа: $e';
      _logMsg('analysis: $e');
    } finally {
      _analysisRunning = false;
      _asrActiveJobs = math.max(0, _asrActiveJobs - 1);
      _analysisAnimTimer?.cancel();
      _analysisAnimTimer = null;
      if (mounted) setState(() => _status = _analysisResult.isEmpty ? '' : 'Анализ готов');
    }
  }

  /// Точная обрезка тишины по краям из userscript 1.25.75.
  Float32List _trimSilenceForAsr(Float32List samples) {
    try {
      if (samples.isEmpty) return samples;
      const sr = 16000;
      const frameMs = 15;
      final frame = math.max(32, (sr * frameMs / 1000).floor());
      final hop = math.max(16, (frame / 2).floor());
      var peak = 0.0;
      for (final v in samples) peak = math.max(peak, v.abs()).toDouble();
      if (peak < 0.002) return samples;
      final thresh = math.max(0.01, peak * 0.04).toDouble();
      final nFrames = math.max(1, ((samples.length - frame) / hop).floor() + 1);
      final voiced = List<bool>.filled(nFrames, false);
      for (var f = 0; f < nFrames; f++) {
        final off = f * hop;
        final end = math.min(samples.length, off + frame).toInt();
        var sum = 0.0;
        for (var i = off; i < end; i++) sum += samples[i] * samples[i];
        final rms = math.sqrt(sum / math.max(1, end - off));
        voiced[f] = rms >= thresh;
      }
      var first = -1, last = -1;
      for (var f = 0; f < nFrames - 1; f++) {
        if (voiced[f] && voiced[f + 1]) { first = f; break; }
      }
      for (var f = nFrames - 1; f > 0; f--) {
        if (voiced[f] && voiced[f - 1]) { last = f; break; }
      }
      if (first < 0 || last < 0 || last < first) return samples;
      final pad = (sr * 0.07).floor();
      final start = math.max(0, first * hop - pad).toInt();
      final end = math.min(samples.length, last * hop + frame + pad).toInt();
      if (end - start < (sr * 0.12).floor()) return samples;
      if (end - start > samples.length * 0.95) return samples;
      return samples.sublist(start, end);
    } catch (_) {
      return samples;
    }
  }

  /// Точная логика подготовки копии микрофона для ASR из userscript 1.25.75.
  /// Оригинальная запись НЕ изменяется — усиливается только копия, отправляемая в ASR.
  Float32List _prepareMineForAsr(Float32List ref, Float32List mine) {
    Float32List trimSilence(Float32List samples) => _trimSilenceForAsr(samples);

    double rmsForASRLevel(Float32List samples) {
      if (samples.isEmpty) return 0;
      var sum = 0.0;
      var count = 0;
      var peak = 0.0;
      for (final v in samples) peak = math.max(peak, v.abs()).toDouble();
      final gate = math.max(0.003, peak * 0.06).toDouble();
      for (final v in samples) {
        if (v.abs() < gate) continue;
        sum += v * v;
        count++;
      }
      if (count == 0) return 0;
      return math.sqrt(sum / count);
    }

    if (!_asrVolumeMatch || ref.isEmpty || mine.isEmpty) return mine;
    try {
      final refTrim = trimSilence(ref);
      final mineTrim = trimSilence(mine);
      final refRms = rmsForASRLevel(refTrim);
      final mineRms = rmsForASRLevel(mineTrim);
      if (refRms <= 0.001 || mineRms <= 0.001) {
        _logMsg('ASR level: нормализация пропущена — слишком тихий сигнал', level: 2);
        return mine;
      }
      final gain = refRms / mineRms;
      final out = Float32List(mine.length);
      var peak = 0.0;
      for (var i = 0; i < mine.length; i++) {
        out[i] = mine[i] * gain;
        peak = math.max(peak, out[i].abs()).toDouble();
      }
      if (peak > 0.98) {
        final k = 0.98 / peak;
        for (var i = 0; i < out.length; i++) out[i] *= k;
      }
      final db = 20 * math.log(mineRms) / math.ln10;
      final refDb = 20 * math.log(refRms) / math.ln10;
      final gainDb = 20 * math.log(gain) / math.ln10;
      _logMsg(
        'ASR level: ref=${refDb.toStringAsFixed(1)} dB, mic=${db.toStringAsFixed(1)} dB, gain=${gainDb >= 0 ? '+' : ''}${gainDb.toStringAsFixed(1)} dB',
        level: 2,
      );
      return out;
    } catch (e) {
      _logMsg('ASR level: ошибка нормализации — $e', level: 2);
      return mine;
    }
  }

  double _maxAmp(Float32List a) { var m=0.0; for(final v in a) m=math.max(m,v.abs()).toDouble(); return m; }

  Future<String> _requestTranslation(String text) async {
    if (text.trim().isEmpty) return '';
    // Тот же серверный порядок, что и в обычном переводчике тренажёра:
    // сначала Google Translate, затем MyMemory как резерв.
    try {
      final googleUrl = Uri.parse(
          'https://translate.googleapis.com/translate_a/single?client=gtx&sl=en&tl=ru&dt=t&q=${Uri.encodeComponent(text)}');
      final r = await http.get(googleUrl).timeout(const Duration(seconds: 8));
      if (r.statusCode == 200) {
        final data = jsonDecode(r.body);
        if (data is List && data.isNotEmpty && data[0] is List) {
          final translated = (data[0] as List)
              .map((x) => x is List && x.isNotEmpty ? '${x[0]}' : '')
              .where((s) => s.isNotEmpty)
              .join()
              .trim();
          if (translated.isNotEmpty) return translated;
        }
      }
    } catch (_) {}
    try {
      final mem = Uri.parse(
          'https://api.mymemory.translated.net/get?q=${Uri.encodeComponent(text)}&langpair=en|ru');
      final r = await http.get(mem).timeout(const Duration(seconds: 8));
      if (r.statusCode == 200) {
        final data = jsonDecode(r.body);
        final translated = '${data['responseData']?['translatedText'] ?? ''}'.trim();
        if (translated.isNotEmpty) return translated;
      }
    } catch (_) {}
    return '';
  }

  Future<void> _loadTranslation(String text, {bool reveal = true}) async {
    final req = ++_transReq;
    try {
      final translated = await _requestTranslation(text);
      if (req != _transReq) return;
      if (mounted) {
        setState(() {
          _translation = translated.isEmpty
              ? (reveal ? 'перевод недоступен' : '')
              : translated;
        });
      }
    } catch (e) {
      if (req != _transReq) return;
      if (mounted) setState(() => _translation = reveal ? 'перевод недоступен' : '');
      _logMsg('перевод: $e', level: 2);
    }
  }

  Future<void> _loadIpa(String text) async {
    final words = text
        .toLowerCase()
        .replaceAll(RegExp(r"[^a-z'\\s-]"), ' ')
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .toList();
    if (words.isEmpty) {
      if (mounted) setState(() => _ipa = '');
      return;
    }
    final parts = <String>[];
    for (final w in words.take(24)) {
      try {
        final url = Uri.parse(
            'https://api.datamuse.com/words?sp=${Uri.encodeComponent(w)}&md=r&ipa=1&max=3');
        final r = await http.get(url).timeout(const Duration(seconds: 5));
        if (r.statusCode != 200) {
          parts.add(w);
          continue;
        }
        final data = jsonDecode(r.body);
        String ipa = '';
        if (data is List && data.isNotEmpty) {
          final tags = data[0]['tags'];
          if (tags is List) {
            for (final tag in tags) {
              final s = '$tag';
              if (s.startsWith('ipa:')) {
                ipa = s.substring(4);
                break;
              }
              if (s.startsWith('pron:')) {
                ipa = _arpabetToIpa(s.substring(5));
                break;
              }
            }
          }
        }
        parts.add(ipa.isNotEmpty ? ipa : w);
      } catch (_) {
        parts.add(w);
      }
    }
    if (mounted) setState(() => _ipa = parts.join(' '));
  }

  Future<void> _safeStopPlaybackAndSpeech() async {
    try { await _playback.stop(); } catch (_) {}
    try { await _tts.stop(); } catch (_) {}
    if (mounted) {
      setState(() {
        _ttsActive = false;
        _ttsPaused = false;
      });
    }
  }

  Future<void> _onPhraseChanged({bool prepareNeural = true}) async {
    final token = ++_phraseGenerationToken;
    // RAM-кэш ограничен текущей и следующей фразами в обоих режимах.
    _pruneRamCache();
    _neuralPrepareTimer?.cancel();
    _neuralPrepareTimer = null;
    _idlePrefetchTimer?.cancel();
    _idlePrefetchTimer = null;
    _prefetchRunning = false;

    // Навигация не ждёт native audio. Остановка запускается отдельно, а уже
    // начавшийся Kokoro-инференс не прерываем и не освобождаем его engine.
    _stopFuture = _safeStopPlaybackAndSpeech();
    unawaited(_stopFuture!);

    final text = _current.text;
    if (mounted) {
      setState(() {
        // Vocabulary translation visibility is controlled by the active cycle:
        // cycle 1 reveals it automatically, cycle 2 only during Russian playback,
        // and cycle 3 keeps it hidden unless the user taps the English phrase.
        _translation = '';
        _ipa = '';
        _translationVisible = false;
        _lastScorePct = null; _lastScoreLevel = '';
        _neuralReference16k = null; _myAudio16k = null;
        _lastRefAsr = null; _lastRefAsrAudio = null;
        _lastMineAsr = null; _lastMineAsrAudio = null;
        _analysisResult = '';
        _status = '';
        _curInd = '—'; _nextInd = '—';
        _curIndColor = _muted; _nextIndColor = _muted;
      });
    }

    // Vocabulary Practice loads translations through its own lazy queue;
    // do not launch a duplicate request from the regular phrase-change path.
    if (!_vocabularyRunning) {
      unawaited(_loadTranslation(text, reveal: false));
    }
    unawaited(_loadIpa(text));

    if (prepareNeural && !_browserMode && _ttsModelReady) {
      _scheduleNeuralIdleWork();
    } else {
      unawaited(_refreshNeuralIndicators());
    }
  }

  Future<void> _autoRunBrowserCycle(int token) async {
    while (_autoRunning &&
        token == _autoToken &&
        !_autoStopRequested &&
        mounted) {
      final phrase = _current.text;
      if (phrase.isEmpty) break;

      setState(() => _status = 'Auto: браузерный TTS…');
      await _speakBrowser(phrase);
      if (_autoStopRequested || token != _autoToken) break;

      final pause = _autoPauseMs(phrase);
      setState(
          () => _status = 'Auto: пауза ${(pause / 1000).toStringAsFixed(1)} с');
      if (!await _sleepMs(pause)) break;

      setState(() => _status = 'Auto: запись…');
      final okRec = await _runRecordingSession(auto: true);
      if (!okRec || _autoStopRequested || token != _autoToken) {
        if (!okRec) setState(() => _status = 'Auto: запись не удалась — стоп');
        break;
      }

      setState(() => _status = 'Auto: повтор фразы…');
      await _speakBrowser(phrase);
      if (_autoStopRequested || token != _autoToken) break;

      if (_index >= _phrases.length - 1) {
        setState(() => _status = 'Auto: список завершён');
        break;
      }
      setState(() => _index++);
      await _persist();
      await _onPhraseChanged();
      await _sleepMs(300);
    }
  }

  Future<void> _autoRunNeuralCycle(int token) async {
    // Auto retries depend on a fresh ASR score, so make sure the session is
    // ready before starting. Never treat a missing score as a successful pass.
    if (!_asrModelReady) {
      if (mounted) setState(() => _status = 'Auto: загружаю ASR…');
      await _loadAsrSession();
    }
    if (!_asrModelReady) {
      if (mounted) {
        setState(() => _status = 'Auto: ASR не готов — оценка произношения недоступна');
      }
      return;
    }

    while (_autoRunning &&
        token == _autoToken &&
        !_autoStopRequested &&
        mounted) {
      final phrase = _current.text;
      if (phrase.isEmpty) break;

      if (!_ttsModelReady) {
        setState(() => _status =
            'Auto: нейро-модель не загружена — переключитесь на «Браузерный»');
        break;
      }

      var attempt = 0;
      var passed = false;
      final cfg = _difficultyConfig();
      while (attempt < 3 &&
          !passed &&
          !_autoStopRequested &&
          token == _autoToken) {
        attempt++;
        // Clear the previous attempt score to avoid reusing a stale high score.
        _lastScorePct = null;
        _lastScoreLevel = '';
        _analysisResult = '';

        setState(() => _status = 'Auto: нейро TTS… (попытка $attempt/3)');
        final played = await _playNeural();
        if (!played || _autoStopRequested || token != _autoToken) break;

        final pause = _autoPauseMs(phrase);
        setState(
            () => _status = 'Auto: пауза ${(pause / 1000).toStringAsFixed(1)} с');
        if (!await _sleepMs(pause)) break;

        setState(() => _status = 'Auto: запись…');
        final okRec = await _runRecordingSession(auto: true);
        if (!okRec || _autoStopRequested || token != _autoToken) {
          if (!okRec) setState(() => _status = 'Auto: запись не удалась — стоп');
          _autoStopRequested = true;
          break;
        }

        final score = _lastScorePct;
        if (score == null) {
          _logMsg('Auto: ASR не вернул оценку — автоматический переход отменён');
          if (mounted) {
            setState(() => _status = 'Auto: оценка ASR не получена — стоп');
          }
          _autoStopRequested = true;
          break;
        }

        passed = cfg.analysisPassed(score);
        _logMsg(
          'Auto: попытка $attempt/3 · оценка $score% · порог ${cfg.passPct}% · '
          '${passed ? 'принято' : 'нужен повтор'}',
        );
        if (passed) {
          setState(() => _status = 'Auto: принято $score% · результат — 3 с');
          await _sleepMs(3000);
        } else if (attempt < 3) {
          setState(() => _status = 'Auto: низкая оценка $score% — повтор ($attempt/3)');
          await _sleepMs(700);
        } else {
          setState(() => _status = 'Auto: после 3 попыток оценка $score% — остановка');
        }
      }

      if (_autoStopRequested || token != _autoToken) break;
      // After three unsuccessful tries, stop rather than silently skipping a phrase.
      if (!passed) break;

      if (_index >= _phrases.length - 1) {
        setState(() => _status = 'Auto: список завершён');
        break;
      }
      setState(() => _index++);
      await _persist();
      await _onPhraseChanged();
      await _sleepMs(350);
    }
  }

  String _fingerprint(List<_Phrase> phrases) => phrases.map((e) => e.text.trim()).join('\u241e');

  Future<void> _saveVocabProgress() async {
    final p = await SharedPreferences.getInstance();
    await p.setString(_vocabProgressKey, jsonEncode({
      'fingerprint': _vocabFingerprint, 'cycle': _vocabCycle,
      'position': _vocabPosition, 'shuffle': _vocabShuffle,
      'order': _vocabOrder,
      'updatedAt': DateTime.now().toUtc().toIso8601String(),
    }));
    await p.setString('abaTrainerSyncUpdatedAtV1', DateTime.now().toUtc().toIso8601String());
    DictionarySyncService.instance.scheduleSync();
  }

  Widget _modeChoiceTile({
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    return Material(
      color: const Color(0xFF222222),
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: _border),
          ),
          child: Row(children: [
            Icon(icon, color: _accent, size: 28),
            const SizedBox(width: 14),
            Expanded(child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: const TextStyle(color: _text, fontSize: 16, fontWeight: FontWeight.w600)),
                const SizedBox(height: 4),
                Text(subtitle, style: const TextStyle(color: _muted, fontSize: 13)),
              ],
            )),
            const Icon(Icons.chevron_right, color: _muted),
          ]),
        ),
      ),
    );
  }

  Future<void> _chooseStartMode() async {
    if (_autoRunning) { _stopAuto(); return; }
    var shuffle = _vocabShuffle;
    final choice = await showDialog<String>(context: context, builder: (ctx) => StatefulBuilder(
      builder: (ctx, setLocal) => AlertDialog(
        backgroundColor: _card,
        surfaceTintColor: Colors.transparent,
        elevation: 18,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: const BorderSide(color: _border, width: 1),
        ),
        title: const Text(
          'Что будем тренировать?',
          style: TextStyle(color: _text, fontWeight: FontWeight.w600),
        ),
        contentPadding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          _modeChoiceTile(
            icon: Icons.record_voice_over,
            title: 'Speaking Practice',
            subtitle: 'Обычный тренажёр говорения',
            onTap: () => Navigator.pop(ctx, 'speaking'),
          ),
          const SizedBox(height: 10),
          _modeChoiceTile(
            icon: Icons.translate,
            title: 'Vocabulary Practice',
            subtitle: 'Запоминание слов и фраз',
            onTap: () => Navigator.pop(ctx, 'vocabulary'),
          ),
          const SizedBox(height: 12),
          Theme(
            data: Theme.of(ctx).copyWith(
              unselectedWidgetColor: _muted,
              checkboxTheme: CheckboxThemeData(
                fillColor: MaterialStateProperty.resolveWith((states) =>
                    states.contains(MaterialState.selected) ? _accent : Colors.transparent),
                checkColor: MaterialStateProperty.all(_bg),
                side: const BorderSide(color: _muted, width: 1.5),
              ),
            ),
            child: CheckboxListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 4),
              value: shuffle,
              activeColor: _accent,
              title: const Text('Перемешать фразы', style: TextStyle(color: _text)),
              onChanged: (v) => setLocal(() => shuffle = v ?? false),
            ),
          ),
        ]),
        actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        actions: [
          TextButton(
            style: TextButton.styleFrom(foregroundColor: _accent),
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Отмена'),
          ),
        ],
      ),
    ));
    if (!mounted || choice == null) return;
    if (choice == 'speaking') { await _startAuto(); return; }
    _vocabShuffle = shuffle;
    await _startVocabulary();
  }

  Future<void> _startVocabulary() async {
    if (_phrases.isEmpty) return;
    if (!_ttsModelReady) {
      if (mounted) setState(() => _status = 'Vocabulary: нейро-модель ещё не готова');
      return;
    }

    final fp = _fingerprint(_phrases);
    if (_vocabFingerprint != fp ||
        _vocabOrder.length != _phrases.length ||
        _vocabSavedShuffle != _vocabShuffle) {
      _vocabFingerprint = fp;
      _vocabCycle = 1;
      _vocabPosition = 0;
      _vocabOrder = List<int>.generate(_phrases.length, (i) => i);
      if (_vocabShuffle) _vocabOrder.shuffle();
      _vocabSavedShuffle = _vocabShuffle;
    }

    // Load only translations already obtained from the translation service.
    // Missing translations are fetched just-in-time, in parallel with English
    // audio generation/playback, and persisted immediately for later cycles
    // and future sessions. Dictionary translations are deliberately ignored.
    final prefs = await SharedPreferences.getInstance();
    final translationCache = <String, String>{};
    try {
      final raw = prefs.getString(_translationsKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          for (final entry in decoded.entries) {
            final value = '${entry.value}'.trim();
            if (value.isNotEmpty) {
              final key = '${entry.key}'.trim();
              translationCache[key] = value;
              for (final phrase in _phrases) {
                if (phrase.text.trim() == key) phrase.translation = value;
              }
            }
          }
        }
      }
    } catch (_) {}

    Future<String> translationFor(String english) async {
      final key = english.trim();
      final cached = translationCache[key];
      if (cached != null && cached.isNotEmpty) return cached;
      final translated = await _requestTranslation(key);
      if (translated.isNotEmpty) {
        translationCache[key] = translated;
        try {
          await prefs.setString(_translationsKey, jsonEncode(translationCache));
          await DictionarySyncService.instance.noteTranslationChanged(key, translated);
        } catch (_) {}
      }
      return translated;
    }

    _autoStopRequested = false;
    _autoRunning = true;
    _vocabularyRunning = true;
    _autoToken++;
    final previousBrowserMode = _browserMode;
    _browserMode = false;
    final token = _autoToken;
    await WakelockPlus.enable();
    try {
      for (var cycle = _vocabCycle; cycle <= 3; cycle++) {
        _vocabCycle = cycle;
        for (var pos = _vocabPosition; pos < _vocabOrder.length; pos++) {
          if (_autoStopRequested || token != _autoToken || !mounted) return;
          _vocabPosition = pos;
          _index = _vocabOrder[pos];
          await _persist();
          await _saveVocabProgress();
          await _onPhraseChanged();
          final phrase = _phrases[_index].text.trim();
          if (mounted) {
            setState(() => _status = 'Vocabulary: цикл $cycle/3 · фраза ${pos + 1}/${_vocabOrder.length}');
          }

          // Start the translation request before English playback. It runs
          // concurrently with neural audio generation/playback, so the first
          // phrase starts immediately instead of waiting for the whole list.
          final translationFuture = cycle <= 2
              ? translationFor(phrase)
              : Future<String>.value('');
          // Cycle 1: reveal the translation as soon as its request completes,
          // then keep it visible for the entire key phrase (English, Russian,
          // English replay and the boundary pause). Do not wait until Russian
          // playback begins to put the text on screen.
          if (cycle == 1) {
            unawaited(translationFuture.then((tr) {
              if (tr.isNotEmpty && mounted && !_autoStopRequested &&
                  token == _autoToken) {
                _phrases[_index].translation = tr;
                setState(() {
                  _translation = tr;
                  _translationVisible = true;
                });
              }
            }));
          }
          final played = await _playNeural();
          if (!played || _autoStopRequested || token != _autoToken) return;

          final audioKey = _audioCache.key(
            text: phrase, voiceId: _voiceId, speed: _neuralRate,
          );
          final cachedAudio = _ramAudioCache[audioKey];
          final spokenMs = cachedAudio != null && cachedAudio.sampleRate > 0
              ? (cachedAudio.samples.length * 1000 /
                      cachedAudio.sampleRate / _listenRate)
                  .round()
              : (_playback.duration?.inMilliseconds ?? 0);
          final recallPauseMs = (spokenMs * _pauseScale).round() +
              _autoPauseMs(phrase);
          // Phrase boundaries need real thinking time. The slider scales the
          // dynamic pause, but the transition between meaningful phrases is
          // never allowed to fall below two seconds.
          final dynamicPhrasePauseMs = _autoPauseMs(phrase);
          final phraseTransitionMs = dynamicPhrasePauseMs < 2000
              ? 2000
              : dynamicPhrasePauseMs;
          final effectiveRecallPauseMs = recallPauseMs < 2000
              ? 2000
              : recallPauseMs;

          if (cycle == 1) {
            // First cycle: English -> Russian. The pause before the translation
            // has a 1.5 s minimum and grows with the pause slider.
            final englishToRussianMs = (1500 * _pauseScale).round();
            final effectiveEnglishToRussianMs = englishToRussianMs < 1500
                ? 1500
                : englishToRussianMs;
            if (!await _sleepMs(effectiveEnglishToRussianMs)) return;
            final tr = await translationFuture;
            if (_autoStopRequested || token != _autoToken) return;
            if (tr.isNotEmpty) {
              _phrases[_index].translation = tr;
              if (mounted) setState(() {
                _translation = tr;
                _translationVisible = true;
              });
              await _speakRussian(tr);
            } else if (mounted) {
              setState(() => _status = 'Vocabulary: перевод недоступен · фраза ${pos + 1}/${_vocabOrder.length}');
            }
            // After Russian, wait 0.35 s (scaled), replay the same English
            // phrase, then use the regular >=2 s dynamic boundary pause.
            final russianToReplayMs = (350 * _pauseScale).round();
            if (!await _sleepMs(russianToReplayMs)) return;
            final replayed = await _playNeural();
            if (!replayed || _autoStopRequested || token != _autoToken) return;
            if (!await _sleepMs(phraseTransitionMs)) return;
          } else if (cycle == 2) {
            if (!await _sleepMs(effectiveRecallPauseMs)) return;
            final tr = await translationFuture;
            if (_autoStopRequested || token != _autoToken) return;
            if (tr.isNotEmpty) {
              _phrases[_index].translation = tr;
              if (mounted) setState(() {
                _translation = tr;
                _translationVisible = true;
              });
              await _speakRussian(tr);
              // In cycle 2 the translation is visible only while it is spoken.
              if (mounted) setState(() => _translationVisible = false);
            } else if (mounted) {
              setState(() => _status = 'Vocabulary: перевод недоступен · фраза ${pos + 1}/${_vocabOrder.length}');
            }
            if (!await _sleepMs(phraseTransitionMs)) return;
          } else {
            // Cycle 3 deliberately does not reveal translations automatically.
            // The normal tap-on-English interaction remains available.
            if (mounted) setState(() => _translationVisible = false);
            if (!await _sleepMs(effectiveRecallPauseMs)) return;
          }

          _vocabPosition = pos + 1;
          await _saveVocabProgress();
        }
        _vocabPosition = 0;
        if (cycle < 3) {
          _vocabCycle = cycle + 1;
          await _saveVocabProgress();
        }
      }
      await prefs.remove(_vocabProgressKey);
      _vocabFingerprint = '';
      _vocabOrder = [];
      _vocabCycle = 1;
      _vocabPosition = 0;
      if (mounted) setState(() => _status = 'Vocabulary: тренировка завершена');
    } catch (e) {
      if (mounted) setState(() => _status = 'Vocabulary: ошибка $e');
    } finally {
      try { await WakelockPlus.disable(); } catch (_) {}
      _browserMode = previousBrowserMode;
      if (mounted) {
        setState(() {
          _autoRunning = false;
          _vocabularyRunning = false;
          _autoStopRequested = false;
        });
      }
    }
  }

  Future<void> _startAuto() async {
    if (_autoRunning) return;
    try {
      final perm = await _recorder.hasPermission();
      if (!perm) {
        if (mounted) {
          setState(() => _status = 'Auto: нет доступа к микрофону');
        }
        return;
      }
    } catch (e) {
      if (mounted) setState(() => _status = 'Auto: микрофон $e');
      return;
    }
    setState(() {
      _autoRunning = true;
      _autoStopRequested = false;
      _autoToken++;
      _status = 'Auto: старт';
    });
    try {
      await WakelockPlus.enable();
    } catch (e) {
      _logMsg('wakelock: $e', level: 2);
    }
    final token = _autoToken;
    if (!_browserMode && _ttsModelReady) {
      unawaited(_runIdlePrefetch(_phraseGenerationToken));
    }
    try {
      if (_browserMode) {
        await _autoRunBrowserCycle(token);
      } else {
        await _autoRunNeuralCycle(token);
      }
    } catch (e) {
      _logMsg('auto: $e');
      if (mounted) setState(() => _status = 'Auto: ошибка $e');
    } finally {
      try {
        await WakelockPlus.disable();
      } catch (_) {}
      if (token == _autoToken && mounted) {
        setState(() {
          _autoRunning = false;
          _autoStopRequested = false;
        });
      }
    }
  }

  void _stopAuto() {
    _autoStopRequested = true;
    _autoRunning = false;
    _stopSpeak();
    _stopRecording();
    _playback.stop();
    try {
      WakelockPlus.disable();
    } catch (_) {}
    if (mounted) setState(() => _status = 'Auto: остановлен');
  }

  void _toggleAuto() {
    if (_autoRunning) { _stopAuto(); } else { _chooseStartMode(); }
  }

  Future<void> _prev() async {
    if (_autoRunning || _phrases.isEmpty) return;
    _showNavFlash(-1);
    setState(() {
      _index = (_index - 1 + _phrases.length) % _phrases.length;
    });
    unawaited(_persist());
    unawaited(_onPhraseChanged());
  }

  Future<void> _next() async {
    if (_autoRunning || _phrases.isEmpty) return;
    _showNavFlash(1);
    setState(() {
      _index = (_index + 1) % _phrases.length;
    });
    unawaited(_persist());
    unawaited(_onPhraseChanged());
  }

  void _showNavFlash(int direction) {
    _navFlashTimer?.cancel();
    if (mounted) setState(() => _navFlash = direction);
    _navFlashTimer = Timer(const Duration(milliseconds: 220), () {
      if (mounted) setState(() => _navFlash = 0);
    });
  }

  /// Собирает строки субтитров в предложения так же, как userscript 1.25.75.
  /// Перенос строки сам по себе не заканчивает предложение.
  /// Конец предложения определяется по . ! ?; закрывающая кавычка/скобка
  /// остаётся частью предыдущего предложения.
  List<String> _splitSentenceText(String text) {
    final src = text
        .replaceFirst(RegExp(r'^\uFEFF'), '')
        .replaceAll('\r', '\n')
        .trim();

    if (src.isEmpty) return <String>[];

    final out = <String>[];
    var buf = '';

    void flush() {
      final value = buf.replaceAll(RegExp(r'\s+'), ' ').trim();
      if (value.isNotEmpty) out.add(value);
      buf = '';
    }

    final lines = src
        .split(RegExp(r'\n+'))
        .map((x) => x.trim())
        .where((x) => x.isNotEmpty);

    // Аналог JS: /[.!?]+(?:["'”’»)]*)(?=\s|$)/g
    final sentenceEnd = RegExp(r'''[.!?]+(?:["'”’»)]*)(?=\s|$)''');

    for (final line in lines) {
      var start = 0;
      for (final match in sentenceEnd.allMatches(line)) {
        final end = match.end;
        final part = line.substring(start, end).trim();
        if (part.isNotEmpty) {
          buf = buf.isEmpty ? part : '$buf $part';
          flush();
        }
        start = end;
        while (start < line.length && RegExp(r'\s').hasMatch(line[start])) {
          start++;
        }
      }

      final rest = line.substring(start).trim();
      if (rest.isNotEmpty) {
        buf = buf.isEmpty ? rest : '$buf $rest';
      }
    }

    flush();
    return out;
  }

  /// Точно как normalizePhraseList() в userscript: удаляет пустые строки
  /// и точные дубликаты, сохраняя первое вхождение.
  List<String> _normalizeImportedPhrases(Iterable<String> items) {
    final seen = <String>{};
    final out = <String>[];
    for (final raw in items) {
      final value = raw.replaceFirst(RegExp(r'^\uFEFF'), '').trim();
      if (value.isEmpty || seen.contains(value)) continue;
      seen.add(value);
      out.add(value);
    }
    return out;
  }

  Future<void> _addClipboardToDictionary() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim() ?? '';
    if (text.isEmpty) {
      if (mounted) setState(() => _status = 'Буфер обмена пуст');
      return;
    }
    final store = DictionaryStore.instance;
    await store.load();
    final added = await store.add(text);
    if (!mounted) return;
    setState(() => _status = added
        ? 'Добавлено в словарь'
        : 'Такая запись уже есть в словаре');
  }

  Future<void> _copyDictionaryToClipboard() async {
    final store = DictionaryStore.instance;
    await store.copyActiveToClipboard();
    if (!mounted) return;
    setState(() => _status = store.entries.any((e) => !e.archived)
        ? 'Активные записи словаря скопированы'
        : 'Активный словарь пуст');
  }

  Future<void> _pastePhrases() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim() ?? '';
    if (text.isEmpty) {
      setState(() => _status = 'Буфер обмена пуст');
      return;
    }

    // Служебный формат из словаря: каждая запись уже самостоятельна.
    // Не пропускаем его через обычный sentence splitter.
    final dictionaryPayload = DictionaryStore.decodeClipboardPayload(text);
    final sentences = dictionaryPayload ?? _splitSentenceText(text);
    final incoming = _pasteSkipDuplicates
        ? _normalizeImportedPhrases(sentences)
        : sentences
            .map((e) => e.replaceFirst(RegExp(r'^\uFEFF'), '').trim())
            .where((e) => e.isNotEmpty)
            .toList();
    if (incoming.isEmpty) {
      setState(() => _status = 'В буфере нет фраз');
      return;
    }

    if (!mounted) return;
    final action = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Вставка из буфера'),
        content: Text(
          'Найдено фраз: ${incoming.length}.\n'
          'Добавить к текущему списку или заменить его?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Отмена'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'add'),
            child: const Text('Добавить'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, 'replace'),
            child: const Text('Заменить'),
          ),
        ],
      ),
    );
    if (action == null || !mounted) return;

    late final List<String> phrases;
    if (action == 'add') {
      if (_pasteSkipDuplicates) {
        phrases = _normalizeImportedPhrases([
          ..._phrases.map((e) => e.text),
          ...incoming,
        ]);
      } else {
        phrases = [
          ..._phrases.map((e) => e.text),
          ...incoming,
        ];
      }
    } else {
      phrases = incoming;
    }
    if (phrases.isEmpty) return;

    _cacheEpoch++;
    _phraseGenerationToken++;
    await _stopTtsWorkerAfterPendingGeneration();
    if (action == 'replace') {
      // Замена списка — новый набор: старые WAV удаляются целиком.
      await _audioCache.clear();
      _ramAudioCache.clear();
    } else {
      // Добавление сохраняет все прежние WAV; генерироваться будут только
      // отсутствующие записи (обычно только новые добавленные фразы).
      _pruneRamCache();
    }
    // Переводы привязаны к текущему списку фраз:
    // при добавлении переносим переводы существующих фраз,
    // при полной замене начинаем с пустого кэша переводов.
    final oldTranslations = <String, String>{
      for (final e in _phrases)
        if (e.translation.trim().isNotEmpty)
          e.text.trim().toLowerCase(): e.translation.trim(),
    };
    setState(() {
      _phrases = phrases.map((t) => _Phrase(
        t,
        translation: action == 'add'
            ? (oldTranslations[t.trim().toLowerCase()] ?? '')
            : '',
      )).toList();
      _vocabFingerprint = ''; _vocabOrder = []; _vocabCycle = 1; _vocabPosition = 0;
      if (action == 'replace') {
        _index = 0;
      } else {
        _index = _index.clamp(0, _phrases.length - 1);
      }
      _status = action == 'add'
          ? 'Добавлено. Всего фраз: ${phrases.length}'
          : 'Заменено. Фраз: ${phrases.length}';
    });
    if (action == 'add') {
      await _audioCache.pruneToKeys(_allowedCacheKeys());
    }
    await _refreshAudioCacheStats();
    await _persist();
    await _onPhraseChanged();
  }

  Future<void> _clearNeuralAudioCache() async {
    _cacheEpoch++;
    _phraseGenerationToken++;
    _neuralPrepareTimer?.cancel();
    try { await _playback.stop(); } catch (_) {}
    try {
      final n = await _audioCache.clear();
      _ramAudioCache.clear();
      _neuralReference16k = null;
      _lastRefAsr = null;
      _lastRefAsrAudio = null;
      await _refreshAudioCacheStats();
      await _refreshNeuralIndicators();
      if (mounted) setState(() => _status = 'Очищен кэш нейро-аудио: $n фраз');
      _logMsg('Кэш нейро-аудио очищен: $n файлов');
    } catch (e) {
      if (mounted) setState(() => _status = 'Ошибка очистки кэша: $e');
    }
  }

  Future<void> _clearTempFiles() async {
    _cacheEpoch++;
    _phraseGenerationToken++;
    _neuralPrepareTimer?.cancel();
    try { await _playback.stop(); } catch (_) {}
    try {
      final dir = await getTemporaryDirectory();
      var n = 0;
      await for (final e in dir.list()) {
        final name = e.path.split(Platform.pathSeparator).last;
        if (name.startsWith('pron_rec_') || name.startsWith('pron_beep') || name.startsWith('kokoro_play_') || name.startsWith('blim_beep_')) {
          try { await e.delete(); n++; } catch (_) {}
        }
      }
      final cacheN = await _audioCache.clear();
      _ramAudioCache.clear();
      await _refreshAudioCacheStats();
      await _refreshNeuralIndicators();
      if (mounted) setState(() => _status = 'Очищено: temp $n + нейро-аудио $cacheN');
    } catch (e) {
      if (mounted) setState(() => _status = 'Ошибка очистки: $e');
    }
  }

  @override
  void dispose() {
    // В режиме «2 файла» стараемся оставить на диске только текущую пару
    // даже при обычном закрытии экрана. При аварийном убийстве процесса
    // следующий запуск повторит ту же очистку перед idle-генерацией.
    if (_neuralKeep == 'pair') {
      unawaited(_audioCache.pruneToKeys(_allowedCacheKeys()));
    }
    if (!_models.status.downloading) {
      unawaited(_stopBackgroundDownloadGuard());
    }
    unawaited(_kokoro.dispose());
    unawaited(_asr.dispose());
    try { WakelockPlus.disable(); } catch (_) {}
    _autoStopRequested = true;
    _ampSub?.cancel();
    _analysisAnimTimer?.cancel();
    _activityBlinkTimer?.cancel();
    _navFlashTimer?.cancel();
    _neuralPrepareTimer?.cancel();
    _idlePrefetchTimer?.cancel();
    _asrPrepareTimer?.cancel();
    _tts.stop();
    _recorder.dispose();
    _playback.dispose();
    _beepPlayer.dispose();
    super.dispose();
  }

  // ---------- UI ----------

  @override
  Widget build(BuildContext context) {
    final locked = _autoRunning;
    return Scaffold(
      backgroundColor: _bg,
      body: SafeArea(
        child: Column(
          children: [
            _buildHeader(),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                children: [
                  _buildModeRow(locked),
                  const SizedBox(height: 8),
                  GestureDetector(
                    onTap: locked ? null : () => setState(() => _speedPanelExpanded = !_speedPanelExpanded),
                    child: Container(
                      height: 22,
                      margin: const EdgeInsets.only(bottom: 4),
                      decoration: BoxDecoration(
                        color: const Color(0xFF181818),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: _border),
                      ),
                      child: Icon(
                        _speedPanelExpanded ? Icons.keyboard_arrow_up : Icons.keyboard_arrow_down,
                        color: _accent,
                        size: 20,
                      ),
                    ),
                  ),
                  if (_speedPanelExpanded) ...[
                    if (!_browserMode) ...[
                      _label('Скорость нейросети ${_neuralRate.toStringAsFixed(2)}'),
                      Row(
                        children: [
                          Expanded(
                            child: SliderTheme(
                              data: _sliderTheme(),
                              child: Slider(
                                value: _neuralRate,
                                min: 0.5,
                                max: 1.2,
                                onChanged: locked || _neuralRateLocked
                                    ? null
                                    : (v) {
                                        _cacheEpoch++;
                                        _phraseGenerationToken++;
                                        setState(() {
                                          _neuralRate = v;
                                          _curInd = '—'; _nextInd = '—';
                                          _curIndColor = _muted; _nextIndColor = _muted;
                                        });
                                        unawaited(_persist());
                                        _scheduleNeuralIdleWork();
                                      },
                              ),
                            ),
                          ),
                          IconButton(
                            icon: Icon(
                              _neuralRateLocked ? Icons.lock : Icons.lock_open,
                              color: _neuralRateLocked ? _accent : _muted,
                              size: 18,
                            ),
                            onPressed: locked
                                ? null
                                : () {
                                    setState(() => _neuralRateLocked = !_neuralRateLocked);
                                    unawaited(_persist());
                                  },
                          ),
                        ],
                      ),
                    ],
                    _label('Длительность пауз ${(_pauseScale * 100).round()}%'),
                    SliderTheme(
                      data: _sliderTheme(active: const Color(0xFF65D69B)),
                      child: Slider(
                        value: _pauseScale,
                        min: 0.5,
                        max: 3.0,
                        divisions: 50,
                        onChanged: locked ? null : (v) {
                          setState(() => _pauseScale = v);
                          unawaited(_persist());
                        },
                      ),
                    ),
                    _label('Скорость прослушивания ${_listenRate.toStringAsFixed(2)} (тембр сохранён)'),
                    SliderTheme(
                      data: _sliderTheme(active: const Color(0xFF2196F3)),
                      child: Slider(
                        value: _listenRate,
                        min: 0.5,
                        max: 1.0,
                        onChanged: locked
                            ? null
                            : (v) {
                                setState(() => _listenRate = v);
                                unawaited(_persist());
                                if (!_browserMode && _playback.playing) {
                                  unawaited(_playback.setSpeed(v));
                                }
                              },
                      ),
                    ),
                  ],
                  _buildReadyIndicators(),
                  const SizedBox(height: 8),
                  _buildPhraseCard(locked),
                  const SizedBox(height: 8),
                  _buildMyRecording(locked),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      _radio(
                        selected: _analysisSimple,
                        label: 'Простой',
                        onTap: () {
                          setState(() => _analysisSimple = true);
                          _persist();
                        },
                      ),
                      const SizedBox(width: 12),
                      _radio(
                        selected: !_analysisSimple,
                        label: 'Подробный',
                        onTap: () {
                          setState(() => _analysisSimple = false);
                          _persist();
                        },
                      ),
                    ],
                  ),
                  _buildAnalysisBusy(),
                  _buildAnalysisResult(),
                  _buildLogPanel(),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: _bigBtn(
                          icon: Icons.bookmark_add_outlined,
                          label: 'Добавить в словарь',
                          onTap: locked ? null : _addClipboardToDictionary,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: _bigBtn(
                          icon: Icons.menu_book_outlined,
                          label: 'Скопировать из словаря',
                          onTap: locked ? null : _copyDictionaryToClipboard,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  _bigBtn(
                    icon: Icons.content_paste,
                    label: 'Вставить из буфера обмена',
                    onTap: locked ? null : _pastePhrases,
                  ),
                  const SizedBox(height: 6),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 4, 4, 4),
      child: Row(
        children: [
          if (widget.onBack != null)
            IconButton(
              tooltip: 'Назад',
              icon: const Icon(Icons.arrow_back, color: _text, size: 22),
              onPressed: widget.onBack,
            )
          else
            const SizedBox(width: 8),
          const Expanded(
            child: Text(
              'Произношение',
              style: TextStyle(
                color: _text,
                fontSize: 20,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          IconButton(
            tooltip: 'Настройки',
            icon: const Icon(Icons.settings, color: _text, size: 22),
            onPressed: _openSettings,
          ),
          IconButton(
            tooltip: 'Справка',
            icon: const Icon(Icons.lightbulb_outline, color: _text, size: 22),
            onPressed: _openHelp,
          ),
        ],
      ),
    );
  }

  Widget _buildLogPanel() {
    // Если лог выключен, не оставляем ни панели, ни ссылки «Показать лог».
    if (_logLevel <= 0) return const SizedBox.shrink();
    final lines = _log.isEmpty ? ['лог пуст — загрузка моделей появится здесь'] : List<String>.from(_log.reversed.take(40));
    return Container(
      width: double.infinity,
      constraints: const BoxConstraints(maxHeight: 140),
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
      decoration: BoxDecoration(
        color: const Color(0xFF14141C),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: _border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text('Лог',
                    style: TextStyle(
                        color: _muted, fontSize: 11, fontWeight: FontWeight.w600)),
              ),
              if (_models.status.downloading)
                Text(_models.status.pctLabel,
                    style: const TextStyle(color: _accent, fontSize: 11)),
              TextButton(
                onPressed: () async {
                  final text = _log.isEmpty
                      ? ''
                      : _log.join('\n');
                  await Clipboard.setData(ClipboardData(text: text));
                  if (mounted) {
                    setState(() => _status = 'Лог скопирован (${_log.length} строк)');
                  }
                },
                style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap),
                child: const Text('Копировать', style: TextStyle(fontSize: 11)),
              ),
              TextButton(
                onPressed: () {
                  setState(() => _log.clear());
                },
                style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap),
                child: const Text('Очистить', style: TextStyle(fontSize: 11)),
              ),
            ],
          ),
          if (_models.status.downloading) ...[
            const SizedBox(height: 4),
            LinearProgressIndicator(
              value: _models.status.bytesTotal > 0
                  ? _models.status.fraction
                  : null,
              minHeight: 4,
              backgroundColor: const Color(0xFF2A2A3A),
              color: _accent,
            ),
          ],
          const SizedBox(height: 4),
          Expanded(
            child: ListView.builder(
              itemCount: lines.length,
              itemBuilder: (_, i) => Text(
                lines[i],
                style: const TextStyle(
                    color: Color(0xFFB0B0B8), fontSize: 11, height: 1.25),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildModeRow(bool locked) {
    return Wrap(
      spacing: 6,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        _radio(
          selected: _browserMode,
          label: 'Браузерный',
          compact: true,
          onTap: locked
              ? null
              : () {
                  setState(() => _browserMode = true);
                  _persist();
                  unawaited(_onPhraseChanged(prepareNeural: false));
                },
        ),
        _radio(
          selected: !_browserMode,
          label: 'Нейро',
          compact: true,
          onTap: locked || _modelsInitializing || _models.status.downloading
              ? null
              : () {
                  setState(() => _browserMode = false);
                  _persist();
                  unawaited(_activateNeuralMode());
                },
        ),
        InkWell(
          onTap: locked ? null : _pickVoice,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: const Color(0xFF2A2A3A),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: _border),
            ),
            child: Text('$_voiceName ▾',
                style: const TextStyle(color: _text, fontSize: 12)),
          ),
        ),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _activityDot(
              ready: _asrModelReady,
              busy: _models.status.downloadStage == 'asr' || _asrLoadFuture != null,
              active: _analysisRunning || _asrActiveJobs > 0,
            ),
            const Text('ASR ', style: TextStyle(color: _muted, fontSize: 11)),
            _activityDot(
              ready: _ttsModelReady,
              busy: _models.status.downloadStage == 'tts',
              active: _ttsActive || _generationFutures.isNotEmpty,
            ),
            const Text('TTS', style: TextStyle(color: _muted, fontSize: 11)),
          ],
        ),
      ],
    );
  }

  Widget _activityDot({
    required bool ready,
    required bool busy,
    required bool active,
  }) {
    final color = busy
        ? (_activityBlinkOn ? _accent : const Color(0xFF6B4520))
        : active
            ? (_activityBlinkOn ? _ok : const Color(0xFF356B50))
            : (ready ? _ok : const Color(0xFF555555));
    return AnimatedContainer(
      duration: const Duration(milliseconds: 60),
      width: 8,
      height: 8,
      margin: const EdgeInsets.only(right: 3),
      decoration: BoxDecoration(shape: BoxShape.circle, color: color),
    );
  }

  Widget _buildReadyIndicators() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: _card,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: _border),
      ),
      child: Column(
        children: [
          Row(
            children: [
              const Expanded(
                  child: Text('Текущая фраза',
                      style: TextStyle(color: _muted, fontSize: 12))),
              Text(_curInd,
                  style: TextStyle(color: _curIndColor, fontSize: 12)),
            ],
          ),
          const SizedBox(height: 2),
          Row(
            children: [
              const Expanded(
                  child: Text('Следующая фраза',
                      style: TextStyle(color: _muted, fontSize: 12))),
              Text(_nextInd,
                  style: TextStyle(color: _nextIndColor, fontSize: 12)),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildPhraseCard(bool locked) {
    final p = _current;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: _card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: _border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                'Фраза ${_phrases.isEmpty ? 0 : _index + 1} / ${_phrases.length}',
                style: const TextStyle(color: _muted, fontSize: 12),
              ),
              const Spacer(),
              _iconBtn(
                Icons.arrow_back,
                locked ? null : () => unawaited(_prev()),
                size: 36,
                highlight: _navFlash == -1,
              ),
              const SizedBox(width: 4),
              _iconBtn(
                Icons.arrow_forward,
                locked ? null : () => unawaited(_next()),
                size: 36,
                highlight: _navFlash == 1,
              ),
            ],
          ),
          const SizedBox(height: 8),
          SelectableText(
            p.text,
            onTap: () async {
              if (_translation.isEmpty) {
                await _loadTranslation(p.text, reveal: true);
              }
              if (mounted) setState(() => _translationVisible = !_translationVisible);
            },
            style: const TextStyle(
              color: _text,
              fontSize: 22,
              fontWeight: FontWeight.w700,
              height: 1.35,
            ),
          ),
          if (_translationVisible && _translation.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              _translation,
              style: const TextStyle(
                color: Color(0xFF65D69B),
                fontSize: 17,
                height: 1.35,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
          if (_ipa.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              _ipa,
              style: const TextStyle(
                color: Color(0xFF6B9BD1),
                fontSize: 16,
                height: 1.35,
              ),
            ),
          ],
          const SizedBox(height: 10),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 142,
                child: _actionBtn(
                  icon: _ttsActive && _browserMode
                      ? (_ttsPaused ? Icons.play_arrow : Icons.stop)
                      : Icons.record_voice_over,
                  label: _ttsActive && _browserMode
                      ? (_ttsPaused ? 'Продолжить' : 'Стоп')
                      : 'Браузер',
                  compact: true,
                  highlight: _ttsActive && _browserMode,
                  onTap: locked
                      ? null
                      : () async {
                          if (_ttsActive && _browserMode) {
                            await _toggleSpeechPlayback();
                            return;
                          }
                          setState(() => _browserMode = true);
                          await _persist();
                          await _refreshNeuralIndicators();
                          await _speakBrowser(p.text);
                        },
                ),
              ),
              const SizedBox(width: 6),
              SizedBox(
                width: 142,
                child: _actionBtn(
                  icon: _ttsActive && !_browserMode
                    ? (_ttsPaused ? Icons.play_arrow : Icons.stop)
                    : Icons.play_arrow,
                label: _ttsActive && !_browserMode
                    ? (_ttsPaused ? 'Продолжить' : 'Стоп')
                    : 'Нейро',
                color: _accent,
                compact: true,
                highlight: _ttsActive && !_browserMode,
                onTap: locked || _modelsInitializing || _models.status.downloading
                    ? null
                    : () async {
                        if (_ttsActive && !_browserMode) {
                          await _toggleSpeechPlayback();
                          return;
                        }
                        setState(() => _browserMode = false);
                        await _persist();
                        await _activateNeuralMode();
                        await _playNeural();
                      },
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Color _wordColor(double score) {
    final x = score.clamp(0.0, 1.0).toDouble();
    final cfg = _difficultyConfig();
    // Пороги берутся из той же difficultyConfig, что и userscript.
    // Внутри диапазонов цвет плавный: красный → оранжевый → жёлтый → зелёный.
    if (x >= cfg.wordGood) {
      return Color.lerp(const Color(0xFFFFCC66), _ok, ((x - cfg.wordGood) / math.max(0.0001, 1 - cfg.wordGood)).clamp(0.0, 1.0).toDouble())!;
    }
    if (x >= cfg.wordMid) {
      return Color.lerp(const Color(0xFFFF9966), const Color(0xFFFFCC66), ((x - cfg.wordMid) / math.max(0.0001, cfg.wordGood - cfg.wordMid)).clamp(0.0, 1.0).toDouble())!;
    }
    return Color.lerp(const Color(0xFFFF5555), const Color(0xFFFF9966), (x / math.max(0.0001, cfg.wordMid)).clamp(0.0, 1.0).toDouble())!;
  }

  Widget _buildAnalysisBusy() {
    if (!_analysisRunning) return const SizedBox.shrink();
    const waves = ['〰〰〰', '〰≋〰', '≋〰≋', '〰≋〰'];
    final n = _analysisAnimPhase % waves.length;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.symmetric(vertical: 12),
      decoration: BoxDecoration(color: const Color(0xFF151515), borderRadius: BorderRadius.circular(10)),
      child: Column(
        children: [
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            Transform.translate(offset: Offset(0, (n == 1 || n == 3) ? -2 : 0), child: const Text('🗣️', style: TextStyle(fontSize: 34))),
            const SizedBox(width: 14),
            Text(waves[n], style: const TextStyle(color: _text, fontSize: 26, letterSpacing: 2)),
            const SizedBox(width: 14),
            Transform.scale(scale: n == 2 ? 1.08 : 1.0, child: const Text('🧠', style: TextStyle(fontSize: 30))),
          ]),
          const SizedBox(height: 6),
          const Text('Нейросеть анализирует произношение…', style: TextStyle(color: _muted, fontSize: 12)),
        ],
      ),
    );
  }

  Widget _buildPhonemeComparison(List<String> ref, List<String> mine) {
    final rows = alignTokenRows(ref, mine);
    final refWidgets = <Widget>[];
    final mineWidgets = <Widget>[];

    Color matchColor(String op) {
      switch (op) {
        case 'o':
          return _ok;
        case 'i':
          return const Color(0xFFFFA726);
        default:
          return const Color(0xFFFF5C5C);
      }
    }

    for (final row in rows) {
      final c = matchColor(row.op);
      if (row.ref != null && row.ref!.isNotEmpty && row.ref != '|') {
        refWidgets.add(Text(
          row.ref!,
          style: TextStyle(color: c, fontSize: 16, fontWeight: FontWeight.w600),
        ));
      }
      if (row.mine != null && row.mine!.isNotEmpty && row.mine != '|') {
        final mineColor = row.op == 'o'
            ? _ok
            : (row.op == 'i' ? const Color(0xFFFFA726) : const Color(0xFFFF5C5C));
        mineWidgets.add(Text(
          row.mine!,
          style: TextStyle(color: mineColor, fontSize: 16, fontWeight: FontWeight.w600),
        ));
      }
    }

    Widget line(String title, List<Widget> items) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 56,
              child: Text(title,
                  style: const TextStyle(color: _muted, fontSize: 11)),
            ),
            Expanded(
              child: Wrap(
                spacing: 6,
                runSpacing: 2,
                children: items,
              ),
            ),
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        line('Эталон', refWidgets),
        line('Моя', mineWidgets),
        const SizedBox(height: 3),
        const Text(
          'зелёный — совпало · красный — ошибка · оранжевый — лишняя фонема',
          style: TextStyle(color: _muted, fontSize: 10),
        ),
      ],
    );
  }

  Widget _buildAnalysisResult() {
    if (_analysisResult.isEmpty || _analysisRunning) return const SizedBox.shrink();
    final words = _lastRefAsr != null && _lastMineAsr != null
        ? _wordDetails(_lastRefAsr!.tokens, _lastMineAsr!.tokens)
        : const <Map<String, dynamic>>[];
    final cfg = _difficultyConfig();
    final level = _lastScoreLevel.isNotEmpty ? _lastScoreLevel : cfg.levelFromPct(_lastScorePct ?? 0);
    final levelColor = switch (level) {
      'Отлично' => _ok,
      'Хорошо' => const Color(0xFF8CFFB8),
      'Приемлемо' => const Color(0xFFFFCC66),
      'Нужно поработать' => const Color(0xFFFF9966),
      _ => const Color(0xFFFF6666),
    };
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: const Color(0xFF151515),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: _border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '$level${_lastScorePct != null ? ' · ${_lastScorePct}%' : ''}',
            style: TextStyle(color: levelColor, fontSize: 20, fontWeight: FontWeight.w700),
          ),
          if (!_analysisSimple) ...[
            const SizedBox(height: 8),
            if (_compareUnit == 'word' && words.isNotEmpty)
              Wrap(
                spacing: 5,
                runSpacing: 5,
                children: words.map((w) {
                  final score = (w['score'] as num?)?.toDouble() ?? 0;
                  final c = _wordColor(score);
                  final word = '${w['word']}';
                  final phon = (w['phon'] as List?)?.map((e) => '$e').join(' ') ?? '';
                  return Tooltip(
                    message: phon.isEmpty ? word : phon,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
                      decoration: BoxDecoration(
                        color: c.withOpacity(.14),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: c.withOpacity(.55)),
                      ),
                      child: Text(word, style: TextStyle(color: c, fontSize: 14, fontWeight: FontWeight.w500)),
                    ),
                  );
                }).toList(),
              )
            else if (_compareUnit == 'phoneme' && _lastRefAsr != null && _lastMineAsr != null)
              _buildPhonemeComparison(_lastRefAsr!.tokens, _lastMineAsr!.tokens)
            else if (_compareUnit == 'phoneme')
              const Text('Фонемный анализ пока не готов', style: TextStyle(color: _muted, fontSize: 12)),
          ],
        ],
      ),
    );
  }

  Widget _buildMyRecording(bool locked) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: _card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: _border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Моя запись',
              style: TextStyle(
                  color: _text, fontWeight: FontWeight.w600, fontSize: 13)),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: _actionBtn(
                icon: Icons.mic,
                label: _recording ? 'Стоп' : 'Запись',
                compact: true,
                highlight: _recording,
                highlightColor: Colors.redAccent,
                onTap: locked
                    ? null
                    : () async {
                        if (_recording) {
                          await _stopRecording();
                        } else {
                          await _runRecordingSession(auto: false);
                        }
                      },
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: _actionBtn(
                  icon: Icons.play_arrow,
                label: 'Я',
                color: _accent,
                compact: true,
                highlight: _playingMine,
                onTap: locked || _lastRecordPath == null
                    ? null
                    : () => _playMyRecording(),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: _actionBtn(
                  icon: _autoRunning ? Icons.stop : Icons.play_arrow,
                label: _autoRunning ? 'Стоп' : 'Старт',
                color: _accent,
                compact: true,
                highlight: _autoRunning,
                onTap: _toggleAuto,
                ),
              ),
            ],
          ),
          if (_recStatus.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(_recStatus,
                style: const TextStyle(color: _muted, fontSize: 11)),
          ],
          if (_recording) ...[
            const SizedBox(height: 8),
            _levelBar(),
          ],
        ],
      ),
    );
  }

  String _voicePreviewText(KokoroVoice v) =>
      "Hi, I'm ${v.name}, how are you?";

  Future<void> _previewVoice(
    KokoroVoice v,
    void Function(bool busy) setBusy,
  ) async {
    final text = _voicePreviewText(v);
    final requestToken = ++_voicePreviewToken;
    setBusy(true);
    try {
      await _playback.stop();
      // Пробник всегда звучит на 1.0x. Он не зависит от ползунка
      // прослушивания и не меняет сохранённую скорость генерации фраз.
      if (!_ttsModelReady) {
        final init = _modelsInitFuture;
        if (init != null) await init;
      }
      if (!_ttsModelReady) {
        await _downloadModels();
      }
      if (!_ttsModelReady) {
        throw StateError('Kokoro: нейромодель ещё не готова');
      }
      if (!mounted || requestToken != _voicePreviewToken) return;

      CachedWav? cached;
      final file = await _voicePreviewCache.get(voiceId: v.id, text: text);
      if (file != null) {
        cached = await _audioCache.read(file);
        _logMsg('VOICE PREVIEW CACHE HIT: ${v.name}');
      } else {
        final modelDir = await _models.sherpaTtsModelDir();
        _logMsg('VOICE PREVIEW: генерирую ${v.name}');
        final samples = await _kokoro.synthesize(
          text: text,
          modelDir: modelDir.path,
          speed: 1.0,
          voiceId: v.id,
          );
        await _voicePreviewCache.put(
          voiceId: v.id,
          text: text,
          samples: samples,
          sampleRate: 24000,
        );
        cached = CachedWav(samples, 24000);
        _logMsg('VOICE PREVIEW CACHE STORE: ${v.name}');
      }

      // Между двумя быстрыми нажатиями предыдущая генерация может завершиться
      // позже новой. Старый запрос не имеет права перехватить общий плеер.
      if (!mounted || requestToken != _voicePreviewToken) return;

      final wav = KokoroEngine.floatToWav(
        cached.samples,
        sampleRate: cached.sampleRate,
      );
      await _playback.stop();
      await _playback.setAudioSource(_MemoryWavSource(wav));
      await _playback.setVolume(1.0);
      await _playback.setSpeed(1.0);
      await _playback.play();
      await _playback.playerStateStream.firstWhere(
        (s) =>
            s.processingState == ProcessingState.completed ||
            s.processingState == ProcessingState.idle,
      ).timeout(
        const Duration(seconds: 30),
        onTimeout: () => _playback.playerState,
      );
    } catch (e, st) {
      _logMsg('VOICE PREVIEW error: $e');
      _logMsg('$st', level: 2);
      if (mounted) {
        setState(() => _status = 'Пробник голоса: ошибка');
      }
    } finally {
      setBusy(false);
    }
  }

  void _pickVoice() {
    final us = kKokoroVoices.where((v) => v.id.startsWith('a')).toList();
    final uk = kKokoroVoices.where((v) => v.id.startsWith('b')).toList();
    showModalBottomSheet(
      context: context,
      backgroundColor: _card,
      showDragHandle: true,
      constraints: BoxConstraints(
        maxWidth: MediaQuery.sizeOf(context).width * 0.5,
      ),
      builder: (ctx) {
        String? previewingId;

        Widget header(String title) => Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
              child: Text(title,
                  style: const TextStyle(
                      color: _muted,
                      fontSize: 12,
                      fontWeight: FontWeight.w600)),
            );

        Widget tile(KokoroVoice v, StateSetter sheetSetState) {
          final sel = v.id == _voiceId;
          final previewing = previewingId == v.id;
          return ListTile(
            dense: true,
            title: Text(v.name,
                style: TextStyle(
                    color: _text,
                    fontWeight: sel ? FontWeight.bold : FontWeight.normal)),
            subtitle: Text(v.gender,
                style: const TextStyle(color: _muted, fontSize: 11)),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: 'Прослушать голос',
                  visualDensity: VisualDensity.compact,
                  onPressed: previewing
                      ? null
                      : () {
                          sheetSetState(() => previewingId = v.id);
                          unawaited(_previewVoice(v, (busy) {
                            if (!mounted) return;
                            try {
                              sheetSetState(() {
                                // Старый запрос не должен сбрасывать индикатор
                                // нового голоса, если пользователь быстро нажал другой ▶.
                                if (busy) {
                                  previewingId = v.id;
                                } else if (previewingId == v.id) {
                                  previewingId = null;
                                }
                              });
                            } catch (_) {
                              // The picker may have been closed while the preview
                              // was generating/playing. Nothing else is required.
                            }
                          }));
                        },
                  icon: Icon(
                    previewing ? Icons.hourglass_top : Icons.play_arrow,
                    color: previewing ? _accent : _ok,
                    size: 22,
                  ),
                ),
                if (sel)
                  const Padding(
                    padding: EdgeInsets.only(left: 2),
                    child: Icon(Icons.check, color: _ok, size: 18),
                  ),
              ],
            ),
            onTap: () async {
              if (v.id == _voiceId) {
                Navigator.pop(ctx);
                return;
              }
              _cacheEpoch++;
              _phraseGenerationToken++;
              _neuralPrepareTimer?.cancel();
              _idlePrefetchTimer?.cancel();
              setState(() {
                _voiceId = v.id;
                _curInd = '—'; _nextInd = '—';
                _curIndColor = _muted; _nextIndColor = _muted;
                _neuralReference16k = null;
                _lastRefAsr = null; _lastRefAsrAudio = null;
              });
              _ramAudioCache.clear();
              // Смена голоса всегда начинает новый цикл: дожидаемся завершения
              // старого инференса, выгружаем TTS и удаляем все старые WAV.
              await _stopTtsWorkerAfterPendingGeneration();
              await _audioCache.clear();
              await _refreshAudioCacheStats();
              await _persist();
              Navigator.pop(ctx);
              if (!_browserMode && _ttsModelReady) {
                _scheduleNeuralIdleWork();
              }
            },
          );
        }

        return SafeArea(
          child: StatefulBuilder(
            builder: (ctx, sheetSetState) => ListView(
              children: [
                header('🇺🇸 Американские голоса'),
                ...us.map((v) => tile(v, sheetSetState)),
                header('🇬🇧 Британские голоса'),
                ...uk.map((v) => tile(v, sheetSetState)),
                const SizedBox(height: 12),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<bool> _confirmModelAction({required bool reload}) async {
    final title = reload ? 'Перезагрузить нейромодели?' : 'Очистить нейромодели?';
    final message = reload
        ? 'Текущие файлы ASR и Kokoro будут удалены после завершения уже начатых native-операций, затем модели будут скачаны заново.'
        : 'Файлы ASR и Kokoro будут удалены с устройства. Сгенерированные аудиофайлы кэша не удаляются этой кнопкой.';
    return await showDialog<bool>(
          context: context,
          builder: (dctx) => AlertDialog(
            backgroundColor: _card,
            title: Text(title, style: const TextStyle(color: _text)),
            content: Text(message, style: const TextStyle(color: _muted, height: 1.4)),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dctx, false),
                child: const Text('Отмена'),
              ),
              FilledButton(
                style: FilledButton.styleFrom(backgroundColor: _accent, foregroundColor: Colors.black),
                onPressed: () => Navigator.pop(dctx, true),
                child: Text(reload ? 'Очистить и скачать' : 'Очистить'),
              ),
            ],
          ),
        ) ??
        false;
  }

  Future<void> _clearNeuralModelsOnly() async {
    await _waitForNativeWorkBeforeModelReset();
    try {
      await _models.clearModels();
      _ttsModelReady = false;
      _asrFilesReady = false;
      _asrModelReady = false;
      if (mounted) {
        setState(() => _status = 'Нейромодели удалены');
      }
    } catch (e) {
      if (mounted) setState(() => _status = 'Ошибка удаления моделей: $e');
    }
  }

  void _openSettings() {
    showModalBottomSheet(
      context: context,
      backgroundColor: _card,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (ctx) {
        return DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.80,
          minChildSize: 0.4,
          maxChildSize: 0.92,
          builder: (ctx, scrollCtrl) {
            return StatefulBuilder(
              builder: (ctx, setLocal) {
                void upd(VoidCallback fn) {
                  setState(fn);
                  setLocal(() {});
                  _persist();
                }

                return ListView(
                  controller: scrollCtrl,
                  padding: EdgeInsets.fromLTRB(16, 0, 16, MediaQuery.of(ctx).padding.bottom + 32),
                  children: [
                    const Text('Настройки тренажёра',
                        style: TextStyle(
                            color: _text,
                            fontSize: 18,
                            fontWeight: FontWeight.bold)),
                    const SizedBox(height: 12),
                    // Tabs visual
                    Row(
                      children: [
                        Expanded(
                          child: _tabChip('Настройки', true, () {}),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: _tabChip('Память', false, () {
                            Navigator.pop(ctx);
                            _openMemorySheet();
                          }),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Модели ASR/TTS: Kokoro-82M + wav2vec2 · локальный ONNX.\n'
                      'Эталон для сравнения — непосредственно аудио Kokoro.',
                      style: const TextStyle(color: _muted, fontSize: 11, height: 1.35),
                    ),
                    const SizedBox(height: 14),
                    _sectionTitle('Сравнение'),
                    Row(
                      children: [
                        _radio(
                          selected: _compareUnit == 'phoneme',
                          label: 'По фонемам',
                          onTap: () => upd(() => _compareUnit = 'phoneme'),
                        ),
                        const SizedBox(width: 12),
                        _radio(
                          selected: _compareUnit == 'word',
                          label: 'По словам',
                          onTap: () => upd(() => _compareUnit = 'word'),
                        ),
                      ],
                    ),
                    const Text(
                      'Фонемы — строже. Слова — средний балл по словам.',
                      style: TextStyle(color: _muted, fontSize: 11),
                    ),
                    const SizedBox(height: 12),
                    _sectionTitle('Сложность'),
                    Wrap(
                      spacing: 10,
                      children: [
                        _radio(
                          selected: _difficulty == 'easy',
                          label: 'Лёгкий',
                          onTap: () => upd(() => _difficulty = 'easy'),
                        ),
                        _radio(
                          selected: _difficulty == 'mid',
                          label: 'Средний',
                          onTap: () => upd(() => _difficulty = 'mid'),
                        ),
                        _radio(
                          selected: _difficulty == 'high',
                          label: 'Высокий',
                          onTap: () => upd(() => _difficulty = 'high'),
                        ),
                      ],
                    ),
                    const Text(
                      'Высокий — как раньше. Средний/лёгкий — мягче пороги в Auto.',
                      style: TextStyle(color: _muted, fontSize: 11),
                    ),
                    const SizedBox(height: 12),
                    _sectionTitle('Кэш нейро-аудио'),
                    _radio(
                      selected: _neuralKeep == 'pair',
                      label: '2 файла (текущий + следующий)',
                      onTap: () {
                        upd(() => _neuralKeep = 'pair');
                        if (!_browserMode && _ttsModelReady) {
                          unawaited(_applyCachePolicy());
                          _scheduleNeuralIdleWork();
                        }
                      },
                    ),
                    const SizedBox(height: 4),
                    _radio(
                      selected: _neuralKeep == 'all',
                      label: 'Все фразы списка',
                      onTap: () {
                        upd(() => _neuralKeep = 'all');
                        // «Все» только меняет срок хранения. Генерация остаётся
                        // последовательной и запускается лишь в idle.
                        if (!_browserMode && _ttsModelReady) _scheduleNeuralIdleWork();
                      },
                    ),
                    const SizedBox(height: 12),
                    const SizedBox(height: 12),
                    _label('Вставка из буфера'),
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      title: const Text(
                        'Пропускать дубликаты',
                        style: TextStyle(color: _text, fontSize: 13),
                      ),
                      subtitle: const Text(
                        'Да — точные совпадения не добавляются. Нет — все фразы из буфера попадают в список.',
                        style: TextStyle(color: _muted, fontSize: 11),
                      ),
                      value: _pasteSkipDuplicates,
                      activeColor: _ok,
                      onChanged: (v) =>
                          upd(() => _pasteSkipDuplicates = v ?? true),
                    ),
                    const SizedBox(height: 12),
                    // Microphone expandable
                    Theme(
                      data: Theme.of(context).copyWith(
                        dividerColor: Colors.transparent,
                        unselectedWidgetColor: _muted,
                      ),
                      child: ExpansionTile(
                        initiallyExpanded: false,
                        tilePadding: EdgeInsets.zero,
                        title: const Text('Микрофон и запись',
                            style: TextStyle(color: _text, fontSize: 14)),
                        iconColor: _muted,
                        collapsedIconColor: _muted,
                        children: [
                          _label(
                              'Порог начала записи (детектор речи)'),
                          SliderTheme(
                            data: _sliderTheme(active: const Color(0xFF2196F3)),
                            child: Slider(
                              value: _micSens,
                              min: 0,
                              max: 1,
                              onChanged: (v) => upd(() => _micSens = v),
                            ),
                          ),
                          Text(
                            'Сейчас: ${(_micSens * 100).round()}%\n'
                            'Правее — легче «услышать» речь (тише звуки запускают запись).\n'
                            'Левее — только более громкая речь; тихие шумы игнорируются.\n'
                            'На громкость самой записи не влияет — только когда запись начинается и заканчивается.',
                            style: const TextStyle(color: _muted, fontSize: 11, height: 1.35),
                          ),
                          CheckboxListTile(
                            contentPadding: EdgeInsets.zero,
                            dense: true,
                            title: const Text(
                                'Выравнивать громкость «Моя запись»',
                                style: TextStyle(color: _text, fontSize: 13)),
                            subtitle: const Text(
                              'При воспроизведении «Я»: чуть тише/громче по пику записи. Сам файл не меняется.',
                              style: TextStyle(color: _muted, fontSize: 11),
                            ),
                            value: _micAgc,
                            activeColor: _ok,
                            onChanged: (v) =>
                                upd(() => _micAgc = v ?? true),
                          ),
                          CheckboxListTile(
                            contentPadding: EdgeInsets.zero,
                            dense: true,
                            title: const Text('Сигнал перед началом записи',
                                style: TextStyle(color: _text, fontSize: 13)),
                            subtitle: const Text(
                              'В ручном можно выключить. В Auto сигнал всегда.',
                              style: TextStyle(color: _muted, fontSize: 11),
                            ),
                            value: _recordBeep,
                            activeColor: _ok,
                            onChanged: (v) =>
                                upd(() => _recordBeep = v ?? true),
                          ),
                          CheckboxListTile(
                            contentPadding: EdgeInsets.zero,
                            dense: true,
                            title: const Text(
                                'Автоматически воспроизводить мою запись',
                                style: TextStyle(color: _text, fontSize: 13)),
                            subtitle: const Text(
                              'В ручном — по настройке. В Auto — всегда.',
                              style: TextStyle(color: _muted, fontSize: 11),
                            ),
                            value: _autoPlayRecorded,
                            activeColor: _ok,
                            onChanged: (v) =>
                                upd(() => _autoPlayRecorded = v ?? true),
                          ),
                          CheckboxListTile(
                            contentPadding: EdgeInsets.zero,
                            dense: true,
                            title: const Text(
                                'Выравнивать громкость записи для ASR',
                                style: TextStyle(color: _text, fontSize: 13)),
                            subtitle: const Text(
                              'Только копия для ASR; на кнопку «Я» не влияет.',
                              style: TextStyle(color: _muted, fontSize: 11),
                            ),
                            value: _asrVolumeMatch,
                            activeColor: _ok,
                            onChanged: (v) =>
                                upd(() => _asrVolumeMatch = v ?? true),
                          ),
                          const SizedBox(height: 6),
                          OutlinedButton(
                            onPressed: () async {
                              setState(() {
                                _recStatus = 'Тест микрофона…';
                                _micTestHint = 'Говорите…';
                              });
                              setLocal(() {});
                              // обновляем индикатор уровня, пока идёт запись
                              final ticker = Stream.periodic(
                                      const Duration(milliseconds: 120))
                                  .listen((_) {
                                if (_recording) setLocal(() {});
                              });
                              final ok =
                                  await _runRecordingSession(auto: false);
                              await ticker.cancel();
                              setState(() {
                                _status = ok
                                    ? 'Тест: OK — запись проиграна'
                                    : 'Тест: ${_recStatus.isNotEmpty ? _recStatus : "не удалось"}';
                                _micTestHint = ok
                                    ? 'Тест завершён'
                                    : (_recStatus.isNotEmpty
                                        ? _recStatus
                                        : 'Нет голоса / ошибка');
                              });
                              setLocal(() {});
                            },
                            style: OutlinedButton.styleFrom(
                              foregroundColor: _text,
                              side: const BorderSide(color: _border),
                            ),
                            child: const Text(
                                'Тест микрофона (запись → воспроизведение)'),
                          ),
                          const SizedBox(height: 10),
                          _levelBar(),
                          const SizedBox(height: 4),
                          Text(
                            _recStatus.isEmpty ? ' ' : _recStatus,
                            style: const TextStyle(color: _muted, fontSize: 12),
                          ),
                          const SizedBox(height: 8),
                        ],
                      ),
                    ),
                    const SizedBox(height: 8),
                    _sectionTitle('Лог'),
                    Wrap(
                      spacing: 10,
                      children: [
                        _radio(
                          selected: _logLevel == 0,
                          label: 'Выкл',
                          onTap: () => upd(() => _logLevel = 0),
                        ),
                        _radio(
                          selected: _logLevel == 1,
                          label: 'Обычный',
                          onTap: () => upd(() => _logLevel = 1),
                        ),
                        _radio(
                          selected: _logLevel == 2,
                          label: 'Расширенный',
                          onTap: () => upd(() => _logLevel = 2),
                        ),
                      ],
                    ),
                    const Text(
                      'По умолчанию выкл. Расширенный — детали записи/сравнения.',
                      style: TextStyle(color: _muted, fontSize: 11),
                    ),
                    const SizedBox(height: 14),
                    OutlinedButton(
                      onPressed: () async {
                        await _clearTempFiles();
                      },
                      style: OutlinedButton.styleFrom(
                        foregroundColor: _text,
                        side: const BorderSide(color: _border),
                        minimumSize: const Size.fromHeight(44),
                      ),
                      child: const Text('Очистить временные файлы тренажёра'),
                    ),
                    const SizedBox(height: 6),
                    const Text(
                      'Удаляет сгенерированные нейро-файлы и временные WAV. Модели не трогает.',
                      style: TextStyle(color: _muted, fontSize: 11),
                    ),
                    const SizedBox(height: 10),
                    OutlinedButton(
                      onPressed: () async {
                        final ok = await _confirmModelAction(reload: false);
                        if (!ok) return;
                        Navigator.pop(ctx);
                        await _clearNeuralModelsOnly();
                      },
                      style: OutlinedButton.styleFrom(
                        foregroundColor: _text,
                        side: const BorderSide(color: _border),
                        minimumSize: const Size.fromHeight(44),
                      ),
                      child: const Text('Очистить нейромодели'),
                    ),
                    const SizedBox(height: 8),
                    OutlinedButton(
                      onPressed: () async {
                        final ok = await _confirmModelAction(reload: true);
                        if (!ok) return;
                        Navigator.pop(ctx);
                        await _downloadModels(forceReload: true);
                      },
                      style: OutlinedButton.styleFrom(
                        foregroundColor: _text,
                        side: const BorderSide(color: _border),
                        minimumSize: const Size.fromHeight(44),
                      ),
                      child:
                          const Text('Очистить и перезагрузить нейромодели'),
                    ),
                    const SizedBox(height: 8),
                    OutlinedButton(
                      onPressed: () async {
                        Navigator.pop(ctx);
                        await _downloadModels();
                      },
                      style: OutlinedButton.styleFrom(
                        foregroundColor: _accent,
                        side: const BorderSide(color: _accent),
                        minimumSize: const Size.fromHeight(44),
                      ),
                      child: const Text('Скачать нейромодели сейчас'),
                    ),
                    const SizedBox(height: 16),
                    FilledButton(
                      onPressed: () => Navigator.pop(ctx),
                      style: FilledButton.styleFrom(
                        backgroundColor: const Color(0xFF2A2A2A),
                        foregroundColor: _text,
                        minimumSize: const Size.fromHeight(44),
                      ),
                      child: const Text('Закрыть'),
                    ),
                  ],
                );
              },
            );
          },
        );
      },
    );
  }

  String _formatBytes(int b) {
    if (b < 1024) return '${b} B';
    if (b < 1024 * 1024) return '${(b / 1024).toStringAsFixed(1)} KB';
    if (b < 1024 * 1024 * 1024) return '${(b / (1024 * 1024)).toStringAsFixed(1)} MB';
    return '${(b / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }

  void _openMemorySheet() {
    showModalBottomSheet(
      context: context,
      backgroundColor: _card,
      showDragHandle: true,
      builder: (ctx) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text('Память и кэш тренажёра',
                    style: TextStyle(
                        color: _text,
                        fontSize: 17,
                        fontWeight: FontWeight.bold)),
                const SizedBox(height: 10),
                const Text(
                  'Нейромодели и сгенерированные фразы хранятся отдельно.\n'
                  'Фразы Kokoro не генерируются повторно: кэш учитывает текст, голос и скорость.',
                  style: TextStyle(color: _muted, fontSize: 12, height: 1.35),
                ),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: const Color(0xFF141414),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: _border),
                  ),
                  child: Text(
                    'Кэш нейромоделей: локально на диске\n'
                    'ASR Session: ${_asrModelReady ? 'готов' : 'нет'}\n'
                    'Нейро-аудио: $_audioCacheCount фраз · ${_formatBytes(_audioCacheBytes)}\n'
                    'Каталог: Documents/kokoro_audio_cache_v2',
                    style: TextStyle(color: _text, fontSize: 13, height: 1.45),
                  ),
                ),
                const SizedBox(height: 12),
                OutlinedButton(
                  onPressed: () async {
                    Navigator.pop(ctx);
                    await _clearNeuralAudioCache();
                  },
                  style: OutlinedButton.styleFrom(
                    foregroundColor: _accent,
                    side: const BorderSide(color: _accent),
                    minimumSize: const Size.fromHeight(44),
                  ),
                  child: const Text('Очистить кэш нейро-аудио'),
                ),
                const SizedBox(height: 8),
                FilledButton(
                  onPressed: () => Navigator.pop(ctx),
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFF2A2A2A),
                    foregroundColor: _text,
                  ),
                  child: const Text('Закрыть'),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  void _openHelp() {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: _card,
        title: const Text('Как пользоваться', style: TextStyle(color: _text)),
        content: const SingleChildScrollView(
          child: Text(
            'Первый запуск\n\n'
            '1. Включите «Нейро» и дождитесь зелёных точек ASR и TTS. Первый раз модели скачиваются из интернета и это может занять несколько минут.\n\n'
            '2. Если загрузка зависла, проверьте интернет/VPN. В ⚙️ есть «Очистить и перезагрузить нейромодели».\n\n'
            '3. Пока модели грузятся, можно пользоваться «Браузерным» режимом — он не требует нейромоделей.\n\n'
            'Режимы и кнопки\n\n'
            '• «Браузерный» — системный голос телефона, быстро, без нейромоделей.\n'
            '• «Нейро» — Kokoro + нейроанализ произношения. Голос выбирается рядом с режимом.\n'
            '• «Текущая / Следующая» — состояние конкретного аудиофайла: ✓ готов, ⏳ генерация, — файла ещё нет.\n'
            '• «Браузер / Нейро» в карточке — воспроизведение эталона. Во время воспроизведения кнопка становится «Стоп»; повторное нажатие продолжает воспроизведение там, где это поддерживает движок.\n'
            '• «Запись» — после сигнала говорите; запись останавливается после паузы.\n'
            '• «Я» — воспроизведение вашей последней записи.\n'
            '• «Старт» — автоматический цикл тренировки.\n'
            '• «Простой / Подробный» — краткий или детальный результат сравнения.\n'
            '• ⚙️ — сравнение по словам/фонемам, сложность, кэш, микрофон и лог.\n\n'
            'Кэш\n\n'
            'В режиме «2 файла» хранятся только текущая и следующая фразы. При смене голоса или скорости старые варианты не считаются готовыми и создаются заново.\n\n'
            'В режиме «Все фразы списка» сохраняются все варианты текущего списка с учётом голоса и скорости.\n\n'
            'Оценка\n\n'
            'При сравнении по словам цвет слова показывает качество: зелёный — совпадение, жёлтый/оранжевый — промежуточный результат, красный — заметное расхождение. В подробном режиме можно посмотреть фонемные детали.\n\n'
            'Фонемный режим показывает соответствие отдельных фонем: зелёные совпали, красные отличаются, оранжевые обозначают лишние фонемы.\n\n'
            'Индикаторы ASR и TTS\n\n'
            'Зелёный — движок готов. Быстро мигающий оранжевый — загрузка/подготовка. Быстро мигающий зелёный — сейчас идёт TTS или ASR-анализ.',
            style: TextStyle(color: _muted, fontSize: 13, height: 1.45),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Понятно')),
        ],
      ),
    );
  }

  Widget _tabChip(String label, bool selected, VoidCallback onTap) {
    return Material(
      color: selected ? const Color(0xFF2A2A2A) : Colors.transparent,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 10),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: _border),
          ),
          child: Text(label,
              style: TextStyle(
                  color: _text,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w400)),
        ),
      ),
    );
  }

  Widget _sectionTitle(String t) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Text(t,
            style: const TextStyle(
                color: _text, fontWeight: FontWeight.w600, fontSize: 14)),
      );

  SliderThemeData _sliderTheme({Color active = const Color(0xFF2196F3)}) {
    return SliderTheme.of(context).copyWith(
      activeTrackColor: active,
      inactiveTrackColor: const Color(0xFF333333),
      thumbColor: Colors.white,
      overlayColor: active.withOpacity(0.15),
      trackHeight: 3,
    );
  }

  Widget _label(String t) => Padding(
        padding: const EdgeInsets.only(bottom: 0, top: 2),
        child: Text(t, style: const TextStyle(color: _muted, fontSize: 11)),
      );

  Widget _radio({
    required bool selected,
    required String label,
    VoidCallback? onTap,
    bool compact = false,
  }) {
    return InkWell(
      onTap: onTap,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            selected ? Icons.radio_button_checked : Icons.radio_button_off,
            size: compact ? 16 : 18,
            color: selected ? const Color(0xFF2196F3) : _muted,
          ),
          SizedBox(width: compact ? 4 : 6),
          Text(label,
              style: TextStyle(
                  color: _text, fontSize: compact ? 12 : 13)),
        ],
      ),
    );
  }

  Widget _iconBtn(
    IconData icon,
    VoidCallback? onTap, {
    double size = 40,
    bool highlight = false,
  }) {
    return Material(
      color: highlight ? const Color(0xFF315A8A) : const Color(0xFF2A2A2A),
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 100),
          width: size,
          height: size,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: highlight ? const Color(0xFF4C8DFF) : Colors.transparent,
              width: highlight ? 2 : 0,
            ),
          ),
          child: Transform.translate(
            offset: highlight ? const Offset(0, -1) : Offset.zero,
            child: Icon(icon, size: 18, color: onTap == null ? _muted : _text),
          ),
        ),
      ),
    );
  }

  Widget _actionBtn({
    required IconData icon,
    required String label,
    Color color = _text,
    bool highlight = false,
    Color highlightColor = const Color(0xFF4C8DFF),
    bool compact = false,
    VoidCallback? onTap,
  }) {
    final border = highlight
        ? Border.all(color: highlightColor, width: 2)
        : Border.all(color: _border);
    return Material(
      color: const Color(0xFF222222),
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          padding: EdgeInsets.symmetric(
              vertical: compact ? 8 : 11, horizontal: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: border,
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: compact ? 15 : 17,
                  color: onTap == null ? _muted : color),
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                  label,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: onTap == null ? _muted : color,
                    fontWeight: FontWeight.w600,
                    fontSize: compact ? 12 : 13,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _bigBtn({
    IconData? icon,
    required String label,
    VoidCallback? onTap,
  }) {
    return Material(
      color: const Color(0xFF1E1E1E),
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(vertical: 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: _border),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (icon != null) ...[
                Icon(icon, color: _text, size: 18),
                const SizedBox(width: 8),
              ],
              Text(label,
                  style: const TextStyle(
                      color: _text, fontSize: 14, fontWeight: FontWeight.w500)),
            ],
          ),
        ),
      ),
    );
  }
}
