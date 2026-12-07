// M8: أساس التشفير وإدارة المفاتيح. لا يدّعي تشفيراً غير مُثبت:
// - يفحص محرك SQLCipher الحقيقي (PRAGMA cipher_version).
// - يثبت أن القاعدة الحالية غير مشفرة (تسريب نصي).
// - يختبر منطق الهجرة والتحقق والتراجع بمحرك اختباري صريح غير مشفّر.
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
import 'package:wakeel_app/services/cloud_backup_envelope.dart';
import 'package:wakeel_app/services/ftth_api.dart';

import '../support/financial_fingerprint.dart';
import '../support/financial_fixtures.dart';
import '../support/relational_fixture_seeder.dart';

int _appSeq = 0;

Future<AppState> _newApp() async {
  final app = AppState.forTest(
    api: FtthApi(client: MockClient((_) async => http.Response('{}', 404))),
    dbName: 'm8_app_${DateTime.now().microsecondsSinceEpoch}_${_appSeq++}.db',
  );
  app.notifier = (id, title, body, {String payload = ''}) async {};
  await app.loadLocal();
  return app;
}

Future<Map<String, dynamic>> _fingerprintOfPath(String path) async {
  final db = await openDatabase(path, singleInstance: false);
  try {
    final projected =
        await ReadSession.run(db, const LegacyStateProjector().project);
    final app = await _newApp();
    await app.importBackup(projected, merge: false);
    return captureFinancialFingerprint(app);
  } finally {
    await db.close();
  }
}

/// محرك اختباري صريح: **ليس تشفيراً**. يفتح SQLite عادياً ويتحقق من مفتاح
/// متوقع في ملف جانبي لمحاكاة مسار رفض المفتاح فقط.
class _PlaintextTestCipher implements DatabaseCipher {
  @override
  String get name => 'TEST-ONLY-PLAINTEXT-NOT-ENCRYPTION';

  @override
  Future<bool> isEncryptionAvailable() async => true;

