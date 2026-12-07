// M8/R08: تحقق فعلي من SQLCipher (وليس PRAGMA key فقط):
// cipher_version غير فارغ، مفتاح صحيح/خاطئ، رفض SQLite العادي، لا تسريب نصي،
// وهجرة حقيقية من قاعدة نصية إلى مشفرة مع بصمة ذهبية.
@Tags(['integration'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:wakeel_app/data/access/read_session.dart';
import 'package:wakeel_app/data/adapters/legacy_state_projector.dart';
import 'package:wakeel_app/data/crypto/database_cipher.dart';
import 'package:wakeel_app/data/crypto/encrypted_database_migration.dart';
import 'package:wakeel_app/data/crypto/key_manager.dart';
import 'package:wakeel_app/data/db/database.dart';
import 'package:wakeel_app/data/db/migration_catalog.dart';
import 'package:wakeel_app/data/db/migration_runner.dart';
import 'package:wakeel_app/services/app_state.dart';
import 'package:wakeel_app/services/ftth_api.dart';

import '../support/financial_fingerprint.dart';
import '../support/financial_fixtures.dart';
import '../support/relational_fixture_seeder.dart';

int _appSeq = 0;

Future<AppState> _newApp() async {
  final app = AppState.forTest(
    api: FtthApi(client: MockClient((_) async => http.Response('{}', 404))),
    dbName: 'r08_app_${DateTime.now().microsecondsSinceEpoch}_${_appSeq++}.db',
  );
  app.notifier = (id, title, body, {String payload = ''}) async {};
  await app.loadLocal();
  return app;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory dir;
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('wakeel_r08_');
  });
  tearDown(() async {
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  });

  String p(String name) => '${dir.path}${Platform.pathSeparator}$name';

  test('SQLCipher فعلي: cipher_version غير فارغ', () async {
    final version = await SqlCipherRuntime.cipherVersion(databaseFactory);
    // ignore: avoid_print
    print('CIPHER_VERSION=$version');
    expect(version, isNotNull);
    expect(version, isNotEmpty);
  });

  test('مصنع قاعدة التطبيق (WakeelDatabase) يعمل على محرك SQLCipher', () async {
    final path = p('app-factory.db');
    final wakeel = await WakeelDatabase.open(path: path);
    try {
      final version = await wakeel.db.rawQuery('PRAGMA cipher_version');
      expect(version, isNotEmpty);
      // ignore: avoid_print
      print('FACTORY_CIPHER=${version.first.values.first}');
      // ملاحظة: WakeelDatabase لا يضع مفتاحاً بعد؛ إثبات المحرك لا التشفير.
    } finally {
      await wakeel.close();
    }
  });

  test('مسح كل ملفات مجلد القاعدة المشفرة: لا نص حساس', () async {
    final cipher = SqlCipherDatabaseCipher(factory: databaseFactory);
    final key = DatabaseKeyService(MemoryKeyManager()).generateKey();
    final path = p('scan.db');
    final db = await cipher.openEncrypted(path, key: key);
    await db.execute('CREATE TABLE t (v TEXT)');
    await db.insert('t', {'v': 'SYNTHETIC-DIR-SCAN-MARKER'});

    Future<void> scan() async {
      for (final entity in dir.listSync(recursive: true)) {
        if (entity is! File) continue;
        final text =
            utf8.decode(await entity.readAsBytes(), allowMalformed: true);
        expect(text, isNot(contains('SYNTHETIC-DIR-SCAN-MARKER')),
            reason: entity.path);
      }
    }

    await scan(); // أثناء الفتح: db و-wal و-shm
    await db.close();
    await scan();
  });

  test('تجربة: ماذا ينتج VACUUM INTO من قاعدة مشفرة؟', () async {
    final cipher = SqlCipherDatabaseCipher(factory: databaseFactory);
    final key = DatabaseKeyService(MemoryKeyManager()).generateKey();
    final source = await cipher.openEncrypted(p('vsrc.db'), key: key);
    await source.execute('CREATE TABLE t (v TEXT)');
    await source.insert('t', {'v': 'M'});
    final out = p('vout.db');
    await source.rawQuery("VACUUM INTO '$out'");
    await source.close();

    var plainOk = false;
    try {
      final d = await openDatabase(out, singleInstance: false);
      await d.query('t');
      plainOk = true;
      await d.close();
    } catch (_) {}
    var keyOk = false;
    try {
      final d = await cipher.openEncrypted(out, key: key);
      await d.query('t');
      keyOk = true;
      await d.close();
    } catch (_) {}
    // VACUUM INTO يحافظ على تشفير المصدر بنفس مفتاحه: لهذا تحتاج النسخة
    // المحمولة تصديراً نصياً مؤقتاً ثم تشفيرها بعبارة المستخدم.
    expect(plainOk, isFalse);
    expect(keyOk, isTrue);
  });

  test('مفتاح صحيح يفتح، والخاطئ يُرفض، وSQLite العادي لا يفتح', () async {
    final cipher = SqlCipherDatabaseCipher(factory: databaseFactory);
    final key = DatabaseKeyService(MemoryKeyManager()).generateKey();
    final path = p('enc.db');

    final db = await cipher.openEncrypted(path, key: key);
    await db.execute('CREATE TABLE secrets (v TEXT)');
    await db.insert('secrets', {'v': 'SYNTHETIC-SQLCIPHER-SECRET'});
    await db.close();

    final reopened = await cipher.openEncrypted(path, key: key);
    expect((await reopened.query('secrets')).single['v'],
        'SYNTHETIC-SQLCIPHER-SECRET');
    await reopened.close();

    await expectLater(
      cipher.openEncrypted(path,
          key: DatabaseKeyService(MemoryKeyManager()).generateKey()),
      throwsA(isA<DatabaseWrongKeyException>()),
    );

    final plain = await openDatabase(path, singleInstance: false);
    await expectLater(
        plain.query('secrets'), throwsA(isA<DatabaseException>()));
    await plain.close();
  });

  test('لا تسريب نصي في ملف القاعدة المشفرة أو WAL', () async {
    final cipher = SqlCipherDatabaseCipher(factory: databaseFactory);
    final key = DatabaseKeyService(MemoryKeyManager()).generateKey();
    final path = p('leak.db');
    final db = await cipher.openEncrypted(path, key: key);
    await db.execute('CREATE TABLE t (v TEXT)');
    await db.insert('t', {'v': 'SYNTHETIC-PLAINTEXT-MARKER'});

    final wal = File('$path-wal');
    final walText = await wal.exists()
        ? utf8.decode(await wal.readAsBytes(), allowMalformed: true)
        : '';
    final openText =
        utf8.decode(await File(path).readAsBytes(), allowMalformed: true);
    await db.close();
    final closedText =
        utf8.decode(await File(path).readAsBytes(), allowMalformed: true);

    final combined = '$walText\n$openText\n$closedText';
    expect(combined, isNot(contains('SYNTHETIC-PLAINTEXT-MARKER')));
  });

  test('هجرة حقيقية نصي → مشفّر: الأعداد والبصمة الذهبية والمصدر محفوظ',
      () async {
    final sourcePath = p('plain.db');
    final source = await WakeelDatabase.open(path: sourcePath);
    await MigrationRunner(db: source.db, migrations: kMigrations).run();
    await seedRelationalState(
        source.db, financialFixtures['local_ledger']!());
    await source.close();
    final sourceBytes = await File(sourcePath).readAsBytes();

    final key = DatabaseKeyService(MemoryKeyManager()).generateKey();
    final cipher = SqlCipherDatabaseCipher(factory: databaseFactory);
    final targetPath = p('encrypted.db');
    final result = await EncryptedDatabaseMigration(
      cipher: cipher,
      keyService: DatabaseKeyService(MemoryKeyManager(key)),
      migrations: kMigrations,
    ).run(plaintextPath: sourcePath, encryptedPath: targetPath);

    expect(result.rowCounts, isNotEmpty);
    expect(await File(sourcePath).readAsBytes(), sourceBytes,
        reason: 'المصدر تغيّر');

    // لا يُفتح بـSQLite عادي.
    final plain = await openDatabase(targetPath, singleInstance: false);
    await expectLater(plain.rawQuery('SELECT * FROM subscribers'),
        throwsA(isA<DatabaseException>()));
    await plain.close();

    final encrypted = await cipher.openEncrypted(targetPath, key: key);
    try {
      final projected =
          await ReadSession.run(encrypted, const LegacyStateProjector().project);
      final app = await _newApp();
      await app.importBackup(projected, merge: false);
      final golden = Map<String, dynamic>.from(jsonDecode(File(
              'test/fixtures/financial_fingerprints.golden.json')
          .readAsStringSync()) as Map);
      final diff = financialDiff(
          golden['local_ledger'], captureFinancialFingerprint(app));
      expect(diff, isEmpty, reason: diff.take(20).join('\n'));
    } finally {
      await encrypted.close();
    }
  });
}
