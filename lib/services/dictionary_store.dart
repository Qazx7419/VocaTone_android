import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'dictionary_sync_service.dart';

import 'atomic_json_file.dart';

/// Пример употребления: EN + опциональный RU.
class DictionaryExample {
  DictionaryExample({required this.english, this.translation = ''});
  String english;
  String translation;

  Map<String, dynamic> toJson() => {
        'english': english,
        'translation': translation,
      };

  factory DictionaryExample.fromJson(Map<String, dynamic> j) =>
      DictionaryExample(
        english: '${j['english'] ?? ''}',
        translation: '${j['translation'] ?? ''}',
      );
}

class DictionaryEntry {
  DictionaryEntry({
    required this.id,
    required this.english,
    required this.createdAt,
    String? translation,
    List<String>? meanings,
    List<DictionaryExample>? examples,
    this.transcription = '',
    this.verbForms,
    this.verbFormsChecked = false,
    DateTime? updatedAt,
    Map<String, String>? fieldUpdatedAt,
    @Deprecated('Категория считается по интервалам карточек')
    this.archived = false,
  })  : meanings = List<String>.from(
          meanings ??
              ((translation != null && translation.trim().isNotEmpty)
                  ? [translation.trim()]
                  : <String>[]),
        ),
        examples = List<DictionaryExample>.from(examples ?? const []),
        updatedAt = updatedAt ?? createdAt,
        fieldUpdatedAt = Map<String, String>.from(fieldUpdatedAt ?? const {});

  final String id;
  String english;
  final DateTime createdAt;
  DateTime updatedAt;
  Map<String, String> fieldUpdatedAt;

  /// Основные русские значения (синонимы одного слова).
  List<String> meanings;

  /// Примеры употребления.
  List<DictionaryExample> examples;

  /// IPA/фонетическая транскрипция из онлайн-словаря.
  String transcription;

  /// Три формы только для распознанных неправильных глаголов.
  Map<String, String>? verbForms;
  bool verbFormsChecked;

  /// Устаревшее поле: после миграции не определяет вкладку.
  bool archived;

  /// Совместимость со старым кодом / clipboard / UI.
  String get translation => meanings.isEmpty ? '' : meanings.first;
  set translation(String v) {
    final t = v.trim();
    if (meanings.isEmpty) {
      if (t.isNotEmpty) meanings = [t];
    } else {
      meanings[0] = t;
    }
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'english': english,
        'translation': translation, // v1 совместимость
        'meanings': meanings,
        'examples': examples.map((e) => e.toJson()).toList(),
        'transcription': transcription,
        if (verbForms != null) 'verbForms': verbForms,
        'verbFormsChecked': verbFormsChecked,
        'createdAt': createdAt.toIso8601String(),
        'updatedAt': updatedAt.toIso8601String(),
        'fieldUpdatedAt': fieldUpdatedAt,
        // больше не пишем archive по старому смыслу
        'status': 'active',
      };

  factory DictionaryEntry.fromJson(Map<String, dynamic> j) {
    final meanings = <String>[];
    final rawMeanings = j['meanings'];
    if (rawMeanings is List) {
      for (final m in rawMeanings) {
        final s = '$m'.trim();
        if (s.isNotEmpty) meanings.add(s);
      }
    }
    final legacy = '${j['translation'] ?? ''}'.trim();
    if (meanings.isEmpty && legacy.isNotEmpty) meanings.add(legacy);

    final examples = <DictionaryExample>[];
    final rawEx = j['examples'];
    if (rawEx is List) {
      for (final e in rawEx) {
        if (e is Map) {
          examples.add(
            DictionaryExample.fromJson(Map<String, dynamic>.from(e)),
          );
        }
      }
    }

    return DictionaryEntry(
      id: '${j['id'] ?? DateTime.now().microsecondsSinceEpoch}',
      english: '${j['english'] ?? ''}',
      createdAt:
          DateTime.tryParse('${j['createdAt'] ?? ''}') ?? DateTime.now(),
      updatedAt: DateTime.tryParse('${j['updatedAt'] ?? ''}') ??
          DateTime.tryParse('${j['createdAt'] ?? ''}') ?? DateTime.now(),
      fieldUpdatedAt: j['fieldUpdatedAt'] is Map
          ? (j['fieldUpdatedAt'] as Map).map((k, v) => MapEntry('$k', '$v'))
          : <String, String>{},
      meanings: meanings,
      examples: examples,
      transcription: '${j['transcription'] ?? j['phonetic'] ?? ''}',
      verbForms: j['verbForms'] is Map
          ? (j['verbForms'] as Map).map(
              (key, value) => MapEntry(key.toString(), value.toString()),
            )
          : null,
      verbFormsChecked: j['verbFormsChecked'] == true,
      archived: j['status'] == 'archive' || j['archived'] == true,
    );
  }
}