  @override
  Future<Database> openEncrypted(String path, {required List<int> key}) async {
    if (key.length != DatabaseKeyService.keyLength) {
      throw DatabaseKeyFormatException('طول المفتاح ${key.length}');
    }
    final marker = File('$path.keytest');
    final hex = DatabaseKeyService.hex(key);
    if (await marker.exists()) {
      if (await marker.readAsString() != hex) {
        throw const DatabaseWrongKeyException('مفتاح مختلف (محاكاة اختبارية)');
      }
    } else {
      await marker.writeAsString(hex);
    }
    return openDatabase(path,
        options: OpenDatabaseOptions(singleInstance: false));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory dir;
  late String work;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('wakeel_m8_');
    work = dir.path;
  });
  tearDown(() async {
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  });

  String path(String name) => '$work${Platform.pathSeparator}$name';

  Future<String> seedSource(String name) async {
    final sourcePath = path(name);
    final wakeel = await WakeelDatabase.open(path: sourcePath);
    await MigrationRunner(db: wakeel.db, migrations: kMigrations).run();
    await seedRelationalState(
        wakeel.db, financialFixtures['local_ledger']!());
    await wakeel.close();
    return sourcePath;
  }

  test('فحص محرك حقيقي: SQLCipher متاح ويُفتح به', () async {
    final cipher = SqlCipherDatabaseCipher(factory: databaseFactory);
    expect(await cipher.isEncryptionAvailable(), isTrue,
        reason: 'SQLCipher غير متاح في هذه البيئة');
    final key = DatabaseKeyService(MemoryKeyManager()).generateKey();
    final target = path('enc.db');
    final db = await cipher.openEncrypted(target, key: key);
    await db.execute('CREATE TABLE probe (v TEXT)');
    await db.insert('probe', {'v': 'x'});
    await db.close();
    expect(File(target).existsSync(), isTrue);

    // المفتاح الخاطئ لا يفتح.
    await expectLater(
      cipher.openEncrypted(target,
          key: DatabaseKeyService(MemoryKeyManager()).generateKey()),
      throwsA(isA<DatabaseWrongKeyException>()),
    );
  });

  test('إثبات أن القاعدة الحالية غير مشفرة (تسريب نصي)', () async {
    final dbPath = path('plain.db');
    final wakeel = await WakeelDatabase.open(path: dbPath);
    await MigrationRunner(db: wakeel.db, migrations: kMigrations).run();
    await wakeel.db.insert('subscribers', {
      'id': 'leak-1',
      'name': 'SYNTHETIC-SENSITIVE-NAME',
      'phone': '07700000000',
      'legacy_seq': 0,
      'raw_json': '{}',
      'created_at': '',
      'updated_at': '',
    });
    await wakeel.db.insert('settings', {
      'key': 'leakSetting',
      'value_json': '"SYNTHETIC-LEAK-VALUE"',
      'updated_at': 'now',
    });
    final walFile = File('$dbPath-wal');
    final walText = await walFile.exists()
        ? utf8.decode(await walFile.readAsBytes(), allowMalformed: true)
        : '';
    final dbOpenText =
        utf8.decode(await File(dbPath).readAsBytes(), allowMalformed: true);
    await wakeel.close();
    final dbClosedText =
        utf8.decode(await File(dbPath).readAsBytes(), allowMalformed: true);

    final combined = '$walText\n$dbOpenText\n$dbClosedText';
    expect(combined, contains('SYNTHETIC-SENSITIVE-NAME'));
    expect(combined, contains('SYNTHETIC-LEAK-VALUE'));
  });

  test('المفتاح: غياب المفتاح لا يحذف القاعدة', () async {
    final dbPath = path('keep.db');
    await File(dbPath).writeAsString('synthetic-db-placeholder');
    final service = DatabaseKeyService(MemoryKeyManager());
    await expectLater(
        service.requireExistingKey(), throwsA(isA<DatabaseKeyUnavailable>()));
    expect(await File(dbPath).exists(), isTrue);
  });

  test('مفتاح النسخ الاحتياطي منفصل عن مفتاح القاعدة', () async {
    final dbKey = DatabaseKeyService(MemoryKeyManager()).generateKey();
    const passphrase = 'correct horse battery staple';
    final plain = jsonEncode({
      'version': 1,
      'customers': <Object>[],
      'transactions': <Object>[],
      'settings': {'marker': 'recovered'},
    });
    final envelope = await CloudBackupEnvelope.seal(
      plain,
      passphrase,
      version: 'test',
      now: DateTime.utc(2026, 1, 1),
    );
    expect(envelope, isNot(contains(DatabaseKeyService.hex(dbKey))));
    final opened = await CloudBackupEnvelope.open(envelope, passphrase);
    expect((jsonDecode(opened) as Map)['settings']['marker'], 'recovered');
    // جهاز جديد: مفتاح قاعدة مختلف لا يمنع الاستعادة بعبارة النسخة.
    final newDeviceKey = DatabaseKeyService(MemoryKeyManager()).generateKey();
    expect(newDeviceKey, isNot(equals(dbKey)));
  });

  test('هجرة كاملة (محرك اختباري) مع مطابقة الأعداد والبصمة الذهبية', () async {
    final source = await seedSource('source.db');
    final target = path('encrypted.db');
    final key = DatabaseKeyService(MemoryKeyManager()).generateKey();
    final migration = EncryptedDatabaseMigration(
      cipher: _PlaintextTestCipher(),
      keyService: DatabaseKeyService(MemoryKeyManager(key)),
      migrations: kMigrations,
    );
    final result =
        await migration.run(plaintextPath: source, encryptedPath: target);
    expect(result.rowCounts, isNotEmpty);
    expect(File(target).existsSync(), isTrue);
    expect(File('$target.partial').existsSync(), isFalse);

    // المحرك الاختباري ليس تشفيراً: الملف الهدف نصي صريح.
    final targetText =
        utf8.decode(await File(target).readAsBytes(), allowMalformed: true);
    expect(targetText, contains('مشترك تجريبي 1'));

    final golden = Map<String, dynamic>.from(jsonDecode(File(
            'test/fixtures/financial_fingerprints.golden.json')
        .readAsStringSync()) as Map);
    final sourceFp = await _fingerprintOfPath(source);
    final targetFp = await _fingerprintOfPath(target);
    expect(financialDiff(sourceFp, targetFp), isEmpty);
    expect(financialDiff(golden['local_ledger'], targetFp), isEmpty);
  });

  test('انقطاع أثناء الهجرة: المصدر سليم والجزئي محفوظ ثم يُستأنف', () async {
    final source = await seedSource('source.db');
    final target = path('encrypted.db');
    final key = DatabaseKeyService(MemoryKeyManager()).generateKey();
    final before = await File(source).readAsBytes();

    final migration = EncryptedDatabaseMigration(
      cipher: _PlaintextTestCipher(),
      keyService: DatabaseKeyService(MemoryKeyManager(key)),
      migrations: kMigrations,
    );
    await expectLater(
      migration.run(
        plaintextPath: source,
        encryptedPath: target,
        onStage: (stage, counts) async {
          if (stage == 'copied') throw StateError('انقطاع مُحاكى');
        },
      ),
      throwsStateError,
    );
    expect(await File(source).readAsBytes(), before);
    expect(File(target).existsSync(), isFalse);
    expect(File('$target.partial').existsSync(), isTrue,
        reason: 'حُذف الملف الجزئي عند الفشل');

    final resumed =
        await migration.run(plaintextPath: source, encryptedPath: target);
    expect(resumed.rowCounts, isNotEmpty);
    expect(File(target).existsSync(), isTrue);
    expect(await File(source).readAsBytes(), before);
    final stale = dir
        .listSync()
        .where((e) => e.path.contains('$target.partial.stale-'))
        .toList();
    expect(stale, isNotEmpty, reason: 'لم يُحفظ الجزئي السابق');
  });

  test('فشل التحقق بعد النسخ: المصدر سليم والهدف النهائي غير موجود', () async {
    final source = await seedSource('source.db');
    final target = path('encrypted.db');
    final key = DatabaseKeyService(MemoryKeyManager()).generateKey();
    final before = await File(source).readAsBytes();
    final migration = EncryptedDatabaseMigration(
      cipher: _PlaintextTestCipher(),
      keyService: DatabaseKeyService(MemoryKeyManager(key)),
      migrations: kMigrations,
    );
    await expectLater(
      migration.run(
        plaintextPath: source,
        encryptedPath: target,
        onStage: (stage, counts) async {
          // تلاعب مقصود بعد النسخ وقبل التحقق → يجب أن يفشل.
          final db = await openDatabase('$target.partial',
              options: OpenDatabaseOptions(singleInstance: false));
          await db.delete('transactions',
              where: 'rowid = (SELECT MIN(rowid) FROM transactions)');
          await db.close();
        },
      ),
      throwsStateError,
    );
    expect(await File(source).readAsBytes(), before);
    expect(File(target).existsSync(), isFalse);
    expect(File('$target.partial').existsSync(), isTrue);
  });

  test('مفتاح خاطئ: يُرفض ولا يمس المصدر', () async {
    final source = await seedSource('source.db');
    final target = path('encrypted.db');
    final right = DatabaseKeyService(MemoryKeyManager()).generateKey();
    final wrong = DatabaseKeyService(MemoryKeyManager()).generateKey();
    await File('$target.partial.keytest')
        .writeAsString(DatabaseKeyService.hex(right));
    final before = await File(source).readAsBytes();

    final migration = EncryptedDatabaseMigration(
      cipher: _PlaintextTestCipher(),
      keyService: DatabaseKeyService(MemoryKeyManager(wrong)),
      migrations: kMigrations,
    );
    await expectLater(
      migration.run(plaintextPath: source, encryptedPath: target),
      throwsA(isA<DatabaseWrongKeyException>()),
    );
    expect(await File(source).readAsBytes(), before);
    expect(File(target).existsSync(), isFalse);
  });
}
