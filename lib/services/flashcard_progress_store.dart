/// Отдельное хранение прогресса и незавершённой сессии карточек.
library;

import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../models/flashcard_models.dart';
import 'atomic_json_file.dart';
import 'dictionary_store.dart';
import 'dictionary_sync_service.dart';
import 'flashcard_scheduler.dart';

class FlashcardProgressStore {
  FlashcardProgressStore._();
  static final FlashcardProgressStore instance = FlashcardProgressStore._();

  static const _format = 'aba-english-flashcard-progress';
  static const _version = 2;

  final Map<String, FlashcardExerciseProgress> _byKey = {};
  bool _loaded = false;
  Map<String, dynamic>? _session;
  /// Метка изменения сессии (для LWW при sync).
  DateTime? _sessionUpdatedAt;

  Map<String, FlashcardExerciseProgress> get all => Map.unmodifiable(_byKey);
  Map<String, dynamic>? get savedSession =>
      _session == null ? null : Map<String, dynamic>.from(_session!);
  bool get hasSavedSession => _session != null;
  DateTime? get sessionUpdatedAt => _sessionUpdatedAt;

  FlashcardExerciseProgress? get(String wordId, FlashcardMode mode) =>
      _byKey[_key(wordId, mode)];

  FlashcardExerciseProgress ensure(String wordId, FlashcardMode mode) {
    final key = _key(wordId, mode);
    return _byKey.putIfAbsent(
      key,
      () => FlashcardExerciseProgress.fresh(wordId, mode),
    );
  }

  static String _key(String wordId, FlashcardMode mode) =>
      '$wordId:${mode.id}';

  Future<File> get _file async => File(
        '${(await getApplicationSupportDirectory()).path}'
        '${Platform.pathSeparator}flashcard_progress.json',
      );

  Future<void> load() async {
    if (_loaded) return;
    final file = await _file;
    final rawText = await AtomicJsonFile.read(file);
    if (rawText != null) {
      final decoded = jsonDecode(rawText);
      if (decoded is! Map || decoded['exercises'] is! List) {
        throw const FormatException('Некорректный файл прогресса карточек');
      }
      _byKey.clear();
      for (final raw in decoded['exercises'] as List) {
        if (raw is! Map) continue;
        final progress = FlashcardExerciseProgress.fromJson(
          Map<String, dynamic>.from(raw),
        );
        if (progress.wordId.isEmpty) continue;

        if (progress.hasBeenReviewed && progress.nextDueAt == null) {
          final base = progress.lastReviewAt ?? DateTime.now();
          progress.nextDueAt =
              base.add(FlashcardLadder.intervalOf(progress.step));
        }
        progress.requiredStudyMs = 0;
        progress.accumulatedStudyMs = 0;
        progress.studyTickStartedAt = null;
        _byKey[progress.key] = progress;
      }
      final rawSession = decoded['session'];
      if (rawSession is Map) {
        _session = Map<String, dynamic>.from(rawSession);
      }
      _sessionUpdatedAt =
          DateTime.tryParse('${decoded['sessionUpdatedAt'] ?? ''}');
      await AtomicJsonFile.accept(file);
      if ((decoded['version'] as num?)?.toInt() != _version) {
        await save();
      }
    }
    await _migrateLadderInsertHourStepsOnce();
    _loaded = true;
  }

  Future<File> get _ladderHoursMigrationFlag async => File(
        '${(await getApplicationSupportDirectory()).path}'
        '${Platform.pathSeparator}flashcard_ladder_hours_v1.done',
      );

  /// Старая лестница: 10м,1д,3д… → новая: 10м,1ч,6ч,1д,3д…
  /// Сдвигаем step >= 1 на +2, чтобы прежние «1 день+» остались на тех же интервалах.
  Future<void> _migrateLadderInsertHourStepsOnce() async {
    final flag = await _ladderHoursMigrationFlag;
    if (await flag.exists()) return;
    var changed = false;
    for (final p in _byKey.values) {
      if (p.step >= 1) {
        p.step = (p.step + 2).clamp(0, FlashcardLadder.maxStep).toInt();
        changed = true;
      }
      // История stepBefore/stepAfter не трогаем — это прошлые факты.
    }
    await flag.writeAsString('1');
    if (changed) await save();
  }

  Future<void> reloadFromDisk() async {
    _loaded = false;
    _byKey.clear();
    _session = null;
    _sessionUpdatedAt = null;
    await load();
  }

  /// Полная замена прогресса (смена аккаунта).
  Future<void> replaceAll({
    required List<FlashcardExerciseProgress> exercises,
    Map<String, dynamic>? session,
    DateTime? sessionUpdatedAt,
  }) async {
    await load();
    _byKey
      ..clear()
      ..addEntries(exercises.where((e) => e.wordId.isNotEmpty).map(
            (e) => MapEntry(e.key, e),
          ));
    _session = session == null ? null : Map<String, dynamic>.from(session);
    _sessionUpdatedAt = sessionUpdatedAt;
    await save();
  }