// Частотные неправильные глаголы: формы показываются только если API пометил слово как verb.
const Map<String, Map<String, String>> _irregularVerbForms = {
  'be': {'V1': 'be', 'V2': 'was/were', 'V3': 'been'},
  'become': {'V1': 'become', 'V2': 'became', 'V3': 'become'},
  'begin': {'V1': 'begin', 'V2': 'began', 'V3': 'begun'},
  'break': {'V1': 'break', 'V2': 'broke', 'V3': 'broken'},
  'bring': {'V1': 'bring', 'V2': 'brought', 'V3': 'brought'},
  'build': {'V1': 'build', 'V2': 'built', 'V3': 'built'},
  'buy': {'V1': 'buy', 'V2': 'bought', 'V3': 'bought'},
  'catch': {'V1': 'catch', 'V2': 'caught', 'V3': 'caught'},
  'choose': {'V1': 'choose', 'V2': 'chose', 'V3': 'chosen'},
  'come': {'V1': 'come', 'V2': 'came', 'V3': 'come'},
  'cost': {'V1': 'cost', 'V2': 'cost', 'V3': 'cost'},
  'cut': {'V1': 'cut', 'V2': 'cut', 'V3': 'cut'},
  'do': {'V1': 'do', 'V2': 'did', 'V3': 'done'},
  'draw': {'V1': 'draw', 'V2': 'drew', 'V3': 'drawn'},
  'drink': {'V1': 'drink', 'V2': 'drank', 'V3': 'drunk'},
  'drive': {'V1': 'drive', 'V2': 'drove', 'V3': 'driven'},
  'eat': {'V1': 'eat', 'V2': 'ate', 'V3': 'eaten'},
  'fall': {'V1': 'fall', 'V2': 'fell', 'V3': 'fallen'},
  'feel': {'V1': 'feel', 'V2': 'felt', 'V3': 'felt'},
  'find': {'V1': 'find', 'V2': 'found', 'V3': 'found'},
  'fly': {'V1': 'fly', 'V2': 'flew', 'V3': 'flown'},
  'forget': {'V1': 'forget', 'V2': 'forgot', 'V3': 'forgotten'},
  'get': {'V1': 'get', 'V2': 'got', 'V3': 'got/gotten'},
  'give': {'V1': 'give', 'V2': 'gave', 'V3': 'given'},
  'go': {'V1': 'go', 'V2': 'went', 'V3': 'gone'},
  'grow': {'V1': 'grow', 'V2': 'grew', 'V3': 'grown'},
  'have': {'V1': 'have', 'V2': 'had', 'V3': 'had'},
  'hear': {'V1': 'hear', 'V2': 'heard', 'V3': 'heard'},
  'hold': {'V1': 'hold', 'V2': 'held', 'V3': 'held'},
  'keep': {'V1': 'keep', 'V2': 'kept', 'V3': 'kept'},
  'know': {'V1': 'know', 'V2': 'knew', 'V3': 'known'},
  'leave': {'V1': 'leave', 'V2': 'left', 'V3': 'left'},
  'let': {'V1': 'let', 'V2': 'let', 'V3': 'let'},
  'lose': {'V1': 'lose', 'V2': 'lost', 'V3': 'lost'},
  'make': {'V1': 'make', 'V2': 'made', 'V3': 'made'},
  'mean': {'V1': 'mean', 'V2': 'meant', 'V3': 'meant'},
  'meet': {'V1': 'meet', 'V2': 'met', 'V3': 'met'},
  'pay': {'V1': 'pay', 'V2': 'paid', 'V3': 'paid'},
  'put': {'V1': 'put', 'V2': 'put', 'V3': 'put'},
  'read': {'V1': 'read', 'V2': 'read', 'V3': 'read'},
  'ride': {'V1': 'ride', 'V2': 'rode', 'V3': 'ridden'},
  'ring': {'V1': 'ring', 'V2': 'rang', 'V3': 'rung'},
  'run': {'V1': 'run', 'V2': 'ran', 'V3': 'run'},
  'say': {'V1': 'say', 'V2': 'said', 'V3': 'said'},
  'see': {'V1': 'see', 'V2': 'saw', 'V3': 'seen'},
  'sell': {'V1': 'sell', 'V2': 'sold', 'V3': 'sold'},
  'send': {'V1': 'send', 'V2': 'sent', 'V3': 'sent'},
  'sing': {'V1': 'sing', 'V2': 'sang', 'V3': 'sung'},
  'sit': {'V1': 'sit', 'V2': 'sat', 'V3': 'sat'},
  'sleep': {'V1': 'sleep', 'V2': 'slept', 'V3': 'slept'},
  'speak': {'V1': 'speak', 'V2': 'spoke', 'V3': 'spoken'},
  'spend': {'V1': 'spend', 'V2': 'spent', 'V3': 'spent'},
  'stand': {'V1': 'stand', 'V2': 'stood', 'V3': 'stood'},
  'swim': {'V1': 'swim', 'V2': 'swam', 'V3': 'swum'},
  'take': {'V1': 'take', 'V2': 'took', 'V3': 'taken'},
  'teach': {'V1': 'teach', 'V2': 'taught', 'V3': 'taught'},
  'tell': {'V1': 'tell', 'V2': 'told', 'V3': 'told'},
  'think': {'V1': 'think', 'V2': 'thought', 'V3': 'thought'},
  'understand': {'V1': 'understand', 'V2': 'understood', 'V3': 'understood'},
  'wear': {'V1': 'wear', 'V2': 'wore', 'V3': 'worn'},
  'win': {'V1': 'win', 'V2': 'won', 'V3': 'won'},
  'write': {'V1': 'write', 'V2': 'wrote', 'V3': 'written'},
};

