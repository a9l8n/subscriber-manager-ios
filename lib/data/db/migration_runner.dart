import 'package:sqflite/sqflite.dart';

import 'migration.dart';

/// قاعدة البيانات أحدث من التطبيق: لا تُفتح ولا تُعدَّل (منع تراجع ضمني).
class SchemaTooNewException implements Exception {
  final int current;
  final int supported;
  const SchemaTooNewException({required this.current, required this.supported});
  @override
  String toString() =>
      'SchemaTooNewException(المخطط الحالي $current أحدث من المدعوم $supported)';
}

/// بصمة ترحيل مُطبَّق تغيّرت: الملف عُدّل بعد التطبيق.
class MigrationChecksumMismatch implements Exception {
  final int version;
  final String expected;
  final String actual;
  const MigrationChecksumMismatch({
    required this.version,
    required this.expected,
    required this.actual,
  });
  @override
  String toString() =>
      'MigrationChecksumMismatch(v$version: expected=$expected actual=$actual)';
}

/// سجل ترحيلات مُطبَّق غير متسق (فجوة أو ترتيب غير معروف).
class MigrationStateException implements Exception {
  final String message;
  const MigrationStateException(this.message);
  @override
  String toString() => 'MigrationStateException($message)';
}

class MigrationReport {
  final int fromVersion;
  final int toVersion;
  final List<int> applied;
  const MigrationReport({
    required this.fromVersion,
    required this.toVersion,
    required this.applied,
  });
  bool get changed => applied.isNotEmpty;
}

/// ينفّذ الترحيلات بالترتيب، كل واحدة في معاملة ذرية مستقلة.
///
/// الضمانات:
/// - لا تُطبَّق أي ترحيل قبل التحقق من بصمات كل ما سبق.
/// - قاعدة أحدث من التطبيق → رفض قبل أي كتابة.
/// - فشل ترحيل → تراجع كامل عنه فقط، وما قبله يبقى صالحاً، ويعاد المحاولة عند الإصلاح.
class MigrationRunner {
  MigrationRunner({required this.db, required this.migrations});

  final Database db;
  final List<Migration> migrations;

  static const String table = 'schema_migrations';

  Future<MigrationReport> run() async {
    final sorted = [...migrations]
      ..sort((a, b) => a.version.compareTo(b.version));
    for (var i = 0; i < sorted.length; i++) {
      if (i > 0 && sorted[i].version == sorted[i - 1].version) {
        throw ArgumentError('إصدار ترحيل مكرر: ${sorted[i].version}');
      }
    }

    await db.execute('''
      CREATE TABLE IF NOT EXISTS $table (
        version INTEGER PRIMARY KEY,
        name TEXT NOT NULL,
        checksum TEXT NOT NULL,
        applied_at TEXT NOT NULL
      )
    ''');

    final applied = await db.query(table, orderBy: 'version ASC');
    final supported = sorted.isEmpty ? 0 : sorted.last.version;
    final maxApplied =
        applied.isEmpty ? 0 : (applied.last['version'] as num).toInt();
    // قاعدة أحدث من التطبيق: رفض قبل أي كتابة (لا تراجع ضمني).
    if (maxApplied > supported) {
      throw SchemaTooNewException(current: maxApplied, supported: supported);
    }
    for (var i = 0; i < applied.length; i++) {
      final row = applied[i];
      final version = (row['version'] as num).toInt();
      final migration = sorted[i];
      if (migration.version != version) {
        throw MigrationStateException(
            'السجل يحتوي v$version بالمكان ${i + 1} بينما المتوقع v${migration.version}');
      }
      final expected = await migration.checksum();
      if ('${row['checksum']}' != expected) {
        throw MigrationChecksumMismatch(
            version: version,
            expected: expected,
            actual: '${row['checksum']}');
      }
    }

    final fromVersion =
        applied.isEmpty ? 0 : (applied.last['version'] as num).toInt();
    final newlyApplied = <int>[];
    for (final migration in sorted.skip(applied.length)) {
      final checksum = await migration.checksum();
      await db.transaction((txn) async {
        await migration.apply(txn);
        await txn.insert(table, {
          'version': migration.version,
          'name': migration.name,
          'checksum': checksum,
          'applied_at': DateTime.now().toUtc().toIso8601String(),
        });
        await txn.execute('PRAGMA user_version = ${migration.version}');
      });
      newlyApplied.add(migration.version);
    }

    return MigrationReport(
      fromVersion: fromVersion,
      toVersion: newlyApplied.isEmpty ? fromVersion : newlyApplied.last,
      applied: newlyApplied,
    );
  }
}
