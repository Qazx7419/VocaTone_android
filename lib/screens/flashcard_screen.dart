import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/flashcard_models.dart';
import '../services/dictionary_store.dart';
import '../services/dictionary_sync_service.dart';
import '../services/flashcard_audio_manager.dart';
import '../services/flashcard_progress_store.dart';
import '../services/flashcard_queue.dart';
import '../services/flashcard_scheduler.dart';
import '../widgets/flashcard_details_content.dart';
import '../widgets/dictionary_entry_editor.dart';
import '../widgets/dictionary_voice_picker.dart';

class FlashcardScreen extends StatefulWidget {
  const FlashcardScreen({super.key});

  @override
  State<FlashcardScreen> createState() => _FlashcardScreenState();
}

class _FlashcardScreenState extends State<FlashcardScreen>
    with WidgetsBindingObserver {
  static const _maxWordsPreference = 'flashcard-session-word-limit-v1';

  final _dict = DictionaryStore.instance;
  final _progress = FlashcardProgressStore.instance;
  final _queue = FlashcardQueue();
  final _audio = FlashcardAudioManager();

  bool _loading = true;
  bool _revealed = false;
  bool _answerChecked = false;
  bool? _answerIsCorrect;
  bool _sessionActive = false;
  bool _ratingInProgress = false;
  bool _detailsLoading = false;
  int _prefetchGeneration = 0;
  String? _status;
  String? _loadError;
  int _maxWordsPerSession = 25;
  final _typeCtrl = TextEditingController();

  DictionaryEntry? _currentEntry;
  FlashcardMode? _currentMode;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _bootstrap();
  }

  static const _breakGapDays = 4;
  static const _breakHandledKey = 'flashcard-break-handled-until-v1';

  Future<void> _bootstrap() async {
    try {
      await _dict.load();
      await _progress.syncWithDictionary(_dict);
      await _audio.loadFromDictionarySettings();
      final prefs = await SharedPreferences.getInstance();
      final savedLimit = prefs.getInt(_maxWordsPreference) ?? 25;
      if (!mounted) return;
      setState(() {
        _maxWordsPerSession = savedLimit.clamp(5, 100).toInt();
        _loading = false;
        _status = _dict.entries.isEmpty
            ? 'Словарь пуст. Добавьте слова, затем вернитесь к карточкам.'
            : null;
      });
      // После первой отрисовки — предложить сдвинуть график, если был перерыв.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        unawaited(_maybeOfferScheduleResume());
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadError = 'Не удалось загрузить словарь или прогресс карточек: $e';
      });
    }
  }

  /// Если занятий не было ≥ 4 дней и накопилась очередь — спросить, как продолжить.
  Future<void> _maybeOfferScheduleResume() async {
    if (!mounted || _dict.entries.isEmpty) return;
    final last = _progress.lastActivityAt;
    if (last == null) return;
    final now = DateTime.now();
    final gap = now.difference(last);
    if (gap.inDays < _breakGapDays) return;

    final overdue = _progress.countOverdue(now: now);
    if (overdue <= 0) return;

    final prefs = await SharedPreferences.getInstance();
    final handledUntil = prefs.getString(_breakHandledKey);
    // Не спрашивать повторно за тот же перерыв (пока не было новой активности).
    if (handledUntil != null && handledUntil == last.toUtc().toIso8601String()) {
      return;
    }

    final days = gap.inDays;
    if (!mounted) return;
    final choice = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('Перерыв в занятиях'),
        content: Text(
          'Вы не занимались $days ${_dayWord(days)}. '
          'В очереди уже $overdue ${_cardWord(overdue)}, срок которых наступил за это время.\n\n'
          'Как продолжить?\n\n'
          '• Разобрать очередь — повторить все накопившиеся карточки сейчас.\n'
          '• Сдвинуть график — перенести сроки на длину перерыва, '
          'чтобы ритм возобновился с сегодняшнего дня без «хвоста».',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'keep'),
            child: const Text('Разобрать очередь'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, 'shift'),
            child: const Text('Сдвинуть график'),
          ),
        ],
      ),
    );

    await prefs.setString(_breakHandledKey, last.toUtc().toIso8601String());
    if (!mounted || choice == null) return;

    if (choice == 'shift') {
      final n = await _progress.shiftScheduleBy(gap);
      if (mounted) {
        setState(() {
          _status =
              'График сдвинут на $days ${_dayWord(days)} '
              '($n сроков перенесено). Можно начинать в обычном ритме.';
        });
      }
    } else if (mounted) {
      setState(() {
        _status =
            'Продолжаем с накопленной очередью: $overdue ${_cardWord(overdue)}.';
      });
    }
  }

  static String _dayWord(int n) {
    final m = n % 10;
    final m100 = n % 100;
    if (m100 >= 11 && m100 <= 14) return 'дней';
    if (m == 1) return 'день';
    if (m >= 2 && m <= 4) return 'дня';
    return 'дней';
  }

  static String _cardWord(int n) {
    final m = n % 10;
    final m100 = n % 100;
    if (m100 >= 11 && m100 <= 14) return 'карточек';
    if (m == 1) return 'карточка';
    if (m >= 2 && m <= 4) return 'карточки';
    return 'карточек';
  }

  Map<String, int> _summary() {
    final all = _progress.all.values.toList();
    var dueExercises = 0;
    var newExercises = 0;
    var reviews = 0;
    var archiveWords = 0;
    final dueWords = <String>{};
    final wordIds = _dict.entries.map((e) => e.id).toSet();
    for (final p in all) {
      if (!wordIds.contains(p.wordId)) continue;
      reviews += p.reviewCount;
      if (!p.hasBeenReviewed) {
        newExercises++;
        dueExercises++;
        dueWords.add(p.wordId);
      } else if (FlashcardScheduler.isDue(p)) {
        dueExercises++;
        dueWords.add(p.wordId);
      }
    }
    for (final entry in _dict.entries) {
      if (_progress.isWordArchive(entry.id)) archiveWords++;
    }
    return {
      'due': dueExercises,
      'dueWords': dueWords.length,
      'new': newExercises,
      'reviews': reviews,
      'archiveWords': archiveWords,
      'words': _dict.entries.length,
    };
  }

  Future<void> _startSession() async {
    if (_loadError != null) return;
    await _progress.syncWithDictionary(_dict);

    final validIds = _dict.entries.map((e) => e.id).toSet();
    final saved = _progress.savedSession;
    if (saved != null) {
      _queue.restore(saved, validWordIds: validIds);
      if (_queue.current != null) {
        _status = 'Продолжаем незавершённую сессию.';
      } else {
        await _progress.clearSession();
        _queue.clear();
      }
    }

    if (_queue.isEmpty) {
      final createdAt = {
        for (final entry in _dict.entries) entry.id: entry.createdAt,
      };
      _queue.rebuild(
        _progress.all.values,
        wordCreatedAt: createdAt,
        maxWords: _maxWordsPerSession,
      );
      if (_queue.isEmpty) {
        if (mounted) {
          final next = _progress.nextFutureDueAt;
          setState(() {
            _status = next != null
                ? 'Сейчас очередь пуста. Следующее повторение ${_formatDueIn(next)}.'
                : 'Нет доступных упражнений. Загляните позже.';
            _sessionActive = false;
          });
        }
        return;
      }
      await _progress.saveSession(_queue.toJson());
    }

    if (!mounted) return;
    setState(() {
      _sessionActive = true;
      _status = null;
    });
    await _showCurrent();
  }

  Future<void> _showCurrent() async {
    final item = _queue.current;
    if (item == null) {
      if (mounted) {
        setState(() {
          _sessionActive = false;
          _currentEntry = null;
          _currentMode = null;
          _ratingInProgress = false;
          _status = _progress.nextFutureDueAt != null
              ? 'Сессия завершена. Следующее повторение ${_formatDueIn(_progress.nextFutureDueAt!)}.'
              : 'Сессия завершена. Можно начать снова.';
        });
      }
      await _progress.clearSession();
      await _audio.stop();
      return;
    }

    DictionaryEntry? entry;
    for (final candidate in _dict.entries) {
      if (candidate.id == item.wordId) {
        entry = candidate;
        break;
      }
    }
    if (entry == null) {
      _queue.markCurrentDone();
      await _progress.saveSession(_queue.toJson());
      await _showCurrent();
      return;
    }

    _progress.ensure(item.wordId, item.mode);
    if (!mounted) return;
    setState(() {
      _currentEntry = entry;
      _currentMode = item.mode;
      _revealed = false;
      _answerChecked = false;
      _answerIsCorrect = null;
      _ratingInProgress = false;
      _detailsLoading = false;
      _status = null;
      _typeCtrl.clear();
    });

    // Не блокируем показ карточки подготовкой всей пачки аудио.
    unawaited(_prefetchAudio());
    if (item.mode.needsAudio) {
      unawaited(_playCardAudio(entry.english));
    } else {
      unawaited(_audio.stop());
    }
  }

  Future<void> _checkTypedAnswer() async {
    final entry = _currentEntry;
    if (entry == null || _currentMode != FlashcardMode.audioToEn) return;
    // Скрываем клавиатуру, чтобы были видны оценка и результат проверки.
    FocusScope.of(context).unfocus();
    final typed = _normalizeAnswer(_typeCtrl.text);
    if (typed.isEmpty) {
      setState(() {
        _status = 'Сначала введите английское слово.';
        _answerChecked = false;
        _answerIsCorrect = null;
      });
      return;
    }

    setState(() {
      _answerChecked = true;
      _answerIsCorrect = typed == _normalizeAnswer(entry.english);
      _revealed = true;
      _detailsLoading = true;
      _status = null;
    });

    try {
      await _dict.enrichEntry(entry);
    } catch (_) {
      // Онлайн-данные необязательны: проверка написания работает локально.
    } finally {
      if (mounted && _currentEntry?.id == entry.id) {
        setState(() => _detailsLoading = false);
      }
    }
  }

  String _normalizeAnswer(String value) =>
      value.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

  Future<void> _revealCard() async {
    if (_revealed) return;
    final entry = _currentEntry;
    setState(() {
      _revealed = true;
      _detailsLoading = true;
    });
    if (entry == null) return;
    try {
      await _dict.enrichEntry(entry);
    } catch (_) {
      // Онлайн-данные необязательны: базовая карточка остаётся доступной.
    } finally {
      if (mounted && _currentEntry?.id == entry.id) {
        setState(() => _detailsLoading = false);
      }
    }
  }

  Future<void> _editCurrentEntry() async {
    final entry = _currentEntry;
    if (entry == null) return;
    final changed = await showDictionaryEntryEditor(
      context,
      entry,
      onSaved: () async {
        final sync = DictionarySyncService.instance;
        if (sync.isLoggedIn) {
          try {
            await sync.sync();
          } catch (e) {
            if (mounted) {
              setState(() => _status =
                  'Изменения сохранены локально. Синхронизация не выполнена: $e');
            }
          }
        }
      },
    );
    if (changed && mounted) {
      setState(() {
        _status = 'Изменения карточки сохранены';
      });
    }
  }

  Future<void> _playCardAudio(String english) async {
    try {
      await _audio.loadFromDictionarySettings();
      if (!_audio.isBrowserTts && !await _audio.isModelReady) {
        if (mounted) {
          setState(() {
            _status =
                'Модель Kokoro не готова. Выберите «Браузерная озвучка» '
                'в голосе словаря или откройте тренажёр и дождитесь загрузки модели.';
          });
        }
        return;
      }
      await _audio.play(english);
    } catch (e) {
      if (mounted) {
        setState(() => _status = 'Не удалось подготовить аудио: $e');
      }
    }
  }

  Future<void> _prefetchAudio() async {
    final generation = ++_prefetchGeneration;
    final upcoming = <String>[];
    final seen = <String>{};
    final items = _queue.items;
    for (var i = _queue.currentIndex; i < items.length && upcoming.length < 10; i++) {
      final item = items[i];
      if (!item.mode.needsAudio) continue;
      final key = item.wordId;
      if (!seen.add(key)) continue;
      for (final entry in _dict.entries) {
        if (entry.id == item.wordId) {
          upcoming.add(entry.english);
          break;
        }
      }
    }
    try {
      if (generation == _prefetchGeneration) _audio.retainOnly(upcoming);
      await _audio.ensurePrepared(upcoming);
    } catch (_) {
      // Подготовка аудио не блокирует работу с остальными режимами карточек.
    }
  }

  Future<void> _onRated(int stars) async {
    final entry = _currentEntry;
    final mode = _currentMode;
    if (entry == null || mode == null || _ratingInProgress) return;
    setState(() => _ratingInProgress = true);

    final oldProgressJson = _progress.ensure(entry.id, mode).toJson();
    final oldSessionJson = _queue.toJson();
    final oldSessionUpdatedAt = _progress.sessionUpdatedAt;
    try {
      await _progress.recordRatingAndSession(
        wordId: entry.id,
        mode: mode,
        stars: stars,
        updateSessionAfterRating: () {
          _queue.markCurrentDone();
          _queue.appendNewlyDueForSelectedWords(_progress.all.values);
          return _queue.toJson();
        },
      );
      await _showCurrent();
    } catch (e) {
      _queue.restore(oldSessionJson);
      _progress.restoreInMemoryAfterSaveFailure(
        progressJson: oldProgressJson,
        sessionJson: oldSessionJson,
        sessionUpdatedAt: oldSessionUpdatedAt,
      );
      if (mounted) {
        setState(() {
          _ratingInProgress = false;
          _status = 'Не удалось сохранить оценку. Повторите попытку: $e';
        });
      }
    }
  }

  Future<void> _stopSession() async {
    await _audio.stop();
    if (!mounted) return;
    setState(() {
      _sessionActive = false;
      _currentEntry = null;
      _currentMode = null;
      _status = 'Сессия приостановлена. Можно продолжить позже.';
    });
    // Снимок очереди уже сохраняется после старта и каждой оценки.
    // Текущая карточка остаётся первой незавершённой при возобновлении.
  }

  Future<void> _openSettings() async {
    var selected = _maxWordsPerSession.toDouble();
    final result = await showDialog<int>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: const Text('Настройки карточек'),
          content: SizedBox(
            width: 360,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Максимум слов в одной сессии'),
                const SizedBox(height: 12),
                Center(
                  child: Text(
                    '${selected.round()} слов',
                    style: Theme.of(context).textTheme.headlineSmall,
                  ),
                ),
                Slider(
                  min: 5,
                  max: 100,
                  divisions: 19,
                  value: selected,
                  label: '${selected.round()}',
                  onChanged: (value) => setDialogState(() => selected = value),
                ),
                const Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [Text('5'), Text('100')],
                ),
                const SizedBox(height: 8),
                const Text(
                  'Все готовые упражнения выбранных слов попадут в сессию. '
                  'Например, 25 слов могут дать до 100 карточек.',
                  style: TextStyle(color: Colors.black54, fontSize: 12),
                ),
                if (_sessionActive || _progress.hasSavedSession) ...[
                  const SizedBox(height: 8),
                  const Text(
                    'Изменение применяется к следующей новой сессии; '
                    'незавершённая сессия сохраняет прежний состав.',
                    style: TextStyle(color: Colors.black54, fontSize: 12),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, selected.round()),
              child: const Text('Сохранить'),
            ),
          ],
        ),
      ),
    );
    if (result == null) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_maxWordsPreference, result);
    if (mounted) setState(() => _maxWordsPerSession = result);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      unawaited(_audio.stop());
    } else if (state == AppLifecycleState.resumed &&
        _sessionActive &&
        (_currentMode?.needsAudio ?? false) &&
        _currentEntry != null) {
      unawaited(_audio.play(_currentEntry!.english));
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _prefetchGeneration++;
    unawaited(_audio.dispose());
    _typeCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Scaffold(
        body: Center(child: CircularProgressIndicator()),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('Интервальные карточки'),
        actions: [
          IconButton(
            tooltip: 'Настройки карточек',
            onPressed: _openSettings,
            icon: const Icon(Icons.settings_outlined),
          ),
          if (_sessionActive)
            TextButton(
              onPressed: _ratingInProgress ? null : _stopSession,
              child: const Text('Стоп', style: TextStyle(color: Colors.white)),
            ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: _loadError != null
            ? Center(child: Text(_loadError!, textAlign: TextAlign.center))
            : _sessionActive && _currentEntry != null && _currentMode != null
                ? _buildCard(context)
                : _buildHome(context),
        ),
      ),
    );
  }

  Widget _buildHome(BuildContext context) {
    final hasProgress = _progress.hasSavedSession ||
        _progress.all.values.any((p) => p.hasBeenReviewed);
    final s = _summary();
    final dueNow = (s['due'] ?? 0) > 0;
    final upcoming = _progress.upcomingSchedule(limit: 5);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Слов: ${s['words']} · к повторению: ${s['dueWords']} слов / ${s['due']} упражнений · новых: ${s['new']}',
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: 6),
        Text(
          'Лимит сессии: $_maxWordsPerSession слов · до ${_maxWordsPerSession * 4} карточек',
          style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Colors.black54),
        ),
        const SizedBox(height: 6),
        Text(
          'Повторений всего: ${s['reviews']} · в архиве слов: ${s['archiveWords']}',
          style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: Colors.black54,
              ),
        ),
        const SizedBox(height: 8),
        Text(
          _progress.hasSavedSession
              ? 'Есть незавершённая сессия — продолжение начнётся с последней карточки.'
              : hasProgress
                  ? 'Есть сохранённый прогресс. Можно начать новую сессию.'
                  : 'Новые упражнения доступны сразу после добавления слов.',
          style: Theme.of(context).textTheme.bodyMedium,
        ),
        if (!dueNow && upcoming.isNotEmpty) ...[
          const SizedBox(height: 14),
          Text(
            'Расписание повторений',
            style: Theme.of(context).textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
          ),
          const SizedBox(height: 6),
          Text(
            'Если заниматься по графику, ближайшие окна такие:',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Colors.black54,
                ),
          ),
          const SizedBox(height: 8),
          ...upcoming.map((item) {
            return Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Row(
                children: [
                  Icon(Icons.schedule, size: 18,
                      color: Theme.of(context).colorScheme.primary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '${_formatDueIn(item.at)} — ${item.count} ${_exerciseWord(item.count)}',
                      style: Theme.of(context).textTheme.bodyMedium,
                    ),
                  ),
                ],
              ),
            );
          }),
          const SizedBox(height: 4),
          Text(
            'Интервалы после оценки: 10 мин → 1 ч → 6 ч → 1 дн → 3 → 7 → 14 → 30 → 60 → 90 → 120 → 180 дн.',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Colors.black45,
                  fontSize: 12,
                ),
          ),
        ],
        if (!dueNow && upcoming.isEmpty && hasProgress) ...[
          const SizedBox(height: 12),
          const Text(
            'Сейчас нет карточек к повторению — все сроки ещё впереди или прогресс только начинается.',
            style: TextStyle(color: Colors.black54),
          ),
        ],
        if (_status != null) ...[
          const SizedBox(height: 12),
          Text(_status!, style: const TextStyle(color: Colors.black54)),
        ],
        const Spacer(),
        FilledButton.icon(
          onPressed: _dict.entries.isEmpty ? null : _startSession,
          icon: const Icon(Icons.style),
          label: Text(
            _progress.hasSavedSession
                ? 'Продолжить сессию'
                : hasProgress
                    ? 'Начать повторение'
                    : 'Начать изучение',
          ),
        ),
        const SizedBox(height: 24),
      ],
    );
  }

  String _formatDueIn(DateTime due) {
    final now = DateTime.now();
    final d = due.difference(now);
    if (d.isNegative) return 'сейчас';
    if (d.inMinutes < 60) {
      final m = d.inMinutes.clamp(1, 59);
      return 'через $m ${_minWord(m)}';
    }
    if (d.inHours < 24) {
      final h = d.inHours;
      return 'через $h ${_hourWord(h)}';
    }
    final days = d.inDays;
    if (days < 1) return 'через менее суток';
    return 'через $days ${_dayWord(days)}';
  }

  static String _minWord(int n) {
    final m = n % 10;
    final m100 = n % 100;
    if (m100 >= 11 && m100 <= 14) return 'минут';
    if (m == 1) return 'минуту';
    if (m >= 2 && m <= 4) return 'минуты';
    return 'минут';
  }

  static String _hourWord(int n) {
    final m = n % 10;
    final m100 = n % 100;
    if (m100 >= 11 && m100 <= 14) return 'часов';
    if (m == 1) return 'час';
    if (m >= 2 && m <= 4) return 'часа';
    return 'часов';
  }

  static String _exerciseWord(int n) {
    final m = n % 10;
    final m100 = n % 100;
    if (m100 >= 11 && m100 <= 14) return 'упражнений';
    if (m == 1) return 'упражнение';
    if (m >= 2 && m <= 4) return 'упражнения';
    return 'упражнений';
  }

  Widget _buildCard(BuildContext context) {
    final entry = _currentEntry!;
    final mode = _currentMode!;
    final meanings = entry.meanings.isEmpty
        ? (entry.translation.isEmpty ? ['—'] : [entry.translation])
        : entry.meanings;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Icon(_modeIcon(mode), size: 19, color: Theme.of(context).colorScheme.primary),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Слово ${_queue.selectedWordIds.toList().indexOf(entry.id) + 1} '
                'из ${_queue.wordCount} · карточка ${_queue.currentIndex + 1} '
                'из ${_queue.items.length}',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Colors.black54),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Expanded(
          child: Card(
            elevation: 2,
            child: Stack(
              children: [
                InkWell(
                  onTap: mode == FlashcardMode.audioToEn ? null : _revealCard,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(24, 12, 24, 24),
                    child: Center(
                      child: SingleChildScrollView(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (!_revealed) _questionBody(entry, mode, meanings),
                            if (_revealed) ...[
                              const SizedBox(height: 22),
                              FlashcardDetailsContent(
                                entry: entry,
                                loading: _detailsLoading,
                                typedResult: mode == FlashcardMode.audioToEn && _answerChecked
                                    ? _typeCtrl.text
                                    : null,
                                typedCorrect: _answerIsCorrect,
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                Positioned(
                  top: 4,
                  right: 4,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip: 'Выбрать голос словаря',
                        onPressed: () async {
                          await showDictionaryVoicePicker(context);
                          if (mounted) await _audio.loadFromDictionarySettings();
                        },
                        icon: const Icon(Icons.record_voice_over_outlined),
                        color: Theme.of(context).colorScheme.primary,
                      ),
                      if (_revealed)
                        IconButton(
                          tooltip: 'Редактировать карточку',
                          onPressed: _editCurrentEntry,
                          icon: const Icon(Icons.edit_outlined),
                          color: Theme.of(context).colorScheme.primary,
                        ),
                      IconButton(
                        tooltip: 'Прослушать слово',
                        onPressed: () => _playCardAudio(entry.english),
                        icon: const Icon(Icons.volume_up_rounded),
                        color: Theme.of(context).colorScheme.primary,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        if (mode == FlashcardMode.audioToEn) ...[
          TextField(
            controller: _typeCtrl,
            decoration: const InputDecoration(
              labelText: 'Введите английское слово',
              border: OutlineInputBorder(),
            ),
            textCapitalization: TextCapitalization.none,
            autocorrect: false,
            onChanged: (_) {
              if (_answerChecked || _status != null) {
                setState(() {
                  _answerChecked = false;
                  _answerIsCorrect = null;
                  _status = null;
                });
              }
            },
            onSubmitted: (_) => _checkTypedAnswer(),
          ),
          const SizedBox(height: 8),
          OutlinedButton(
            onPressed: _checkTypedAnswer,
            child: const Text('Проверить'),
          ),
        ],
        if (_status != null) ...[
          const SizedBox(height: 6),
          Text(_status!, style: const TextStyle(color: Colors.redAccent)),
        ],
        if (_revealed) ...[
          const SizedBox(height: 8),
          Text('Оцените, насколько хорошо вспомнили:',
              style: Theme.of(context).textTheme.bodySmall),
          const SizedBox(height: 8),
          Row(
            children: [
              for (var s = 1; s <= 5; s++) ...[
                if (s > 1) const SizedBox(width: 6),
                Expanded(
                  child: SizedBox(
                    height: 42,
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(0, 42),
                        padding: const EdgeInsets.symmetric(horizontal: 2),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        visualDensity: VisualDensity.compact,
                      ),
                      onPressed: _ratingInProgress ? null : () => _onRated(s),
                      child: Text('$s★', style: const TextStyle(fontSize: 14)),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ] else if (mode != FlashcardMode.audioToEn)
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text(
              'Нажмите на карточку, чтобы открыть ответ',
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.black54),
            ),
          ),
      ],
    );
  }

  IconData _modeIcon(FlashcardMode mode) {
    switch (mode) {
      case FlashcardMode.enToRu:
        return Icons.translate_rounded;
      case FlashcardMode.ruToEn:
        return Icons.language_rounded;
      case FlashcardMode.audioToRu:
        return Icons.hearing_rounded;
      case FlashcardMode.audioToEn:
        return Icons.spellcheck_rounded;
    }
  }

  Widget _questionBody(
    DictionaryEntry entry,
    FlashcardMode mode,
    List<String> meanings,
  ) {
    switch (mode) {
      case FlashcardMode.enToRu:
        return Text(
          entry.english,
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w600),
        );
      case FlashcardMode.ruToEn:
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: meanings
              .map((m) => Padding(
                    padding: const EdgeInsets.symmetric(vertical: 3),
                    child: Text(m, textAlign: TextAlign.center,
                        style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w500)),
                  ))
              .toList(),
        );
      case FlashcardMode.audioToRu:
        return const Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.hearing, size: 48, color: Colors.blueGrey),
            SizedBox(height: 12),
            Text('Слушайте и вспомните значение'),
          ],
        );
      case FlashcardMode.audioToEn:
        return const Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.hearing, size: 48, color: Colors.blueGrey),
            SizedBox(height: 12),
            Text('Слушайте и введите написание'),
          ],
        );
    }
  }

}