// Возвращает формы неправильного глагола для инфинитива или его известной формы.
// Помимо V1/V2/V3 учитывает Present Simple he/she/it (например, grows -> grow).
Map<String, String>? _irregularVerbFormsForWord(String value) {
  final word = value.trim().toLowerCase();
  if (word.isEmpty) return null;

  final direct = _irregularVerbForms[word];
  if (direct != null) return direct;

  for (final entry in _irregularVerbForms.entries) {
    final base = entry.key;
    final forms = entry.value;
    final thirdPerson = switch (base) {
      'be' => 'is',
      'have' => 'has',
      _ when base.endsWith('y') &&
          base.length > 1 &&
          !'aeiou'.contains(base[base.length - 2]) =>
        '${base.substring(0, base.length - 1)}ies',
      _ when base.endsWith('s') ||
          base.endsWith('x') ||
          base.endsWith('z') ||
          base.endsWith('ch') ||
          base.endsWith('sh') ||
          base.endsWith('o') => '${base}es',
      _ => '${base}s',
    };

    final knownForms = <String>{
      base,
      thirdPerson,
      ...forms.values.expand((value) => value.toLowerCase().split('/')),
    };
    if (knownForms.contains(word)) return forms;
  }

  return null;
}

class DictionaryStore {
  DictionaryStore._();
  static final DictionaryStore instance = DictionaryStore._();
  final List<DictionaryEntry> entries = [];
  bool _loaded = false;
  bool _migrationDone = false;
  final Map<String, String> tombstones = {};

  Future<File> get _file async => File(
        '${(await getApplicationSupportDirectory()).path}'
        '${Platform.pathSeparator}dictionary.json',
      );

  Future<File> get _migrationFlag async => File(
        '${(await getApplicationSupportDirectory()).path}'
        '${Platform.pathSeparator}dictionary_flashcard_migration_v1.done',
      );

  Future<File> get _pendingArchiveMigration async => File(
        '${(await getApplicationSupportDirectory()).path}'
        '${Platform.pathSeparator}dictionary_flashcard_migration_v1.pending.json',
      );

