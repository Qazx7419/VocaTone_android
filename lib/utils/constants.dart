/// Константы VocaTone (локальный словарь + тренажёр, без WebDAV/облака ABA).
class AppConstants {
  static const String appName = 'VocaTone';
  static const String appVersion = '1.0.7+8';

  /// Зарезервировано: облачные URL отключены. Нейромодели качаются из Hugging Face
  /// в sherpa_kokoro_models / pronunciation_models.
  static const String webDavRootUrl = '';
  static const String webDavUsername = '';
  static const String webDavPassword = '';

  static const String settingsFolder = 'Settings';
  static const String cacheWriteKey = 'vocaToneCacheWriteEnabledV1';
  static const String audioProgressKey = 'vocaToneAudioProgressV1';
  static const String lastAudioTrackKey = 'vocaToneLastAudioTrackV1';

  static const int cloudListingTimeoutMs = 16000;
  static const int cloudProbeTimeoutMs = 5000;
  static const int fileDownloadTimeoutMs = 180000;

  /// Донат (из Tango Lessons): СБП-ссылка.
  static const String donateUrl =
      'https://c2c.cbrpay.ru/BS1I007GJJI5T3NU9HCPTRR3L4BKG5QM';
  static const String donateEmail = 'Tango_Lessons@mail.ru';
  static const String githubUrl =
      'https://github.com/Qazx7419/VocaTone_android';
  static const String installEpochKey = 'vocaToneInstallEpochMsV1';
}

/// Совместимость со старыми вызовами (не используются в UI VocaTone).
List<String> makeUnitFiles(int n) => <String>[];
List<String> filesForLevel(int from, int to) => <String>[];
bool isHiddenCatalogName(String name) => false;