  /// Последняя активность по карточкам (оценка или сохранённая сессия).
  DateTime? get lastActivityAt {
    DateTime? latest = _sessionUpdatedAt;
    for (final p in _byKey.values) {
      final at = p.lastReviewAt;
      if (at == null) continue;
      if (latest == null || at.isAfter(latest)) latest = at;
    }
    return latest;
  }

  /// Сколько упражнений уже просрочено к [now].
  int countOverdue({DateTime? now}) {
    final at = now ?? DateTime.now();
    var n = 0;
    for (final p in _byKey.values) {
      if (!p.hasBeenReviewed) continue;
      if (FlashcardScheduler.isDue(p, now: at)) n++;
    }
    return n;
  }


  /// Ближайшие окна повторения: список (время, число упражнений), по возрастанию срока.
  /// Сроки ближе 30 минут склеиваются в одно окно (берётся самый ранний срок в группе).
  List<({DateTime at, int count})> upcomingSchedule({DateTime? now, int limit = 6}) {
    final at = now ?? DateTime.now();
    final dues = <DateTime>[];
    for (final p in _byKey.values) {
      if (!p.hasBeenReviewed) continue;
      final due = p.nextDueAt;
      if (due == null) continue;
      if (!due.isAfter(at)) continue;
      dues.add(due);
    }
    dues.sort();

    const mergeWindow = Duration(minutes: 30);
    final out = <({DateTime at, int count})>[];
    DateTime? clusterStart;
    var clusterCount = 0;

    void flush() {
      if (clusterStart == null || clusterCount <= 0) return;
      out.add((at: clusterStart!, count: clusterCount));
      clusterStart = null;
      clusterCount = 0;
    }

    for (final due in dues) {
      if (clusterStart == null) {
        clusterStart = due;
        clusterCount = 1;
        continue;
      }
      // Если следующий срок не дальше 30 мин от начала текущего окна — в ту же группу.
      if (!due.difference(clusterStart!).isNegative &&
          due.difference(clusterStart!) <= mergeWindow) {
        clusterCount++;
      } else {
        flush();
        if (out.length >= limit) break;
        clusterStart = due;
        clusterCount = 1;
      }
    }
    if (out.length < limit) flush();
    return out;
  }

  /// Самый ранний будущий срок (null если всё due или пусто).
  DateTime? get nextFutureDueAt {
    final items = upcomingSchedule(limit: 1);
    return items.isEmpty ? null : items.first.at;
  }

  /// Сдвигает все сроки nextDueAt вперёд на [gap], как будто перерыв был паузой.
  /// Ступени и история не трогаются — только календарные даты повторения.
  Future<int> shiftScheduleBy(Duration gap) async {
    await load();
    if (gap.inMinutes <= 0) return 0;
    var n = 0;
    for (final p in _byKey.values) {
      if (p.nextDueAt != null) {
        p.nextDueAt = p.nextDueAt!.add(gap);
        n++;
      }
    }
    if (n > 0) await save();
    return n;
  }

  Future<void> clearAllLocal() async {
    _byKey.clear();
    _session = null;
    _sessionUpdatedAt = null;
    _loaded = true;
    await save();
  }

  Future<void> save() async {
    final file = await _file;
    await AtomicJsonFile.write(file, {
      'format': _format,
      'version': _version,
      'exercises': _byKey.values.map((e) => e.toJson()).toList(),
      if (_session != null) 'session': _session,
      if (_sessionUpdatedAt != null)
        'sessionUpdatedAt': _sessionUpdatedAt!.toUtc().toIso8601String(),
    });
  }