  Future<void> load() async {
    if (_loaded) return;
    final file = await _file;
    final rawText = await AtomicJsonFile.read(file);
    if (rawText != null) {
      final data = jsonDecode(rawText);
      if (data is! Map || data['entries'] is! List) {
        throw const FormatException('Некорректный формат файла словаря');
      }
      if (data['tombstones'] is Map) {
        tombstones..clear()..addAll((data['tombstones'] as Map).map((k, v) => MapEntry('$k', '$v')));
      }
      entries
        ..clear()
        ..addAll(
          (data['entries'] as List)
              .whereType<Map>()
              .map((e) => DictionaryEntry.fromJson(
                    Map<String, dynamic>.from(e),
                  )),
        );
      await AtomicJsonFile.accept(file);
    }
    await _runArchiveMigrationOnce();
    if (entries.isEmpty) {
      final seeded = await _seedFlag;
      if (!await seeded.exists()) {
        await _seedStarterWords();
        await seeded.writeAsString('1');
      }
    }
    _loaded = true;
  }

  Future<File> get _seedFlag async => File(
        '${(await getApplicationSupportDirectory()).path}'
        '${Platform.pathSeparator}vocatone_starter_seed_v1.done',
      );

  /// 25 распространённых существительных и глаголов для первого запуска.
  Future<void> _seedStarterWords() async {
    const samples = <(String, String)>[
      ('time', 'время'),
      ('person', 'человек'),
      ('year', 'год'),
      ('way', 'путь, способ'),
      ('day', 'день'),
      ('thing', 'вещь'),
      ('man', 'мужчина'),
      ('world', 'мир'),
      ('life', 'жизнь'),
      ('hand', 'рука'),
      ('part', 'часть'),
      ('child', 'ребёнок'),
      ('eye', 'глаз'),
      ('woman', 'женщина'),
      ('place', 'место'),
      ('work', 'работать; работа'),
      ('be', 'быть'),
      ('have', 'иметь'),
      ('do', 'делать'),
      ('say', 'говорить'),
      ('get', 'получать'),
      ('make', 'делать, создавать'),
      ('go', 'идти, ехать'),
      ('know', 'знать'),
      ('take', 'брать'),
    ];
    final now = DateTime.now();
    for (var i = 0; i < samples.length; i++) {
      final (en, ru) = samples[i];
      entries.add(
        DictionaryEntry(
          id: 'seed-${i + 1}',
          english: en,
          createdAt: now.subtract(Duration(seconds: samples.length - i)),
          meanings: [ru],
        ),
      );
    }
    await save(notifySync: false);
  }

  /// Все бывшие «Архив» → активные, один раз.
  /// Список перенесённых ID временно сохраняется, чтобы прогресс для этих
  /// слов гарантированно создавался заново даже при аварийном завершении.
  Future<void> _runArchiveMigrationOnce() async {
    if (_migrationDone) return;
    final flag = await _migrationFlag;
    final pending = await _pendingArchiveMigration;

    final archivedIds = <String>{};
    if (await pending.exists()) {
      final pendingText = await AtomicJsonFile.read(pending);
      final decoded = jsonDecode(pendingText ?? '{}');
      if (decoded is! Map || decoded['wordIds'] is! List) {
        throw const FormatException(
          'Повреждён маркер миграции старого архива словаря',
        );
      }
      archivedIds.addAll((decoded['wordIds'] as List)
          .map((value) => '$value')
          .where((value) => value.isNotEmpty));
      await AtomicJsonFile.accept(pending);
    }
    final pendingIdsBeforeMerge = Set<String>.from(archivedIds);

    // Даже если старый маркер миграции уже есть, повторно обнаруженные
    // legacy-флаги архивирования тоже должны стать новыми активными словами.
    archivedIds.addAll(entries.where((e) => e.archived).map((e) => e.id));
    final pendingNeedsWrite = archivedIds.isNotEmpty &&
        (archivedIds.length != pendingIdsBeforeMerge.length ||
            !archivedIds.containsAll(pendingIdsBeforeMerge));
    if (pendingNeedsWrite) {
      await AtomicJsonFile.write(pending, {
        'format': 'aba-english-archive-migration',
        'wordIds': archivedIds.toList(),
      });
    }

    var dictionaryChanged = false;
    for (final entry in entries) {
      if (entry.archived) {
        entry.archived = false;
        dictionaryChanged = true;
      }
    }
    if (dictionaryChanged || !await flag.exists()) {
      await save();
    }
    if (!await flag.exists()) {
      await flag.parent.create(recursive: true);
      await flag.writeAsString(
        DateTime.now().toUtc().toIso8601String(),
        flush: true,
      );
    }
    _migrationDone = true;
  }

