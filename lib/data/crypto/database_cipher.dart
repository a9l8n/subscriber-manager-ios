import 'package:sqflite/sqflite.dart';

import 'key_contract.dart';

/// لا محرك تشفير متاح: يُرفض الفتح. لا رجوع صامت إلى SQLite عادي.
class EncryptionUnavailableException implements Exception {
  final String message;
  const EncryptionUnavailableException(this.message);
  @override
  String toString() => 'EncryptionUnavailableException($message)';
}

/// المفتاح غير مطابق أو القاعدة ليست مشفرة به.
class DatabaseWrongKeyException implements Exception {
  final String message;
  const DatabaseWrongKeyException(this.message);
  @override
  String toString() => 'DatabaseWrongKeyException($message)';
}

/// واجهة تشفير القاعدة. أي تنفيذ يجب أن يثبت التشفير فعلياً قبل الفتح.
abstract class DatabaseCipher {
  String get name;
  Future<bool> isEncryptionAvailable();
  Future<Database> openEncrypted(String path, {required List<int> key});
}

/// فحص حقيقي للمحرك: `PRAGMA cipher_version` (لا يُستنتج من اسم الحزمة).
class SqlCipherRuntime {
  const SqlCipherRuntime._();

  static Future<String?> cipherVersion(DatabaseFactory factory) async {
    final db = await factory.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(singleInstance: false),
    );
    try {
      final rows = await db.rawQuery('PRAGMA cipher_version');
      if (rows.isEmpty) return null;
      final value = rows.first.values.first;
      return value == null || '$value'.trim().isEmpty ? null : '$value';
    } finally {
      await db.close();
    }
  }
}

/// تنفيذ SQLCipher: لا يفتح أي قاعدة قبل إثبات أن المحرك الحالي SQLCipher.
class SqlCipherDatabaseCipher implements DatabaseCipher {
  SqlCipherDatabaseCipher({
    DatabaseFactory? factory,
    this.busyTimeoutMs = 5000,
  }) : _factory = factory ?? databaseFactory;

  final DatabaseFactory _factory;
  final int busyTimeoutMs;

  @override
  String get name => 'SQLCipher';

  @override
  Future<bool> isEncryptionAvailable() async =>
      (await SqlCipherRuntime.cipherVersion(_factory)) != null;

  @override
  Future<Database> openEncrypted(String path, {required List<int> key}) async {
    final version = await SqlCipherRuntime.cipherVersion(_factory);
    if (version == null) {
      throw const EncryptionUnavailableException(
          'SQLCipher غير متاح في الحزمة/المنصة الحالية؛ لا يُفتح SQLite عادي بدلاً منه');
    }
    if (key.length != DatabaseKeyService.keyLength) {
      throw DatabaseKeyFormatException(
          'طول المفتاح ${key.length} وليس ${DatabaseKeyService.keyLength}');
    }
    final db = await _factory.openDatabase(
      path,
      options: OpenDatabaseOptions(singleInstance: false),
    );
    try {
      // key أول أمر إلزامي قبل أي استعلام.
      await db.rawQuery("PRAGMA key = \"x'${DatabaseKeyService.hex(key)}'\"");
      // تحقق فعلي من أن القاعدة فُتحت وفُكّت: قراءة المخطط.
      await db.rawQuery('SELECT COUNT(*) FROM sqlite_master');
      await db.rawQuery('PRAGMA journal_mode = WAL');
      await db.execute('PRAGMA foreign_keys = ON');
      await db.execute('PRAGMA synchronous = FULL');
      // لا ملفات SQLite مؤقتة على القرص: قد تحوي صفحات نصية غير مشفّرة.
      await db.execute('PRAGMA temp_store = MEMORY');
      await db.rawQuery('PRAGMA busy_timeout = $busyTimeoutMs');
      return db;
    } catch (error) {
      await db.close();
      throw DatabaseWrongKeyException(
          'تعذّر فتح القاعدة بالمفتاح المقدم (${error.runtimeType})');
    }
  }
}