  Future<void> syncWithDictionary(DictionaryStore dictionary) async {
    await load();
    await dictionary.load();
    var changed = false;
    final liveIds = <String>{};
    final resetArchivedIds = await dictionary.pendingArchivedMigrationIds();

    for (final entry in dictionary.entries) {
      liveIds.add(entry.id);
      if (resetArchivedIds.contains(entry.id)) {
        final prefix = '${entry.id}:';
        final keys = _byKey.keys.where((k) => k.startsWith(prefix)).toList();
        for (final k in keys) {
          _byKey.remove(k);
          changed = true;
        }
        for (final mode in FlashcardMode.values) {
          _byKey[_key(entry.id, mode)] =
              FlashcardExerciseProgress.fresh(entry.id, mode);
          changed = true;
        }
        continue;
      }
      for (final mode in FlashcardMode.values) {
        final key = _key(entry.id, mode);
        if (!_byKey.containsKey(key)) {
          _byKey[key] = FlashcardExerciseProgress.fresh(entry.id, mode);
          changed = true;
        }
      }
    }

    final orphan = _byKey.keys
        .where((k) => !liveIds.contains(k.split(':').first))
        .toList();
    for (final k in orphan) {
      _byKey.remove(k);
      changed = true;
    }
    // Сохраняем согласованность незавершённой сессии с текущим словарём.
    // Удалённые слова и слова, возвращённые из архива с обнулением прогресса,
    // не должны оставаться в старой очереди карточек.
    var sessionChanged = false;
    final session = _session;
    if (session != null && session['items'] is List) {
      final invalidSessionIds = <String>{...resetArchivedIds};
      final validSessionIds = liveIds.difference(invalidSessionIds);
      final rawItems = session['items'] as List;
      final oldIndex = ((session['index'] as num?)?.toInt() ?? 0)
          .clamp(0, rawItems.length)
          .toInt();
      final keptItems = <dynamic>[];
      var keptBeforeIndex = 0;
      for (var i = 0; i < rawItems.length; i++) {
        final raw = rawItems[i];
        if (raw is! Map) continue;
        final wordId = '${raw['wordId'] ?? ''}';
        if (wordId.isEmpty || !validSessionIds.contains(wordId)) continue;
        keptItems.add(Map<String, dynamic>.from(raw));
        if (i < oldIndex) keptBeforeIndex++;
      }

      final selected = <String>[];
      final rawSelected = session['selectedWordIds'];
      if (rawSelected is List) {
        for (final value in rawSelected) {
          final id = '$value';
          if (validSessionIds.contains(id) && !selected.contains(id)) {
            selected.add(id);
          }
        }
      }
      if (selected.isEmpty) {
        selected.addAll(keptItems
            .map((item) => '${(item as Map)['wordId']}')
            .toSet());
      }

      final updatedSession = Map<String, dynamic>.from(session)
        ..['items'] = keptItems
        ..['index'] = keptBeforeIndex
        ..['selectedWordIds'] = selected;
      final lastWordId = '${updatedSession['lastWordId'] ?? ''}';
      if (lastWordId.isNotEmpty && !validSessionIds.contains(lastWordId)) {
        updatedSession['lastWordId'] = null;
      }

      // Если после фильтрации не осталось незавершённых карточек,
      // сессия считается завершённой и её очистка синхронизируется.
      if (keptItems.length <= keptBeforeIndex) {
        _session = null;
      } else {
        _session = updatedSession;
      }
      sessionChanged = jsonEncode(_session) != jsonEncode(session);
      if (sessionChanged) {
        _sessionUpdatedAt = DateTime.now().toUtc();
        changed = true;
      }
    }

    if (changed) await save();
    if (resetArchivedIds.isNotEmpty) {
      await dictionary.completeArchivedMigration();
    }
    if (sessionChanged) {
      DictionarySyncService.instance.scheduleSync();
    }
  }

  Future<void> recordRatingAndSession({
    required String wordId,
    required FlashcardMode mode,
    required int stars,
    required Map<String, dynamic> Function() updateSessionAfterRating,
  }) async {
    final progress = ensure(wordId, mode);
    FlashcardScheduler.applyRating(progress, stars: stars);
    _session = Map<String, dynamic>.from(updateSessionAfterRating());
    _sessionUpdatedAt = DateTime.now().toUtc();
    await save();
    DictionarySyncService.instance.scheduleSync();
  }

  Future<void> saveSession(Map<String, dynamic> session) async {
    _session = Map<String, dynamic>.from(session);
    _sessionUpdatedAt = DateTime.now().toUtc();
    await save();
    DictionarySyncService.instance.scheduleSync();
  }

  void restoreInMemoryAfterSaveFailure({
    required Map<String, dynamic> progressJson,
    required Map<String, dynamic> sessionJson,
    required DateTime? sessionUpdatedAt,
  }) {
    final restored = FlashcardExerciseProgress.fromJson(progressJson);
    _byKey[restored.key] = restored;
    _session = Map<String, dynamic>.from(sessionJson);
    _sessionUpdatedAt = sessionUpdatedAt;
  }

  Future<void> clearSession() async {
    _session = null;
    _sessionUpdatedAt = DateTime.now().toUtc();
    await save();
    DictionarySyncService.instance.scheduleSync();
  }

  bool isWordActive(String wordId) {
    for (final mode in FlashcardMode.values) {
      final progress = _byKey[_key(wordId, mode)];
      if (progress == null || !progress.hasBeenReviewed) return true;
      if (FlashcardLadder.isActiveInterval(progress.step)) return true;
    }
    return false;
  }

  bool isWordArchive(String wordId) => !isWordActive(wordId);

  List<FlashcardExerciseProgress> exercisesForWord(String wordId) => [
        for (final mode in FlashcardMode.values) ensure(wordId, mode),
      ];

