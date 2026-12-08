import 'dart:io';
import 'dart:typed_data';

import 'package:sqflite/sqflite.dart';

import '../backup/financial_integrity_fingerprint.dart';
import '../backup/schema_fingerprint.dart';
import '../db/database.dart';
import 'database_cipher.dart';
import 'key_contract.dart';

/// حالة ملف قاعدة السيرفر على القرص.
enum ServerDatabaseState { missing, plaintext, encrypted }

/// قاعدة نصية على مسار السيرفر المشفّر: لا تُفتح ولا تُرحَّل ضمنياً.
class PlaintextServerDatabaseException implements Exception {
  const PlaintextServerDatabaseException();
  @override
  String toString() =>
      'PlaintextServerDatabaseException: قاعدة السيرفر غير مشفّرة؛ '
      'يلزم ترحيل صريح (--encrypt-database) قبل التشغيل';
}

/// حالة ترحيل لا يمكن حسمها آلياً: يُمنع الفتح بدل إنشاء قاعدة فارغة.
class ServerEncryptionStateException implements Exception {
  const ServerEncryptionStateException(this.reason);
  final String reason;
  @override
  String toString() => 'ServerEncryptionStateException: $reason';
}

class ServerEncryptionResult {
  const ServerEncryptionResult({
    required this.tableCounts,
    required this.plaintextCopyPath,
  });

  final Map<String, int> tableCounts;

  /// الأصل النصي المحفوظ للرجوع؛ null بعد حذفه بطلب صريح.
  final String? plaintextCopyPath;
}

/// تشفير قاعدة تشغيل السيرفر المركزي (SQLCipher).
///
/// - لا رجوع صامت إلى SQLite عادية، ولا مفتاح بديل لقاعدة موجودة.
/// - المفتاح يأتي من [DatabaseKeyService] (تخزين المنصة المحمي) ولا يُكتب في
///   أي ملف أو سجل هنا.
/// - الترحيل: تصدير إلى ملف جانبي مشفّر، تحقق كامل، ثم استبدال بسجل مراحل
///   يسمح باستئنافه بعد انهيار. الأصل لا يُحذف إلا بطلب صريح بعد التحقق.
class ServerDatabaseEncryption {
  ServerDatabaseEncryption({required this.keys, DatabaseCipher? cipher})
      : _cipher = cipher;

  final DatabaseKeyService keys;
  final DatabaseCipher? _cipher;

  DatabaseCipher get cipher => _cipher ?? SqlCipherDatabaseCipher();

  static const String keyName = 'milanoServerDbKeyV1';

  static String partialPathFor(String path) => '$path.encrypting';
  static String plaintextCopyPathFor(String path) =>
      '$path.plaintext-before-encryption';
  static String journalPathFor(String path) => '$path.encryption-journal';

  /// موجودة ما دامت استعادة نسخة لم تكتمل (انظر `ServerRestore`).
  static String restoreMarkerPathFor(String path) => '$path.restore-pending';

  static const List<int> _sqliteHeader = [
    0x53, 0x51, 0x4c, 0x69, 0x74, 0x65, 0x20, 0x66,
    0x6f, 0x72, 0x6d, 0x61, 0x74, 0x20, 0x33, 0x00,
  ];

  static Future<ServerDatabaseState> inspect(String path) async {
    final file = File(path);
    if (!await file.exists() || await file.length() == 0) {
      return ServerDatabaseState.missing;
    }
    final handle = await file.open();
    final Uint8List head;
    try {
      head = await handle.read(_sqliteHeader.length);
    } finally {
      await handle.close();
    }
    if (head.length == _sqliteHeader.length) {
      var same = true;
      for (var i = 0; i < head.length; i++) {
        if (head[i] != _sqliteHeader[i]) {
          same = false;
          break;
        }
      }
      if (same) return ServerDatabaseState.plaintext;
    }
    return ServerDatabaseState.encrypted;
  }

