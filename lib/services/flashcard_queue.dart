/// Выбор до заданного числа уникальных слов и контролируемое перемешивание.
library;

import 'dart:math';

import '../models/flashcard_models.dart';
import '../services/flashcard_scheduler.dart';

class FlashcardQueue {
  FlashcardQueue({Random? random}) : _random = random ?? Random();

  final Random _random;
  final List<FlashcardQueueItem> _items = [];
  final Set<String> _selectedWordIds = {};
  int _index = 0;
  String? _lastWordId;

  List<FlashcardQueueItem> get items => List.unmodifiable(_items);
  Set<String> get selectedWordIds => Set.unmodifiable(_selectedWordIds);
  int get currentIndex => _index;
  int get remaining => (_items.length - _index).clamp(0, _items.length).toInt();
  int get wordCount => _selectedWordIds.length;
  bool get isEmpty => remaining <= 0;
  FlashcardQueueItem? get current =>
      (_index >= 0 && _index < _items.length) ? _items[_index] : null;

  void clear() {
    _items.clear();
    _selectedWordIds.clear();
    _index = 0;
    _lastWordId = null;
  }

  /// Выбирает максимум [maxWords] слов. Для каждого выбранного слова
  /// включает ВСЕ упражнения, готовые к повторению на момент построения.
  /// Старейшие сроки/дольше ожидающие новые слова получают приоритет.
  void rebuild(
    Iterable<FlashcardExerciseProgress> all, {
    required Map<String, DateTime> wordCreatedAt,
    required int maxWords,
    DateTime? now,
  }) {
    clear();
    final at = now ?? DateTime.now();
    final dueByWord = <String, List<FlashcardExerciseProgress>>{};
    for (final progress in all) {
      if (!FlashcardScheduler.isDue(progress, now: at)) continue;
      dueByWord.putIfAbsent(progress.wordId, () => []).add(progress);
    }

    final candidates = dueByWord.entries.map((entry) {
      DateTime oldestWaiting;
      final reviewedDue = entry.value
          .where((p) => p.hasBeenReviewed)
          .map((p) => p.nextDueAt ?? p.lastReviewAt ?? at)
          .toList();
      if (reviewedDue.isNotEmpty) {
        reviewedDue.sort((a, b) => a.compareTo(b));
        oldestWaiting = reviewedDue.first;
      } else {
        oldestWaiting = wordCreatedAt[entry.key] ?? at;
      }
      return _WordCandidate(
        entry.key,
        entry.value,
        oldestWaiting,
        entry.value.any((p) => p.hasBeenReviewed),
      );
    }).toList();

    // Случайный порядок только при одинаковом времени ожидания.
    candidates.shuffle(_random);
    candidates.sort((a, b) => a.oldestWaiting.compareTo(b.oldestWaiting));

    final limit = maxWords.clamp(1, 1000).toInt();
    final newWords = candidates.where((c) => !c.hasReviewedDue).toList();
    final previouslyReviewed = candidates.where((c) => c.hasReviewedDue).toList();
    final selected = <_WordCandidate>[];

    // Не даём новым словам бесконечно вытесняться повторениями:
    // если есть и новые, и повторные слова, резервируем одно место для
    // самого давно ожидающего нового слова. Остальные места — по старшинству due.
    if (newWords.isNotEmpty && previouslyReviewed.isNotEmpty && limit > 0) {
      selected.add(newWords.removeAt(0));
    }
    selected.addAll(previouslyReviewed.take(limit - selected.length));
    if (selected.length < limit) {
      selected.addAll(newWords.take(limit - selected.length));
    }
    selected.sort((a, b) => a.oldestWaiting.compareTo(b.oldestWaiting));
    for (final candidate in selected) {
      _selectedWordIds.add(candidate.wordId);
    }

    final perWord = <String, List<FlashcardQueueItem>>{};
    for (final candidate in selected) {
      final modes = candidate.exercises.toList()..shuffle(_random);
      perWord[candidate.wordId] = modes
          .map((p) => FlashcardQueueItem(wordId: p.wordId, mode: p.mode))
          .toList();
    }
    _interleave(perWord);
  }

  void _interleave(Map<String, List<FlashcardQueueItem>> perWord) {
    while (perWord.isNotEmpty) {
      final available = perWord.keys.toList()..shuffle(_random);
      if (available.length > 1 && _lastWordId != null) {
        available.remove(_lastWordId);
        available.add(_lastWordId!);
        available.removeWhere((id) => !perWord.containsKey(id));
      }
      final selectedWord = available.first;
      final list = perWord[selectedWord]!;
      final item = list.removeAt(0);
      _items.add(item);
      _lastWordId = item.wordId;
      if (list.isEmpty) perWord.remove(selectedWord);
    }
    _index = 0;
  }

  /// Если срок наступил во время сессии, добавляет упражнение выбранного
  /// слова в конец очереди. Новые слова сверх лимита ждут следующей сессии.
  void appendNewlyDueForSelectedWords(
    Iterable<FlashcardExerciseProgress> all, {
    DateTime? now,
  }) {
    final at = now ?? DateTime.now();
    final pendingKeys = _items.skip(_index).map((e) => e.key).toSet();
    final additions = all.where((p) =>
        _selectedWordIds.contains(p.wordId) &&
        FlashcardScheduler.isDue(p, now: at) &&
        !pendingKeys.contains(p.key)).toList();
    additions.shuffle(_random);
    for (final p in additions) {
      // Не ставим то же слово сразу следом, если есть другие варианты.
      final item = FlashcardQueueItem(wordId: p.wordId, mode: p.mode);
      if (_items.length > _index && _items.last.wordId == item.wordId) {
        final insertAt = _items.length > _index + 1 ? _items.length - 1 : _items.length;
        _items.insert(insertAt, item);
      } else {
        _items.add(item);
      }
    }
  }

  void markCurrentDone() {
    if (_index < _items.length) {
      _lastWordId = _items[_index].wordId;
      _index++;
    }
  }

  Map<String, dynamic> toJson() => {
        'items': _items.map((e) => e.toJson()).toList(),
        'index': _index,
        'selectedWordIds': _selectedWordIds.toList(),
        'lastWordId': _lastWordId,
      };

  void restore(Map<String, dynamic> json, {Set<String>? validWordIds}) {
    clear();
    final rawItems = json['items'];
    if (rawItems is List) {
      for (final raw in rawItems) {
        if (raw is! Map) continue;
        final item = FlashcardQueueItem.fromJson(Map<String, dynamic>.from(raw));
        if (item.wordId.isEmpty ||
            (validWordIds != null && !validWordIds.contains(item.wordId))) {
          continue;
        }
        _items.add(item);
      }
    }
    final rawSelected = json['selectedWordIds'];
    if (rawSelected is List) {
      _selectedWordIds.addAll(rawSelected.map((e) => '$e').where((id) =>
          id.isNotEmpty && (validWordIds == null || validWordIds.contains(id))));
    }
    if (_selectedWordIds.isEmpty) {
      _selectedWordIds.addAll(_items.map((e) => e.wordId));
    }
    _index = ((json['index'] as num?)?.toInt() ?? 0).clamp(0, _items.length).toInt();
    _lastWordId = json['lastWordId']?.toString();
  }
}

class _WordCandidate {
  _WordCandidate(
    this.wordId,
    this.exercises,
    this.oldestWaiting,
    this.hasReviewedDue,
  );
  final String wordId;
  final List<FlashcardExerciseProgress> exercises;
  final DateTime oldestWaiting;
  final bool hasReviewedDue;
}
