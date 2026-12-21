/// Гибридный учёт учебного / календарного времени.
///
/// Учебное (10м, 3д, 7д, 14д): тикает только пока открыт экран карточек.
/// Календарное (1д, 30…180д): wall-clock от момента оценки.
library;

import '../models/flashcard_models.dart';

class FlashcardClock {
  DateTime? _sessionStartedAt;
  bool _running = false;

  bool get isRunning => _running;

  /// Экран карточек стал активен (foreground).
  void onSessionResumed({DateTime? now}) {
    final at = now ?? DateTime.now();
    _running = true;
    _sessionStartedAt = at;
  }

  /// Экран карточек закрыт / свёрнут — пауза учебных таймеров.
  /// Фиксирует накопленное время во все study-time упражнения.
  void onSessionPaused(
    Iterable<FlashcardExerciseProgress> exercises, {
    DateTime? now,
  }) {
    final at = now ?? DateTime.now();
    if (_running && _sessionStartedAt != null) {
      final delta = at.difference(_sessionStartedAt!).inMilliseconds;
      if (delta > 0) {
        for (final e in exercises) {
          if (!e.usesStudyTime) continue;
          if (e.accumulatedStudyMs >= e.requiredStudyMs) continue;
          e.accumulatedStudyMs =
              (e.accumulatedStudyMs + delta).clamp(0, e.requiredStudyMs);
        }
      }
    }
    _running = false;
    _sessionStartedAt = null;
    for (final e in exercises) {
      e.studyTickStartedAt = null;
    }
  }

  /// Периодический тик (раз в ~1 с), пока сессия карточек активна.
  void tick(
    Iterable<FlashcardExerciseProgress> exercises, {
    DateTime? now,
  }) {
    if (!_running) return;
    final at = now ?? DateTime.now();
    final started = _sessionStartedAt;
    if (started == null) {
      _sessionStartedAt = at;
      return;
    }
    final delta = at.difference(started).inMilliseconds;
    if (delta <= 0) return;
    _sessionStartedAt = at;
    for (final e in exercises) {
      if (!e.usesStudyTime) continue;
      if (e.accumulatedStudyMs >= e.requiredStudyMs) continue;
      e.accumulatedStudyMs =
          (e.accumulatedStudyMs + delta).clamp(0, e.requiredStudyMs);
    }
  }

  /// Доступно ли упражнение прямо сейчас.
  static bool isDue(FlashcardExerciseProgress p, {DateTime? now}) {
    final at = now ?? DateTime.now();
    if (!p.hasBeenReviewed) return true; // новое — сразу

    if (p.usesStudyTime) {
      return p.accumulatedStudyMs >= p.requiredStudyMs && p.requiredStudyMs > 0;
    }
    if (p.usesCalendar) {
      final due = p.nextDueAt;
      if (due == null) return true;
      return !due.isAfter(at);
    }
    return true;
  }
}
