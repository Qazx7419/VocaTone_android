import 'package:flutter/material.dart';

import '../services/dictionary_store.dart';

/// Общий редактор записи словаря для карточки словаря и упражнений.
Future<bool> showDictionaryEntryEditor(
  BuildContext context,
  DictionaryEntry entry, {
  required Future<void> Function() onSaved,
}) async {
  final english = TextEditingController(text: entry.english);
  final translation = TextEditingController(text: entry.translation);
  var translating = false;
  var saving = false;

  final saved = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (dialogContext, setLocal) => AlertDialog(
        title: const Text('Редактировать запись'),
        content: SizedBox(
          width: 480,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: english,
                decoration: const InputDecoration(labelText: 'Английский'),
                textCapitalization: TextCapitalization.sentences,
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Перевод',
                      style: TextStyle(fontSize: 14, color: Colors.black54),
                    ),
                  ),
                  TextButton.icon(
                    onPressed: translating || saving
                        ? null
                        : () async {
                            final source = english.text.trim();
                            if (source.isEmpty) return;
                            setLocal(() => translating = true);
                            try {
                              final result = await DictionaryStore.instance.translate(source);
                              if (dialogContext.mounted && result.isNotEmpty) {
                                translation.text = result;
                                setLocal(() {});
                              }
                            } finally {
                              if (dialogContext.mounted) {
                                setLocal(() => translating = false);
                              }
                            }
                          },
                    icon: translating
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.translate, size: 18),
                    label: Text(translating ? 'Перевод…' : 'Авто перевод'),
                  ),
                ],
              ),
              TextField(
                controller: translation,
                decoration: const InputDecoration(
                  hintText: 'Введите или исправьте перевод',
                ),
                maxLines: 3,
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: saving ? null : () => Navigator.pop(dialogContext, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: saving
                ? null
                : () async {
                    setLocal(() => saving = true);
                    entry.english = english.text.trim();
                    entry.translation = translation.text.trim();
                    await DictionaryStore.instance.save();
                    await onSaved();
                    if (dialogContext.mounted) {
                      Navigator.pop(dialogContext, true);
                    }
                  },
            child: Text(saving ? 'Сохранение…' : 'Сохранить'),
          ),
        ],
      ),
    ),
  );

  english.dispose();
  translation.dispose();
  return saved == true;
}