  /// ID слов, которые были в старом архиве и должны начать карточки с нуля.
  Future<Set<String>> pendingArchivedMigrationIds() async {
    final file = await _pendingArchiveMigration;
    if (!await file.exists()) return <String>{};
    final rawText = await AtomicJsonFile.read(file);
    final decoded = jsonDecode(rawText ?? '{}');
    if (decoded is! Map || decoded['wordIds'] is! List) {
      throw const FormatException(
        'Повреждён список слов для миграции старого архива',
      );
    }
    await AtomicJsonFile.accept(file);
    return (decoded['wordIds'] as List)
        .map((value) => '$value')
        .where((value) => value.isNotEmpty)
        .toSet();
  }

  Future<void> completeArchivedMigration() async {
    final file = await _pendingArchiveMigration;
    if (await file.exists()) await file.delete();
  }

  Future<void> save({bool notifySync = true}) async {
    final file = await _file;
    final now = DateTime.now().toUtc();
    Map<String, Map<String, dynamic>> previous = {};
    if (await file.exists()) {
      try {
        final old = jsonDecode(await file.readAsString());
        if (old is Map && old['entries'] is List) {
          for (final raw in old['entries']) {
            if (raw is Map && raw['id'] != null) {
              previous['${raw['id']}'] = Map<String, dynamic>.from(raw);
            }
          }
        }
      } catch (_) {}
    }
    final liveIds = entries.map((e) => e.id).toSet();
    for (final oldId in previous.keys) {
      if (!liveIds.contains(oldId)) tombstones.putIfAbsent(oldId, () => now.toIso8601String());
    }
    for (final entry in entries) {
      final old = previous[entry.id];
      if (old == null) {
        entry.updatedAt = now;
        for (final key in _syncFields) { entry.fieldUpdatedAt[key] = now.toIso8601String(); }
      } else {
        final current = entry.toJson();
        var changed = false;
        for (final key in _syncFields) {
          if (jsonEncode(old[key]) != jsonEncode(current[key])) {
            entry.fieldUpdatedAt[key] = now.toIso8601String();
            changed = true;
          }
        }
        if (changed) entry.updatedAt = now;
      }
      tombstones.remove(entry.id);
    }
    await AtomicJsonFile.write(file, {
      'format': 'vocatone-dictionary',
      'version': 3,
      'entries': entries.map((e) => e.toJson()).toList(),
      'tombstones': tombstones,
    });
    if (notifySync) DictionarySyncService.instance.scheduleSync();
  }

  static const List<String> _syncFields = [
    'english', 'meanings', 'examples', 'transcription', 'verbForms', 'verbFormsChecked'
  ];

  Future<void> applySyncedData({required List<DictionaryEntry> incoming, required Map<String, String> incomingTombstones}) async {
    await load();
    final byId = {for (final e in entries) e.id: e};
    for (final item in incoming) {
      final current = byId[item.id];
      if (current == null) {
        final deletedAt = tombstones[item.id];
        final remoteDeletedAt = incomingTombstones[item.id];
        final newestDelete = [deletedAt, remoteDeletedAt].whereType<String>().map(DateTime.tryParse).whereType<DateTime>().fold<DateTime?>(null, (a,b) => a == null || b.isAfter(a) ? b : a);
        if (newestDelete != null && !item.updatedAt.isAfter(newestDelete)) continue;
        // Независимое добавление одного и того же слова на двух устройствах:
        // сохраняем локальный ID, но объединяем заполненные данные.
        DictionaryEntry? duplicate;
        for (final candidate in entries) {
          if (candidate.english.trim().toLowerCase() == item.english.trim().toLowerCase()) { duplicate = candidate; break; }
        }
        if (duplicate != null) {
          for (final meaning in item.meanings) {
            if (!duplicate.meanings.any((m) => m.toLowerCase() == meaning.toLowerCase())) duplicate.meanings.add(meaning);
          }
          for (final example in item.examples) {
            if (!duplicate.examples.any((x) => x.english.toLowerCase() == example.english.toLowerCase())) duplicate.examples.add(example);
          }
          if (duplicate.transcription.isEmpty) duplicate.transcription = item.transcription;
          duplicate.verbForms ??= item.verbForms == null ? null : Map<String, String>.from(item.verbForms!);
          duplicate.verbFormsChecked = duplicate.verbFormsChecked || item.verbFormsChecked;
          duplicate.updatedAt = DateTime.now().toUtc();
        } else {
          entries.add(item);
          byId[item.id] = item;
        }
        continue;
      }
      for (final field in _syncFields) {
        final localTime = DateTime.tryParse(current.fieldUpdatedAt[field] ?? '') ?? current.updatedAt;
        final remoteTime = DateTime.tryParse(item.fieldUpdatedAt[field] ?? '') ?? item.updatedAt;
        if (remoteTime.isAfter(localTime)) _copyField(current, item, field);
      }
      if (item.updatedAt.isAfter(current.updatedAt)) current.updatedAt = item.updatedAt;
    }
    for (final entry in List<DictionaryEntry>.from(entries)) {
      final remoteDelete = DateTime.tryParse(incomingTombstones[entry.id] ?? '');
      final localDelete = DateTime.tryParse(tombstones[entry.id] ?? '');
      final deleted = [remoteDelete, localDelete].whereType<DateTime>().fold<DateTime?>(null, (a,b) => a == null || b.isAfter(a) ? b : a);
      if (deleted != null && !entry.updatedAt.isAfter(deleted)) entries.removeWhere((e) => e.id == entry.id);
    }
    incomingTombstones.forEach((id, time) {
      final old = DateTime.tryParse(tombstones[id] ?? '');
      final next = DateTime.tryParse(time);
      if (next != null && (old == null || next.isAfter(old))) tombstones[id] = time;
    });
    await save();
  }

