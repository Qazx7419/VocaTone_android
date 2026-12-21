import 'package:flutter/material.dart';

import '../services/dictionary_store.dart';
import '../models/flashcard_models.dart';
import '../services/flashcard_progress_store.dart';
import '../services/dictionary_sync_service.dart';
import 'flashcard_screen.dart';
import '../services/flashcard_audio_manager.dart';
import '../widgets/dictionary_entry_editor.dart';
import '../widgets/dictionary_voice_picker.dart';
import '../widgets/flashcard_details_content.dart';
import 'main_shell.dart';

class DictionaryScreen extends StatefulWidget {
  const DictionaryScreen({super.key});
  @override
  State<DictionaryScreen> createState() => _DictionaryScreenState();
}

class _DictionaryScreenState extends State<DictionaryScreen>
    with SingleTickerProviderStateMixin {
  final store = DictionaryStore.instance;
  final progress = FlashcardProgressStore.instance;
  final search = TextEditingController();
  late final tabs = TabController(length: 2, vsync: this);
  bool loading = true;
  String? loadError;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    try {
      await store.load();
      await progress.syncWithDictionary(store);
      final sync = DictionarySyncService.instance;
      await sync.restoreSession();
      if (sync.isLoggedIn) {
        try { await sync.sync(); } catch (e) { debugPrint('Dictionary auto-sync: $e'); }
        await progress.syncWithDictionary(store);
      }
      if (mounted) setState(() => loading = false);
    } catch (e) {
      if (mounted) {
        setState(() {
          loading = false;
          loadError = 'Не удалось прочитать словарь или прогресс карточек: $e';
        });
      }
    }
  }

  @override
  void dispose() {
    search.dispose();
    tabs.dispose();
    super.dispose();
  }


  Future<void> _showHelp() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) {
        final bottom = MediaQuery.of(ctx).padding.bottom + 24;
        return SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(20, 12, 20, bottom),
            child: const Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: SizedBox(
                    width: 40,
                    height: 4,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: Colors.black26,
                        borderRadius: BorderRadius.all(Radius.circular(2)),
                      ),
                    ),
                  ),
                ),
                SizedBox(height: 16),
                Text(
                  'Справка VocaTone',
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
                ),
                SizedBox(height: 16),
                Text(
                  'Словарь',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                ),
                SizedBox(height: 6),
                Text(
                  'Здесь хранятся ваши слова и фразы. Можно добавлять записи вручную, '
                  'искать по английскому и переводу, открывать карточку слова, '
                  'править значения и примеры, озвучивать слово.\n\n'
                  'Вкладки «Активные» и «Архив» зависят от интервалов карточек: '
                  'слово считается активным, пока интервал повторения не больше 30 дней. '
                  'Данные только на устройстве. Перенос — через импорт и экспорт JSON.',
                  style: TextStyle(fontSize: 14, height: 1.35, color: Colors.black87),
                ),
                SizedBox(height: 16),
                Text(
                  'Карточки',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                ),
                SizedBox(height: 6),
                Text(
                  'Интервальное повторение по 4 режимам на каждое слово:\n'
                  '1) EN → RU  2) RU → EN  3) Аудио → RU  4) Аудио → написание.\n\n'
                  'После ответа вы ставите оценку 1–5★. От оценки зависит следующая '
                  'ступень и срок повторения. Ступени примерно такие: '
                  '10 мин → 1 час → 6 часов → 1 день → 3 → 7 → 14 → 30 → 60 → 90 → 120 → 180 дней.\n\n'
                  'Первый показ упражнения всегда даёт следующий срок 10 минут '
                  '(короткое закрепление). Дальше: 1★ — снова 10 мин, 2–3★ — ближние '
                  'интервалы, 4★ оставляет ступень, 5★ продвигает дальше '
                  '(1 ч → 6 ч → 1 дн → …).',
                  style: TextStyle(fontSize: 14, height: 1.35, color: Colors.black87),
                ),
                SizedBox(height: 16),
                Text(
                  'Перерыв в занятиях',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                ),
                SizedBox(height: 6),
                Text(
                  'Если вы не открывали карточки 4 дня и дольше, а сроки уже наступили, '
                  'приложение предложит выбор:\n\n'
                  '• «Разобрать очередь» — повторить всё накопившееся как есть.\n'
                  '• «Сдвинуть график» — перенести все сроки на длину перерыва, '
                  'чтобы ритм продолжился с сегодняшнего дня без огромного хвоста. '
                  'Ступени и история оценок при этом не сбрасываются.',
                  style: TextStyle(fontSize: 14, height: 1.35, color: Colors.black87),
                ),
                SizedBox(height: 16),
                Text(
                  'Тренажёр',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                ),
                SizedBox(height: 6),
                Text(
                  'Отдельный экран практики произношения с записью и распознаванием речи. '
                  'Озвучка словаря и карточек настраивается отдельно (системный TTS или Kokoro).',
                  style: TextStyle(fontSize: 14, height: 1.35, color: Colors.black87),
                ),
                SizedBox(height: 12),
              ],
            ),
          ),
        );
      },
    );
  }

  void _message(String s) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s)));

  Future<void> _syncAfterLocalChange() async {
    final sync = DictionarySyncService.instance;
    if (!sync.isLoggedIn) return;
    try {
      await sync.sync();
    } catch (e) {
      if (mounted) _message('Изменения сохранены локально. Синхронизация не выполнена: $e');
    }
  }

  bool _isActive(DictionaryEntry e) => progress.isWordActive(e.id);

  Future<void> _addDialog() async {
    final c = TextEditingController();
    bool busy = false;
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('Добавить в словарь'),
          content: SizedBox(
            width: 480,
            child: TextField(
              controller: c,
              maxLines: 5,
              decoration: const InputDecoration(
                labelText: 'Английское слово или фраза',
                hintText: 'Каждая строка — отдельная запись',
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: busy
                  ? null
                  : () async {
                      setLocal(() => busy = true);
                      final n = await store.addLines(c.text);
                      await progress.syncWithDictionary(store);
                      await _syncAfterLocalChange();
                      if (ctx.mounted) Navigator.pop(ctx);
                      if (mounted) setState(() {});
                      _message('Добавлено записей: $n');
                    },
              child: Text(busy ? 'Добавление…' : 'Добавить'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _edit(DictionaryEntry e) async {
    final changed = await showDictionaryEntryEditor(
      context,
      e,
      onSaved: _syncAfterLocalChange,
    );
    if (changed && mounted) setState(() {});
  }

  Future<void> _dictionaryVoiceDialog() async {
    await showDictionaryVoicePicker(context);
  }

  Future<void> _delete(DictionaryEntry e) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Удалить окончательно?'),
        content: Text(
          'Запись «${e.english}» будет удалена без возможности восстановления.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Удалить'),
          ),
        ],
      ),
    );
    if (ok == true) {
      store.entries.removeWhere((x) => x.id == e.id);
      await store.save();
      await progress.syncWithDictionary(store);
      await _syncAfterLocalChange();
      setState(() {});
    }
  }

  Future<void> _openEntryCard(DictionaryEntry entry) async {
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => _DictionaryEntryCardScreen(entry: entry, onEdit: () => _edit(entry))),
    );
    await _syncAfterLocalChange();
    if (mounted) setState(() {});
  }

  Future<void> _openFlashcards() async {
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const FlashcardScreen()),
    );
    await progress.syncWithDictionary(store);
    if (mounted) setState(() {});
  }


  String _wordStatsLine(DictionaryEntry e) {
    final parts = <String>[];
    for (final mode in FlashcardMode.values) {
      final pr = progress.ensure(e.id, mode);
      if (!pr.hasBeenReviewed) {
        parts.add('${mode.id}:новое');
      } else {
        parts.add('${mode.id}:${FlashcardLadder.stepLabel(pr.step)}');
      }
    }
    final reviews = progress.exercisesForWord(e.id).fold<int>(0, (a, p) => a + p.reviewCount);
    return '${parts.join(' · ')} · повт. $reviews';
  }

  @override
  Widget build(BuildContext context) {
    final activeTab = tabs.index == 0;
    final q = search.text.toLowerCase();
    final items = store.entries.where((e) {
      final inTab = activeTab ? _isActive(e) : !_isActive(e);
      if (!inTab) return false;
      if (q.isEmpty) return true;
      return e.english.toLowerCase().contains(q) ||
          e.translation.toLowerCase().contains(q) ||
          e.meanings.any((m) => m.toLowerCase().contains(q));
    }).toList();

    final activeCount = store.entries.where(_isActive).length;
    final archiveCount = store.entries.length - activeCount;

    return Scaffold(
      backgroundColor: const Color(0xFFF7F8F8),
      floatingActionButton: loading || loadError != null
          ? null
          : FloatingActionButton(
              onPressed: _addDialog,
              tooltip: 'Добавить слово',
              child: const Icon(Icons.add),
            ),
      body: loading
          ? const Center(child: CircularProgressIndicator())
          : loadError != null
              ? Center(child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(loadError!, textAlign: TextAlign.center),
                ))
              : Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                  child: Row(
                    children: [
                      const Expanded(
                        child: Text(
                          'VocaTone',
                          style: TextStyle(fontSize: 23, fontWeight: FontWeight.w700),
                        ),
                      ),
                      PopupMenuButton<String>(
                        tooltip: 'Ещё',
                        onSelected: (v) async {
                          if (v == 'voice') {
                            await _dictionaryVoiceDialog();
                          } else if (v == 'donate') {
                            await showDonateSheet(context);
                          } else if (v == 'help') {
                            await _showHelp();
                          } else if (v == 'export') {
                            await store.exportJson();
                          } else if (v == 'import') {
                            _message(await store.importJson());
                            await progress.syncWithDictionary(store);
                            await _syncAfterLocalChange();
                            if (mounted) setState(() {});
                          }
                        },
                        itemBuilder: (_) => const [
                          PopupMenuItem(value: 'help', child: Text('Справка')),
                          PopupMenuItem(value: 'voice', child: Text('Голос словаря')),
                          PopupMenuItem(value: 'donate', child: Text('Поддержать')),
                          PopupMenuItem(value: 'import', child: Text('Импорт JSON…')),
                          PopupMenuItem(value: 'export', child: Text('Экспорт JSON…')),
                        ],
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        FilledButton.icon(
                          style: FilledButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            visualDensity: VisualDensity.compact,
                            minimumSize: const Size(0, 40),
                          ),
                          onPressed: () => openTrainer(context),
                          icon: const Icon(Icons.mic_none_outlined, size: 18),
                          label: const Text('Тренажёр'),
                        ),
                        const SizedBox(width: 8),
                        FilledButton.tonalIcon(
                          style: FilledButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            visualDensity: VisualDensity.compact,
                            minimumSize: const Size(0, 40),
                          ),
                          onPressed: _openFlashcards,
                          icon: const Icon(Icons.style, size: 18),
                          label: const Text('Карточки'),
                        ),
                        const SizedBox(width: 8),
                        FilledButton.tonalIcon(
                          style: FilledButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            visualDensity: VisualDensity.compact,
                            minimumSize: const Size(0, 40),
                          ),
                          onPressed: _addDialog,
                          icon: const Icon(Icons.add, size: 18),
                          label: const Text('Добавить'),
                        ),
                      ],
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: TextField(
                    controller: search,
                    onChanged: (_) => setState(() {}),
                    decoration: const InputDecoration(
                      prefixIcon: Icon(Icons.search),
                      hintText: 'Поиск по словам и переводу',
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
                TabBar(
                  controller: tabs,
                  onTap: (_) => setState(() {}),
                  labelColor: const Color(0xFF168D68),
                  tabs: [
                    Tab(text: 'Активные ($activeCount)'),
                    Tab(text: 'Архив ($archiveCount)'),
                  ],
                ),
                Expanded(
                  child: items.isEmpty
                      ? Center(
                          child: Text(
                            activeTab
                                ? 'Активный словарь пока пуст'
                                : 'Архив пуст',
                            style: const TextStyle(color: Colors.black45),
                          ),
                        )
                      : ListView.separated(
                          // Запас под FAB, иначе у нижней карточки не видна строка статистики.
                          padding: const EdgeInsets.fromLTRB(12, 12, 12, 96),
                          itemCount: items.length,
                          separatorBuilder: (_, __) =>
                              const SizedBox(height: 8),
                          itemBuilder: (ctx, i) {
                            final e = items[i];
                            return Card(
                              child: Padding(
                                padding: const EdgeInsets.all(12),
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Expanded(
                                      child: InkWell(
                                        onTap: () => _openEntryCard(e),
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              e.english,
                                              style: const TextStyle(
                                                fontSize: 16,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                            if (e.translation.isNotEmpty)
                                              Padding(
                                                padding:
                                                    const EdgeInsets.only(top: 5),
                                                child: Text(
                                                  e.translation,
                                                  style: const TextStyle(
                                                    color: Colors.black54,
                                                    fontSize: 14,
                                                  ),
                                                ),
                                              ),
                                            if (e.translation.isEmpty)
                                              const Padding(
                                                padding:
                                                    EdgeInsets.only(top: 5),
                                                child: Text(
                                                  'Перевод недоступен — нажмите для редактирования',
                                                  style: TextStyle(
                                                    color: Colors.orange,
                                                    fontSize: 12,
                                                  ),
                                                ),
                                              ),
                                            Padding(
                                              padding:
                                                  const EdgeInsets.only(top: 6),
                                              child: Text(
                                                _wordStatsLine(e),
                                                style: const TextStyle(
                                                  fontSize: 11,
                                                  color: Colors.black45,
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                    PopupMenuButton<String>(
                                      onSelected: (v) {
                                        if (v == 'edit') _edit(e);
                                        if (v == 'delete') _delete(e);
                                      },
                                      itemBuilder: (_) => [
                                        const PopupMenuItem(
                                          value: 'edit',
                                          child: Text('Редактировать'),
                                        ),
                                        const PopupMenuItem(
                                          value: 'delete',
                                          child: Text('Удалить окончательно'),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                ),
              ],
            ),
    );
  }
}


class _DictionaryEntryCardScreen extends StatefulWidget {
  const _DictionaryEntryCardScreen({required this.entry, required this.onEdit});
  final DictionaryEntry entry;
  final Future<void> Function() onEdit;

  @override
  State<_DictionaryEntryCardScreen> createState() =>
      _DictionaryEntryCardScreenState();
}

class _DictionaryEntryCardScreenState extends State<_DictionaryEntryCardScreen> {
  final _audio = FlashcardAudioManager();
  bool _loading = true;
  bool _audioReady = false;

  @override
  void initState() {
    super.initState();
    _loadCard();
  }

  Future<void> _loadCard() async {
    await _audio.loadFromDictionarySettings();
    try {
      await DictionaryStore.instance.enrichEntry(widget.entry);
    } catch (_) {
      // Оффлайн-карточка остаётся доступной с уже сохранёнными данными.
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _playWord() async {
    try {
      await _audio.loadFromDictionarySettings();
      if (!_audio.isBrowserTts && !_audioReady) {
        final ready = await _audio.isModelReady;
        if (!mounted) return;
        setState(() => _audioReady = ready);
        if (!ready) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Модель Kokoro ещё не готова. Выберите «Браузерная озвучка» в настройках голоса или дождитесь загрузки модели.')),
          );
          return;
        }
      }
      await _audio.play(widget.entry.english);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Не удалось воспроизвести слово.')),
        );
      }
    }
  }

  @override
  void dispose() {
    _audio.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(widget.entry.english)),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Card(
          elevation: 2,
          child: Stack(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 58, 24, 24),
                child: SingleChildScrollView(
                  child: FlashcardDetailsContent(
                    entry: widget.entry,
                    loading: _loading,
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
                      tooltip: 'Редактировать карточку',
                      onPressed: () async {
                        await widget.onEdit();
                        if (mounted) setState(() {});
                      },
                      icon: const Icon(Icons.edit_outlined),
                      color: Theme.of(context).colorScheme.primary,
                    ),
                    IconButton(
                      tooltip: 'Выбрать голос словаря',
                      onPressed: () async {
                        await showDictionaryVoicePicker(context);
                        if (mounted) await _audio.loadFromDictionarySettings();
                      },
                      icon: const Icon(Icons.record_voice_over_outlined),
                      color: Theme.of(context).colorScheme.primary,
                    ),
                    IconButton(
                      tooltip: 'Прослушать слово',
                      onPressed: _playWord,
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
    );
  }
}