  /// يحسم ترحيلاً انقطع. يُستدعى والسيرفر متوقف (تحت قفله).
  Future<void> recoverInterrupted(String path) async {
    final journal = File(journalPathFor(path));
    if (!await journal.exists()) return;
    final phase = (await journal.readAsString()).trim();
    final target = File(path);
    final partial = File(partialPathFor(path));
    final copy = File(plaintextCopyPathFor(path));
    if (phase != 'swapping') {
      // انقطاع قبل الاستبدال: الأصل في مكانه، والجانبي مشتق وغير موثوق.
      if (!await target.exists()) {
        throw const ServerEncryptionStateException('target-missing');
      }
      await _deleteWithSidecars(partial.path);
      await journal.delete();
      return;
    }
    // وصلنا للاستبدال: الجانبي تحقق منه قبل كتابة هذه المرحلة.
    if (!await target.exists()) {
      if (await partial.exists()) {
        await partial.rename(path);
      } else if (await copy.exists()) {
        await copy.rename(path);
      } else {
        throw const ServerEncryptionStateException('swap-lost');
      }
    }
    await journal.delete();
  }

  /// يفتح قاعدة السيرفر مشفّرة (ينشئها إن لم توجد). لا يرحّل ضمنياً.
  Future<WakeelDatabase> open(String path,
      {bool duringRestore = false}) async {
    if (!duringRestore && await File(restoreMarkerPathFor(path)).exists()) {
      throw const ServerEncryptionStateException('restore-incomplete');
    }
    await recoverInterrupted(path);
    final state = await inspect(path);
    if (state == ServerDatabaseState.plaintext) {
      throw const PlaintextServerDatabaseException();
    }
    if (state == ServerDatabaseState.missing &&
        await File(plaintextCopyPathFor(path)).exists()) {
      throw const ServerEncryptionStateException('target-missing');
    }
    final key = state == ServerDatabaseState.missing
        ? await keys.loadOrCreateKey()
        : await keys.requireExistingKey();
    return WakeelDatabase.openEncrypted(path: path, cipher: cipher, key: key);
  }

