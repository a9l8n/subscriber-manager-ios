// M1: ذرية الترحيلات، التحقق من البصمة، رفض المخطط الأحدث، والانقطاع والاستعادة.
@Tags(['integration'])
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:wakeel_app/data/db/database.dart';
import 'package:wakeel_app/data/db/migration.dart';
import 'package:wakeel_app/data/db/migration_runner.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late String dbPath;
  late Database db;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  Future<Database> openIndependent() => databaseFactory.openDatabase(
        dbPath,
        options: OpenDatabaseOptions(
          singleInstance: false,
          onConfigure: WakeelDatabase.configure,
        ),
      );

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('wakeel_m1_mig_');
    dbPath = '${tempDir.path}${Platform.pathSeparator}migrations.db';
    db = await openIndependent();
  });

  tearDown(() async {
    try {
      await db.close();
    } catch (_) {}
    try {
      await tempDir.delete(recursive: true);
    } catch (_) {}
  });

  Migration m1() => Migration(version: 1, name: 'one', statements: [
        'CREATE TABLE probe_one (id TEXT PRIMARY KEY)',
      ]);

  test('فشل ترحيل يتراجع كاملاً ثم يُستأنف بعد الإصلاح', () async {
    final bad = Migration(version: 2, name: 'two', statements: [
      'CREATE TABLE probe_two (id TEXT PRIMARY KEY)',
      'THIS IS NOT VALID SQL',
    ]);
    await expectLater(
      MigrationRunner(db: db, migrations: [m1(), bad]).run(),
      throwsA(isA<DatabaseException>()),
    );

    final applied = await db.query('schema_migrations');
    expect(applied, hasLength(1));
    expect((applied.single['version'] as num).toInt(), 1);
    final tablesAfterFailure = {
      for (final row in await db.rawQuery(
          "SELECT name FROM sqlite_master WHERE type='table'"))
        '${row['name']}',
    };
    expect(tablesAfterFailure, isNot(contains('probe_two')));
    expect(tablesAfterFailure, contains('probe_one'));

    final fixed = Migration(version: 2, name: 'two-fixed', statements: [
      'CREATE TABLE probe_two (id TEXT PRIMARY KEY)',
    ]);
    final report = await MigrationRunner(db: db, migrations: [m1(), fixed]).run();
    expect(report.applied, [2]);
    expect(report.toVersion, 2);
    expect(await db.rawQuery('PRAGMA user_version'), [
      {'user_version': 2}
    ]);
  });

  test('رفض تغيّر بصمة ترحيل مُطبَّق', () async {
    await MigrationRunner(db: db, migrations: [m1()]).run();
    final altered = Migration(version: 1, name: 'one', statements: [
      'CREATE TABLE probe_one (id TEXT PRIMARY KEY, extra TEXT)',
    ]);
    await expectLater(
      MigrationRunner(db: db, migrations: [altered]).run(),
      throwsA(isA<MigrationChecksumMismatch>()),
    );
    // لم يُطبَّق أي تغيير على المخطط.
    final columns = {
      for (final row in await db.rawQuery('PRAGMA table_info(probe_one)'))
        '${row['name']}',
    };
    expect(columns, {'id'});
  });

  test('رفض قاعدة أحدث من التطبيق', () async {
    await MigrationRunner(db: db, migrations: [m1()]).run();
    await db.insert('schema_migrations', {
      'version': 99,
      'name': 'future',
      'checksum': 'unknown',
      'applied_at': '2030-01-01T00:00:00Z',
    });
    await expectLater(
      MigrationRunner(db: db, migrations: [m1()]).run(),
      throwsA(isA<SchemaTooNewException>()),
    );
  });

  test('رفض فجوة في سجل الترحيلات', () async {
    await db.execute('''
      CREATE TABLE schema_migrations (
        version INTEGER PRIMARY KEY, name TEXT NOT NULL,
        checksum TEXT NOT NULL, applied_at TEXT NOT NULL)
    ''');
    final m2 = Migration(version: 2, name: 'two', statements: [
      'CREATE TABLE probe_two (id TEXT)',
    ]);
    await db.insert('schema_migrations', {
      'version': 2,
      'name': 'two',
      'checksum': await m2.checksum(),
      'applied_at': 'now',
    });
    await expectLater(
      MigrationRunner(db: db, migrations: [m1(), m2]).run(),
      throwsA(isA<MigrationStateException>()),
    );
  });

  test('انقطاع أثناء الترحيل لا يترك كتابة جزئية', () async {
    await MigrationRunner(db: db, migrations: const []).run();
    // محاكاة انقطاع: معاملة مفتوحة تُغلق بلا commit.
    await db.execute('BEGIN IMMEDIATE');
    await db.execute('CREATE TABLE crash_probe (id TEXT)');
    await db.insert('schema_migrations', {
      'version': 9,
      'name': 'crash',
      'checksum': 'x',
      'applied_at': 'now',
    });
    await db.close();
    db = await openIndependent();

    final tables = {
      for (final row in await db.rawQuery(
          "SELECT name FROM sqlite_master WHERE type='table'"))
        '${row['name']}',
    };
    expect(tables, isNot(contains('crash_probe')));
    expect(
        await db.query('schema_migrations',
            where: 'version = ?', whereArgs: [9]),
        isEmpty);
    expect(await db.rawQuery('PRAGMA integrity_check'), [
      {'integrity_check': 'ok'}
    ]);
  });
}