  Map<String, dynamic> exportSyncPayload({required String deviceId}) {
    return {
      'format': 'aba-english-flashcard-progress-sync',
      'version': 2,
      'updatedAt': DateTime.now().toUtc().toIso8601String(),
      'deviceId': deviceId,
      'exercises': _byKey.values.map((e) => e.toJson()).toList(),
      // session всегда: null = очищена; sessionUpdatedAt решает LWW
      'session': _session,
      'sessionUpdatedAt':
          (_sessionUpdatedAt ?? DateTime.fromMillisecondsSinceEpoch(0))
              .toUtc()
              .toIso8601String(),
      'sessionCleared': _session == null,
    };
  }

  static DateTime? _reviewTime(FlashcardExerciseProgress p) => p.lastReviewAt;

  /// Слияние учитывает последний ответ (в том числе снижение ступени
  /// после низкой оценки) и независимо объединяет историю с двух устройств.
  Future<void> applySyncedExercises(
    List<FlashcardExerciseProgress> incoming, {
    Map<String, dynamic>? remoteSession,
    DateTime? remoteSessionUpdatedAt,
  }) async {
    await load();
    var changed = false;

    for (final remote in incoming) {
      if (remote.wordId.isEmpty) continue;
      final key = remote.key;
      final local = _byKey[key];
      if (local == null) {
        _byKey[key] = remote;
        changed = true;
        continue;
      }

      final merged = _mergeExercise(local, remote);
      if (merged != null) {
        _byKey[key] = merged;
        changed = true;
      }
    }

    // Сессия: LWW по sessionUpdatedAt (включая явную очистку session=null)
    final localTs = _sessionUpdatedAt ?? DateTime.fromMillisecondsSinceEpoch(0);
    final remoteTs =
        remoteSessionUpdatedAt ?? DateTime.fromMillisecondsSinceEpoch(0);
    if (remoteTs.isAfter(localTs)) {
      if (remoteSession == null) {
        _session = null; // удалённая/очищенная сессия с другого устройства
      } else {
        _session = Map<String, dynamic>.from(remoteSession);
      }
      _sessionUpdatedAt = remoteTs;
      changed = true;
    }

    if (changed) await save();
  }

  /// Сливает состояние по последнему ответу, а историю — независимо от
  /// того, какая сторона победила по времени. При равных метаданных выбор
  /// снимка детерминированный, чтобы устройства не перезаписывали друг друга.
  FlashcardExerciseProgress? _mergeExercise(
    FlashcardExerciseProgress local,
    FlashcardExerciseProgress remote,
  ) {
    if (!local.hasBeenReviewed && !remote.hasBeenReviewed) return null;

    late final FlashcardExerciseProgress winner;
    if (local.hasBeenReviewed != remote.hasBeenReviewed) {
      winner = local.hasBeenReviewed ? local : remote;
    } else {
      final lt = _reviewTime(local);
      final rt = _reviewTime(remote);
      if (lt != null && (rt == null || lt.isAfter(rt))) {
        winner = local;
      } else if (rt != null && (lt == null || rt.isAfter(lt))) {
        winner = remote;
      } else if (local.reviewCount != remote.reviewCount) {
        winner = local.reviewCount > remote.reviewCount ? local : remote;
      } else {
        // Tie-breaker симметричен: результат не зависит от того,
        // какое устройство выступило локальным, а какое удалённым.
        winner = jsonEncode(local.toJson()).compareTo(
                    jsonEncode(remote.toJson())) >=
                0
            ? local
            : remote;
      }
    }

    final out = FlashcardExerciseProgress.fromJson(winner.toJson());
    out.history = _mergeHistory(local.history, remote.history);
    final maxReviewCount = local.reviewCount > remote.reviewCount
        ? local.reviewCount
        : remote.reviewCount;
    out.reviewCount = [maxReviewCount, out.history.length].reduce(
      (a, b) => a > b ? a : b,
    );

    if (jsonEncode(out.toJson()) == jsonEncode(local.toJson())) return null;
    return out;
  }

  static List<FlashcardReviewEvent> _mergeHistory(
    List<FlashcardReviewEvent> a,
    List<FlashcardReviewEvent> b,
  ) {
    final all = [...a, ...b];
    all.sort((x, y) => x.at.compareTo(y.at));
    // Уникальность события: время, оценка и обе ступени перехода.
    final seen = <String>{};
    final out = <FlashcardReviewEvent>[];
    for (final e in all) {
      final k = '${e.at.toIso8601String()}|${e.stars}|${e.stepBefore}|${e.stepAfter}';
      if (seen.add(k)) out.add(e);
    }
    if (out.length > 50) return out.sublist(out.length - 50);
    return out;
  }
}