  void _copyField(DictionaryEntry target, DictionaryEntry source, String field) {
    switch (field) {
      case 'english': target.english = source.english; break;
      case 'meanings': target.meanings = List<String>.from(source.meanings); break;
      case 'examples': target.examples = List<DictionaryExample>.from(source.examples); break;
      case 'transcription': target.transcription = source.transcription; break;
      case 'verbForms': target.verbForms = source.verbForms == null ? null : Map<String, String>.from(source.verbForms!); break;
      case 'verbFormsChecked': target.verbFormsChecked = source.verbFormsChecked; break;
    }
    target.fieldUpdatedAt[field] = source.fieldUpdatedAt[field] ?? source.updatedAt.toIso8601String();
  }

  Future<String> translate(String text) async {
    try {
      final u = Uri.parse(
        'https://translate.googleapis.com/translate_a/single?client=gtx&sl=en&tl=ru&dt=t&q=${Uri.encodeComponent(text)}',
      );
      final r = await http.get(u).timeout(const Duration(seconds: 12));
      if (r.statusCode == 200) {
        final d = jsonDecode(r.body);
        if (d is List && d.isNotEmpty && d[0] is List) {
          final s = (d[0] as List)
              .map((x) => x is List && x.isNotEmpty ? '${x[0]}' : '')
              .join()
              .trim();
          if (s.isNotEmpty) return s;
        }
      }
    } catch (_) {}
    try {
      final u = Uri.parse(
        'https://api.mymemory.translated.net/get?q=${Uri.encodeComponent(text)}&langpair=en|ru',
      );
      final r = await http.get(u).timeout(const Duration(seconds: 12));
      if (r.statusCode == 200) {
        return '${jsonDecode(r.body)['responseData']?['translatedText'] ?? ''}'
            .trim();
      }
    } catch (_) {}
    return '';
  }

