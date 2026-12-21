import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/pronunciation_models.dart';

/// Специальный id: системная / «браузерная» озвучка (flutter_tts).
const String kBrowserTtsVoiceId = 'browser_tts';

/// Единый выбор голоса для всех карточек словаря и упражнений.
/// Настройка хранится отдельно от голоса Тренажёра речи.
Future<bool> showDictionaryVoicePicker(BuildContext context) async {
  final prefs = await SharedPreferences.getInstance();
  const key = 'dictionary-card-voice-v1';
  var selected = prefs.getString(key) ?? kBrowserTtsVoiceId;

  final result = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (dialogContext, setLocal) => AlertDialog(
        title: const Text('Голос словаря'),
        content: SizedBox(
          width: 420,
          child: DropdownButtonFormField<String>(
            value: selected == kBrowserTtsVoiceId ||
                    kKokoroVoices.any((v) => v.id == selected)
                ? selected
                : kBrowserTtsVoiceId,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Голос озвучивания'),
            items: [
              const DropdownMenuItem(
                value: kBrowserTtsVoiceId,
                child: Text('Браузерная озвучка · системный TTS'),
              ),
              for (final voice in kKokoroVoices)
                DropdownMenuItem(
                  value: voice.id,
                  child: Text(
                    '${voice.name} · ${voice.accent} · ${voice.gender}',
                  ),
                ),
            ],
            onChanged: (value) {
              if (value != null) setLocal(() => selected = value);
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () async {
              await prefs.setString(key, selected);
              if (dialogContext.mounted) {
                Navigator.pop(dialogContext, true);
              }
            },
            child: const Text('Сохранить'),
          ),
        ],
      ),
    ),
  );
  return result == true;
}
