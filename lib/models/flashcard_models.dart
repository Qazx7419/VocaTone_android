/// Модели интервальных карточек ABA English.
library;

/// Четыре независимых режима на одно словарное слово.
enum FlashcardMode {
  enToRu, // 1. EN → RU
  ruToEn, // 2. RU → EN
  audioToRu, // 3. Аудио → RU
  audioToEn, // 4. Аудио → написание (ввод)
}

extension FlashcardModeX on FlashcardMode {
  int get id {
    switch (this) {
      case FlashcardMode.enToRu:
        return 1;
      case FlashcardMode.ruToEn:
        return 2;
      case FlashcardMode.audioToRu:
        return 3;
      case FlashcardMode.audioToEn:
        return 4;
    }
  }

  static FlashcardMode fromId(int id) {
    switch (id) {
      case 1:
        return FlashcardMode.enToRu;
      case 2:
        return FlashcardMode.ruToEn;
      case 3:
        return FlashcardMode.audioToRu;
      case 4:
        return FlashcardMode.audioToEn;
      default:
        return FlashcardMode.enToRu;
    }
  }

  String get label {
    switch (this) {
      case FlashcardMode.enToRu:
        return 'EN → RU';
      case FlashcardMode.ruToEn:
        return 'RU → EN';
      case FlashcardMode.audioToRu:
        return 'Аудио → RU';
      case FlashcardMode.audioToEn:
        return 'Аудио → написание';
    }
  }

  bool get needsAudio =>
      this == FlashcardMode.audioToRu || this == FlashcardMode.audioToEn;
}

/// Ступень лестницы 0..9.
class FlashcardLadder {
  FlashcardLadder._();

  /// Индексы:
  /// 0=10м, 1=1ч, 2=6ч, 3=1д, 4=3д, 5=7д, 6=14д, 7=30д, 8=60д, 9=90д, 10=120д, 11=180д
  static const int maxStep = 11;

  static const List<Duration> intervals = [
    Duration(minutes: 10),
    Duration(hours: 1),
    Duration(hours: 6),
    Duration(days: 1),
    Duration(days: 3),
    Duration(days: 7),
    Duration(days: 14),
    Duration(days: 30),
    Duration(days: 60),
    Duration(days: 90),
    Duration(days: 120),
    Duration(days: 180),
  ];

  static Duration intervalOf(int step) {
    final s = step.clamp(0, maxStep).toInt();
    return intervals[s];
  }

  /// Все ступени используют календарное время.
  static bool isStudyTimeStep(int step) => false;

  static bool isCalendarStep(int step) => true;

  /// Порог «активное слово»: интервал ≤ 30 дней (step <= 7 в новой лестнице).
  static bool isActiveInterval(int step) => step.clamp(0, maxStep).toInt() <= 7;

  static String stepLabel(int step) {
    switch (step.clamp(0, maxStep).toInt()) {
      case 0:
        return '10 мин';
      case 1:
        return '1 ч';
      case 2:
        return '6 ч';
      case 3:
        return '1 дн';
      case 4:
        return '3 дн';
      case 5:
        return '7 дн';
      case 6:
        return '14 дн';
      case 7:
        return '30 дн';
      case 8:
        return '60 дн';
      case 9:
        return '90 дн';
      case 10:
        return '120 дн';
      default:
        return '180 дн';
    }
  }
}

/// Одна запись истории оценки.
class FlashcardReviewEvent {
  FlashcardReviewEvent({
    required this.at,
    required this.stars,
    required this.stepBefore,
    required this.stepAfter,
  });

  final DateTime at;
  final int stars; // 1..5
  final int stepBefore;
  final int stepAfter;

  Map<String, dynamic> toJson() => {
        'at': at.toIso8601String(),
        'stars': stars,
        'stepBefore': stepBefore,
        'stepAfter': stepAfter,
      };

  factory FlashcardReviewEvent.fromJson(Map<String, dynamic> j) =>
      FlashcardReviewEvent(
        at: DateTime.tryParse('${j['at'] ?? ''}') ?? DateTime.now(),
        stars: (j['stars'] as num?)?.toInt().clamp(1, 5).toInt() ?? 1,
        stepBefore: (j['stepBefore'] as num?)?.toInt() ?? 0,
        stepAfter: (j['stepAfter'] as num?)?.toInt() ?? 0,
      );
}