  /// Загружает IPA и до двух примеров употребления из публичного
  /// англо-английского словаря. Переводы примеров получаем отдельно;
  /// уже сохранённые пользователем данные не затираем.
  Future<void> enrichEntry(DictionaryEntry entry) async {
    await load();
    DictionaryEntry? current;
    for (final candidate in entries) {
      if (candidate.id == entry.id) {
        current = candidate;
        break;
      }
    }
    final target = current;
    if (target == null) return;

    final needPhonetic = target.transcription.trim().isEmpty;
    final hasUntranslatedExamples = target.examples
        .take(2)
        .any((example) => example.translation.trim().isEmpty);
    final needExamples = target.examples.length < 2 || hasUntranslatedExamples;
    final canRepairVerbForms =
        target.verbForms == null &&
        _irregularVerbFormsForWord(target.english) != null;
    if (!needPhonetic &&
        !needExamples &&
        target.verbFormsChecked &&
        !canRepairVerbForms) {
      return;
    }

    var changed = false;
    if (needPhonetic ||
        target.examples.length < 2 ||
        !target.verbFormsChecked ||
        canRepairVerbForms) {
      try {
        final uri = Uri.https(
          'api.dictionaryapi.dev',
          '/api/v2/entries/en/${target.english.trim()}',
        );
        final response = await http.get(uri).timeout(const Duration(seconds: 8));
        if (response.statusCode == 200) {
          final decoded = jsonDecode(response.body);
          if (decoded is List) {
            String phonetic = '';
            final foundExamples = <String>[];
            var isVerb = false;
            for (final rawEntry in decoded) {
              if (rawEntry is! Map) continue;
              if (phonetic.isEmpty) {
                phonetic = '${rawEntry['phonetic'] ?? ''}'.trim();
                final rawPhonetics = rawEntry['phonetics'];
                if (phonetic.isEmpty && rawPhonetics is List) {
                  for (final raw in rawPhonetics) {
                    if (raw is Map) {
                      final value = '${raw['text'] ?? ''}'.trim();
                      if (value.isNotEmpty) {
                        phonetic = value;
                        break;
                      }
                    }
                  }
                }
              }
              final rawMeanings = rawEntry['meanings'];
              if (rawMeanings is List) {
                for (final meaning in rawMeanings) {
                  if (meaning is! Map) continue;
                  if ('${meaning['partOfSpeech'] ?? ''}'.toLowerCase() == 'verb') {
                    isVerb = true;
                  }
                  final definitions = meaning['definitions'];
                  if (definitions is! List) continue;
                  for (final definition in definitions) {
                    if (definition is! Map) continue;
                    final example = '${definition['example'] ?? ''}'.trim();
                    if (example.isNotEmpty &&
                        !foundExamples.any((e) => e.toLowerCase() == example.toLowerCase())) {
                      foundExamples.add(example);
                    }
                    if (foundExamples.length >= 2) break;
                  }
                }
              }
            }

            if (!target.verbFormsChecked || (isVerb && target.verbForms == null)) {
              target.verbFormsChecked = true;
              if (isVerb) {
                final forms = _irregularVerbFormsForWord(target.english);
                if (forms != null) {
                  target.verbForms = Map<String, String>.from(forms);
                }
              }
              changed = true;
            }
            if (target.transcription.trim().isEmpty && phonetic.isNotEmpty) {
              target.transcription = phonetic;
              changed = true;
            }
            for (final example in foundExamples) {
              if (target.examples.length >= 2) break;
              final exists = target.examples.any(
                (existing) => existing.english.toLowerCase() == example.toLowerCase(),
              );
              if (!exists) {
                target.examples.add(DictionaryExample(english: example));
                changed = true;
              }
            }
          }
        }
      } catch (_) {
        // Сетевая недоступность не блокирует проверку слова.
      }
    }

    for (final example in target.examples.take(2)) {
      if (example.translation.trim().isEmpty) {
        final translated = await _translateExample(example.english);
        if (translated.isNotEmpty) {
          example.translation = translated;
          changed = true;
        }
      }
    }
    if (changed) await save();
  }

