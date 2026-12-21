/// Чистая календарная логика ступеней и интервалов по оценке 1–5★.
library;

import '../models/flashcard_models.dart';

class FlashcardScheduler {
  FlashcardScheduler._();

  static int nextStep({required int currentStep, required int stars}) {
    final step = currentStep.clamp(0, FlashcardLadder.maxStep).toInt();
    final s = stars.clamp(1, 5).toInt();
    if (s == 1) return 0;
    if (s == 2 || s == 3) return 1;
    if (s == 4) return step;
    if (step >= FlashcardLadder.maxStep) return FlashcardLadder.maxStep;
    return step + 1;
  }

  /// Срок всегда считается от фактического момента оценки.
  ///
  /// Первое знакомство с упражнением (ещё не было hasBeenReviewed):
  /// даже при 2–5★ следующий срок — ступень 0 (10 минут), чтобы
  /// короткое закрепление не перескакивалось сразу на 1 час.
  static void applyRating(
    FlashcardExerciseProgress progress, {
    required int stars,
    DateTime? now,
  }) {
    final at = now ?? DateTime.now();
    final before = progress.step.clamp(0, FlashcardLadder.maxStep).toInt();
    final rating = stars.clamp(1, 5).toInt();
    final bool firstMeeting = !progress.hasBeenReviewed;

    final int after;
    if (firstMeeting) {
      // Любая оценка при первом показе → 10 минут (ступень 0).
      after = 0;
    } else {
      after = nextStep(currentStep: before, stars: rating);
    }
    final interval = FlashcardLadder.intervalOf(after);

    progress.history = [
      ...progress.history,
      FlashcardReviewEvent(
        at: at,
        stars: rating,
        stepBefore: before,
        stepAfter: after,
      ),
    ];
    progress.step = after;
    progress.lastReviewAt = at;
    progress.lastStars = rating;
    progress.reviewCount += 1;
    progress.hasBeenReviewed = true;

    progress.nextDueAt = at.add(interval);
    progress.requiredStudyMs = 0;
    progress.accumulatedStudyMs = 0;
    progress.studyTickStartedAt = null;
  }

  static bool isDue(FlashcardExerciseProgress progress, {DateTime? now}) {
    if (!progress.hasBeenReviewed) return true;
    final dueAt = progress.nextDueAt;
    if (dueAt == null) return true;
    return !dueAt.isAfter(now ?? DateTime.now());
  }
}
