import 'dart:async';

import 'package:shared_preferences/shared_preferences.dart';

/// Локальная заглушка: облачная регистрация и WebDAV-синхронизация отключены.
/// Сохранены методы API, чтобы экраны тренажёра/словаря компилировались без правок.
class DictionarySyncService {
  DictionarySyncService._();
  static final DictionarySyncService instance = DictionarySyncService._();

  static const String _phrasesKey = 'pronunciation-trainer-phrases-v1';
  static const String _posKey = 'pronunciation-trainer-position-v1';
  static const String _vocabProgressKey = 'pronunciation-vocabulary-progress-v1';
  static const String _translationsKey = 'pronunciation-trainer-translations-v1';

  String? _username;
  bool _busy = false;

  String? get username => _username;
  bool get isLoggedIn => false;
  bool get isSyncing => _busy;

  Future<void> restoreSession() async {
    _username = null;
  }

  Future<void> logout() async {
    _username = null;
  }

  Future<String?> register(String login, String password) async {
    return 'Регистрация и облачная синхронизация отключены. Используйте импорт/экспорт.';
  }

  Future<String?> login(String login, String password) async {
    return 'Вход и облачная синхронизация отключены. Используйте импорт/экспорт.';
  }

  Future<void> sync() async {}

  void scheduleSync({Duration delay = const Duration(seconds: 2)}) {}

  Future<void> notePhraseAdded(String phrase) async {}

  Future<void> notePhraseDeleted(String phrase) async {}

  Future<void> noteTranslationChanged(String key, String translated) async {}

  /// Локальные ключи тренажёра (без облака).
  static String get phrasesPrefsKey => _phrasesKey;
  static String get positionPrefsKey => _posKey;
  static String get vocabProgressPrefsKey => _vocabProgressKey;
  static String get translationsPrefsKey => _translationsKey;

  Future<SharedPreferences> get prefs async => SharedPreferences.getInstance();
}