/// Прогресс одного упражнения (слово + режим).
class FlashcardExerciseProgress {
  FlashcardExerciseProgress({
    required this.wordId,
    required this.mode,
    this.step = 0,
    this.lastReviewAt,
    this.lastStars,
    this.reviewCount = 0,
    this.history = const [],
    // календарь
    this.nextDueAt,
    // учебное время
    this.requiredStudyMs = 0,
    this.accumulatedStudyMs = 0,
    this.studyTickStartedAt,
    this.hasBeenReviewed = false,
  });

  final String wordId;
  final FlashcardMode mode;

  int step;
  DateTime? lastReviewAt;
  int? lastStars;
  int reviewCount;
  List<FlashcardReviewEvent> history;

  /// Календарный срок следующего повторения (для всех ступеней).
  DateTime? nextDueAt;

  /// Устаревшие поля учебного таймера из ранней версии Grok.
  /// Сохраняются в модели только для чтения старого JSON; новая логика
  /// использует исключительно nextDueAt и календарное время.
  int requiredStudyMs;
  int accumulatedStudyMs;
  DateTime? studyTickStartedAt;

  /// Была ли хотя бы одна оценка (иначе — «новое», доступно сразу).
  bool hasBeenReviewed;

  String get key => '$wordId:${mode.id}';

  bool get usesStudyTime => false;

  bool get usesCalendar => hasBeenReviewed;

  Map<String, dynamic> toJson() => {
        'wordId': wordId,
        'mode': mode.id,
        'step': step,
        'lastReviewAt': lastReviewAt?.toIso8601String(),
        'lastStars': lastStars,
        'reviewCount': reviewCount,
        'history': history.map((e) => e.toJson()).toList(),
        'nextDueAt': nextDueAt?.toIso8601String(),
        'requiredStudyMs': requiredStudyMs,
        'accumulatedStudyMs': accumulatedStudyMs,
        'studyTickStartedAt': studyTickStartedAt?.toIso8601String(),
        'hasBeenReviewed': hasBeenReviewed,
      };

  factory FlashcardExerciseProgress.fromJson(Map<String, dynamic> j) {
    final hist = <FlashcardReviewEvent>[];
    final raw = j['history'];
    if (raw is List) {
      for (final e in raw) {
        if (e is Map) {
          hist.add(FlashcardReviewEvent.fromJson(Map<String, dynamic>.from(e)));
        }
      }
    }
    return FlashcardExerciseProgress(
      wordId: '${j['wordId'] ?? ''}',
      mode: FlashcardModeX.fromId((j['mode'] as num?)?.toInt() ?? 1),
      step: (j['step'] as num?)?.toInt() ?? 0,
      lastReviewAt: DateTime.tryParse('${j['lastReviewAt'] ?? ''}'),
      lastStars: (j['lastStars'] as num?)?.toInt(),
      reviewCount: (j['reviewCount'] as num?)?.toInt() ?? 0,
      history: hist,
      nextDueAt: DateTime.tryParse('${j['nextDueAt'] ?? ''}'),
      requiredStudyMs: (j['requiredStudyMs'] as num?)?.toInt() ?? 0,
      accumulatedStudyMs: (j['accumulatedStudyMs'] as num?)?.toInt() ?? 0,
      studyTickStartedAt: DateTime.tryParse('${j['studyTickStartedAt'] ?? ''}'),
      hasBeenReviewed: j['hasBeenReviewed'] == true,
    );
  }

  static FlashcardExerciseProgress fresh(String wordId, FlashcardMode mode) =>
      FlashcardExerciseProgress(wordId: wordId, mode: mode);
}

/// Упражнение в очереди: ссылка на слово + режим.
class FlashcardQueueItem {
  FlashcardQueueItem({required this.wordId, required this.mode});
  final String wordId;
  final FlashcardMode mode;
  String get key => '$wordId:${mode.id}';

  Map<String, dynamic> toJson() => {'wordId': wordId, 'mode': mode.id};

  factory FlashcardQueueItem.fromJson(Map<String, dynamic> json) =>
      FlashcardQueueItem(
        wordId: '${json['wordId'] ?? ''}',
        mode: FlashcardModeX.fromId((json['mode'] as num?)?.toInt() ?? 1),
      );
}
