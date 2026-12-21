import 'dart:convert';
import 'dart:io';

/// Безопасное чтение/запись JSON с восстановлением резервной копии.
/// Временный файл и backup находятся рядом с оригиналом, на том же диске.
class AtomicJsonFile {
  AtomicJsonFile._();

  static Future<String?> read(File file) async {
    final backup = File('${file.path}.bak');
    final temp = File('${file.path}.tmp');
    String? content;

    if (await file.exists()) {
      try {
        content = await file.readAsString();
        jsonDecode(content);
      } catch (error) {
        if (!await backup.exists()) rethrow;
        try {
          await file.delete();
        } catch (_) {}
        await backup.rename(file.path);
        content = await file.readAsString();
        jsonDecode(content);
      }
    } else if (await backup.exists()) {
      await backup.rename(file.path);
      content = await file.readAsString();
      jsonDecode(content);
    }

    if (await temp.exists()) {
      try {
        await temp.delete();
      } catch (_) {}
    }
    return content;
  }

  /// Вызывается после проверки структуры JSON вызывающим хранилищем.
  static Future<void> accept(File file) async {
    final backup = File('${file.path}.bak');
    if (await backup.exists()) {
      try {
        await backup.delete();
      } catch (_) {}
    }
  }

  static Future<void> write(File file, Object value) async {
    await file.parent.create(recursive: true);
    final temp = File('${file.path}.tmp');
    final backup = File('${file.path}.bak');
    final encoded = const JsonEncoder.withIndent('  ').convert(value);

    // Проверяем сериализованный документ до замены действующего файла.
    jsonDecode(encoded);
    await temp.writeAsString(encoded, flush: true);

    if (await backup.exists()) await backup.delete();
    if (await file.exists()) await file.rename(backup.path);

    try {
      await temp.rename(file.path);
      if (await backup.exists()) {
        try {
          await backup.delete();
        } catch (_) {
          // Основной JSON уже записан и проверен; backup удалится при чтении.
        }
      }
    } catch (_) {
      if (await file.exists()) {
        try {
          await file.delete();
        } catch (_) {}
      }
      if (await backup.exists()) {
        await backup.rename(file.path);
      }
      rethrow;
    }
  }
}