  Future<String> _translateExample(String text) async {
    try {
      final uri = Uri.parse(
        'https://translate.googleapis.com/translate_a/single'
        '?client=gtx&sl=en&tl=ru&dt=t&q=${Uri.encodeComponent(text)}',
      );
      final response = await http.get(uri).timeout(const Duration(seconds: 8));
      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        if (data is List && data.isNotEmpty && data[0] is List) {
          final translated = (data[0] as List)
              .map((part) => part is List && part.isNotEmpty ? '${part[0]}' : '')
              .join()
              .trim();
          if (translated.isNotEmpty) return translated;
        }
      }
    } catch (_) {}
    try {
      final uri = Uri.parse(
        'https://api.mymemory.translated.net/get'
        '?q=${Uri.encodeComponent(text)}&langpair=en|ru',
      );
      final response = await http.get(uri).timeout(const Duration(seconds: 8));
      if (response.statusCode == 200) {
        return '${jsonDecode(response.body)['responseData']?['translatedText'] ?? ''}'.trim();
      }
    } catch (_) {}
    return '';
  }

  Future<bool> add(String english) async {
    // Добавление может быть вызвано из Тренажёра до открытия экрана Словаря.
    // Сначала загружаем существующие записи, иначе save() перезапишет файл
    // словаря только новым словом из пустого in-memory списка.
    await load();
    final value = english.trim();
    if (value.isEmpty ||
        entries.any((e) => e.english.toLowerCase() == value.toLowerCase())) {
      return false;
    }
    final tr = await translate(value);
    entries.insert(
      0,
      DictionaryEntry(
        id: DateTime.now().microsecondsSinceEpoch.toString(),
        english: value,
        createdAt: DateTime.now(),
        meanings: tr.isEmpty ? <String>[] : [tr],
      ),
    );
    await save();
    return true;
  }

  Future<int> addLines(String text) async {
    var n = 0;
    for (final line in text.replaceAll('\r', '\n').split('\n')) {
      if (await add(line)) n++;
    }
    return n;
  }

  Future<void> updateEntry(DictionaryEntry e) async {
    await load();
    // id не меняем; перевод/примеры — без сброса прогресса карточек
    await save();
  }

  Future<void> deleteEntry(DictionaryEntry e) async {
    await load();
    entries.removeWhere((x) => x.id == e.id);
    await save();
  }

  Future<void> exportJson() async {
    await load();
    final bytes = Uint8List.fromList(
      utf8.encode(
        const JsonEncoder.withIndent('  ').convert({
          'format': 'vocatone-dictionary',
          'version': 2,
          'entries': entries.map((e) => e.toJson()).toList(),
        }),
      ),
    );
    await FilePicker.saveFile(
      dialogTitle: 'Экспорт словаря',
      fileName: 'vocatone_dictionary.json',
      bytes: bytes,
      mimeType: 'application/json',
    );
  }

  Future<String> importJson() async {
    await load();
    final files = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['json'],
    );
    if (files.isEmpty) return 'Импорт отменён';
    try {
      final bytes = await files.single.readAsBytes();
      final data = jsonDecode(utf8.decode(bytes));
      if (data is! Map || data['entries'] is! List) {
        return 'Неверный формат словаря';
      }
      var added = 0, updated = 0;
      for (final raw in data['entries']) {
        if (raw is! Map) continue;
        final incoming =
            DictionaryEntry.fromJson(Map<String, dynamic>.from(raw));
        if (incoming.english.trim().isEmpty) continue;
        // импорт: архив не восстанавливаем как ручной архив
        incoming.archived = false;
        final i = entries.indexWhere(
          (e) => e.english.toLowerCase() == incoming.english.toLowerCase(),
        );
        if (i < 0) {
          entries.add(incoming);
          added++;
        } else {
          // не сбрасываем прогресс: только дополняем пустые переводы/смыслы
          final cur = entries[i];
          if (cur.meanings.isEmpty && incoming.meanings.isNotEmpty) {
            cur.meanings = List<String>.from(incoming.meanings);
            updated++;
          }
          if (cur.examples.isEmpty && incoming.examples.isNotEmpty) {
            cur.examples = List<DictionaryExample>.from(incoming.examples);
          }
        }
      }
      await save();
      return 'Добавлено: $added. Дополнено переводов: $updated.';
    } catch (e) {
      return 'Не удалось импортировать файл: $e';
    }
  }

  // Невидимый протокол передачи словаря в тренажёр.
  static const String clipboardStart = '\u2063\u200b\u2063';
  static const String clipboardSeparator = '\u2064\u200b\u2064';
  static const String clipboardEnd = '\u2063\u2064\u2063';

  static List<String>? decodeClipboardPayload(String text) {
    if (!text.startsWith(clipboardStart) || !text.endsWith(clipboardEnd)) {
      return null;
    }
    final body = text.substring(
      clipboardStart.length,
      text.length - clipboardEnd.length,
    );
    if (body.isEmpty) return <String>[];
    return body
        .split(clipboardSeparator)
        .map((item) => item.trim())
        .where((item) => item.isNotEmpty)
        .toList();
  }

  Future<void> copyActiveToClipboard() async {
    await load();
    // «Активные» для тренажёра произношения — все слова (архив снят миграцией).
    final active = entries
        .map((e) => e.english.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    final text = active.isEmpty
        ? ''
        : '$clipboardStart${active.join(clipboardSeparator)}$clipboardEnd';
    await Clipboard.setData(ClipboardData(text: text));
  }
}