  /// ترحيل صريح من قاعدة نصية إلى مشفّرة. [discardPlaintext] يحذف الأصل بعد
  /// نجاح التحقق وإعادة الفتح فقط.
  Future<ServerEncryptionResult> encrypt(
    String path, {
    bool discardPlaintext = false,
    Future<void> Function(String phase)? onPhase,
  }) async {
    await recoverInterrupted(path);
    final state = await inspect(path);
    if (state != ServerDatabaseState.plaintext) {
      throw ServerEncryptionStateException('not-plaintext:${state.name}');
    }
    final copy = File(plaintextCopyPathFor(path));
    if (await copy.exists()) {
      throw const ServerEncryptionStateException('plaintext-copy-exists');
    }
    if (!await cipher.isEncryptionAvailable()) {
      throw const EncryptionUnavailableException(
          'SQLCipher غير متاح؛ لا يُشغَّل السيرفر بقاعدة نصية بديلة');
    }
    final key = await keys.loadOrCreateKey();
    final partialPath = partialPathFor(path);
    final journal = File(journalPathFor(path));
    await journal.writeAsString('exporting', flush: true);
    await _deleteWithSidecars(partialPath);

    final Map<String, int> counts;
    final source = await openDatabase(path, singleInstance: false);
    try {
      // كل ما في WAL يدخل الملف الرئيسي قبل التصدير والاستبدال.
      await source.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
      await source.execute('PRAGMA temp_store = MEMORY');
      counts = await _tableCounts(source);
      final version = await _userVersion(source);
      final financial = await FinancialIntegrityFingerprint.hash(
          await FinancialIntegrityFingerprint.snapshot(source));
      final schema = await SchemaFingerprint.of(source);

      final out = partialPath.replaceAll("'", "''");
      await source.execute(
          'ATTACH DATABASE \'$out\' AS encrypted KEY "x\'${DatabaseKeyService.hex(key)}\'"');
      try {
        await source.rawQuery("SELECT sqlcipher_export('encrypted')");
        // sqlcipher_export لا ينقل user_version ولا يحفظ تسلسلاً محذوفاً.
        await source.execute('PRAGMA encrypted.user_version = $version');
        final sequence = await source.rawQuery(
            "SELECT (SELECT 1 FROM main.sqlite_master WHERE name = 'sqlite_sequence') AS m, "
            "(SELECT 1 FROM encrypted.sqlite_master WHERE name = 'sqlite_sequence') AS e");
        if (sequence.first['m'] != null && sequence.first['e'] != null) {
          await source.rawQuery('DELETE FROM encrypted.sqlite_sequence');
          await source.rawQuery(
              'INSERT INTO encrypted.sqlite_sequence(name, seq) '
              'SELECT name, seq FROM main.sqlite_sequence');
        }
      } finally {
        await source.execute('DETACH DATABASE encrypted');
      }
      await onPhase?.call('exported');

      final candidate = await cipher.openEncrypted(partialPath, key: key);
      try {
        final integrity = await candidate.rawQuery('PRAGMA integrity_check');
        if ('${integrity.first.values.first}'.toLowerCase() != 'ok') {
          throw const ServerEncryptionStateException('integrity');
        }
        if ((await candidate.rawQuery('PRAGMA foreign_key_check'))
            .isNotEmpty) {
          throw const ServerEncryptionStateException('foreign-keys');
        }
        final copied = await _tableCounts(candidate);
        if (copied.length != counts.length ||
            counts.entries.any((e) => copied[e.key] != e.value)) {
          throw const ServerEncryptionStateException('row-counts');
        }
        if (await _userVersion(candidate) != version ||
            await SchemaFingerprint.of(candidate) != schema) {
          throw const ServerEncryptionStateException('schema');
        }
        if (await FinancialIntegrityFingerprint.hash(
                await FinancialIntegrityFingerprint.snapshot(candidate)) !=
            financial) {
          throw const ServerEncryptionStateException('financial-fingerprint');
        }
        await candidate.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
      } finally {
        await candidate.close();
      }
    } finally {
      await source.close();
    }
    // ملف WAL باقٍ للأصل يعني اتصالاً آخر مفتوحاً: نقله يفسد القاعدة الجديدة.
    final wal = File('$path-wal');
    if (await wal.exists() && await wal.length() > 0) {
      throw const ServerEncryptionStateException('source-busy');
    }
    await journal.writeAsString('swapping', flush: true);
    await onPhase?.call('swapping');
    await _deleteSidecars(path);
    await File(path).rename(copy.path);
    await onPhase?.call('moved-original');
    await File(partialPath).rename(path);
    await journal.delete();

    // إعادة فتح فعلية بالمفتاح قبل أي حذف للأصل.
    final reopened = await cipher.openEncrypted(path, key: key);
    await reopened.close();
    if (discardPlaintext) {
      await _deleteWithSidecars(copy.path);
      return ServerEncryptionResult(
          tableCounts: counts, plaintextCopyPath: null);
    }
    return ServerEncryptionResult(
        tableCounts: counts, plaintextCopyPath: copy.path);
  }

  static Future<int> _userVersion(Database db) async {
    final rows = await db.rawQuery('PRAGMA user_version');
    return (rows.first.values.first as num?)?.toInt() ?? 0;
  }

  static Future<Map<String, int>> _tableCounts(Database db) async {
    final tables = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' ORDER BY name");
    return {
      for (final table in tables)
        '${table['name']}': ((await db.rawQuery(
                        'SELECT COUNT(*) AS n FROM "${table['name']}"'))
                    .first['n'] as num)
                .toInt(),
    };
  }

  static Future<void> _deleteSidecars(String path) async {
    for (final suffix in const ['-wal', '-shm', '-journal']) {
      final file = File('$path$suffix');
      if (await file.exists()) await file.delete();
    }
  }

  static Future<void> _deleteWithSidecars(String path) async {
    await _deleteSidecars(path);
    final file = File(path);
    if (await file.exists()) await file.delete();
  }
}
