// R07: لا تُترك قاعدة staging نصية دائمة — الحمولة وstaging مشفّران بـSQLCipher.
@Tags(['integration'])
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:wakeel_app/data/backup/backup_format.dart';
import 'package:wakeel_app/data/backup/database_backup_service.dart';
import 'package:wakeel_app/data/backup/restore_service.dart';
import 'package:wakeel_app/data/crypto/database_cipher.dart';
import 'package:wakeel_app/data/crypto/encrypted_database_migration.dart';
import 'package:wakeel_app/data/crypto/key_manager.dart';
import 'package:wakeel_app/data/db/database.dart';
import 'package:wakeel_app/data/db/migration_catalog.dart';
import 'package:wakeel_app/data/db/migration_runner.dart';

import '../support/financial_fixtures.dart';
import '../support/relational_env.dart';
import '../support/relational_fixture_seeder.dart';

const String _passphrase = 'synthetic backup passphrase';
const String _agent = 'agent-synthetic-1';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late RelationalEnv env;
  setUp(() async {
    env = RelationalEnv();
    await env.setUp();
    await env.seed(financialFixtures['local_ledger']!());
  });
  tearDown(() => env.tearDown());

  String path(String name) => '${env.dir.path}${Platform.pathSeparator}$name';

  DatabaseBackupService backup({String device = 'device-A'}) =>
      DatabaseBackupService(
        db: env.db,
        passphrase: _passphrase,
        context: BackupContext(
            agentId: _agent, deviceId: device, appVersion: 'test'),
      );

  /// يفك كل ملفات [entities] كنص متسامح ويؤكد غياب العلامة.
  void expectNoMarker(Iterable<FileSystemEntity> entities, String marker,
      {String where = ''}) {
    for (final entity in entities) {
      if (entity is! File) continue;
      final text = utf8.decode(entity.readAsBytesSync(), allowMalformed: true);
      expect(text, isNot(contains(marker)),
          reason: 'تسرّبت العلامة النصية إلى ${entity.path} $where');
    }
  }

  test('نسخ قاعدة مشفّرة: لا أثر نصي للعلامة في المؤقتات أثناء الإنشاء وبعده',
      () async {
    const marker = 'R07-SYNTHETIC-MARKER-BACKUP';
    final plainPath = path('marker-source-plain.db');
    final source = await WakeelDatabase.open(path: plainPath);
    await MigrationRunner(db: source.db, migrations: kMigrations).run();
    await seedRelationalState(
        source.db, financialFixtures['local_ledger']!());
    await source.db.insert('settings', {
      'key': 'marker',
      'value_json': jsonEncode(marker),
      'updated_at': 'now',
    });
    await source.close();

    final cipher = SqlCipherDatabaseCipher(factory: databaseFactory);
    final deviceKey = DatabaseKeyService(MemoryKeyManager()).generateKey();
    final encryptedPath = path('marker-source-enc.db');
    await EncryptedDatabaseMigration(
      cipher: cipher,
      keyService: DatabaseKeyService(MemoryKeyManager(deviceKey)),
      migrations: kMigrations,
    ).run(plaintextPath: plainPath, encryptedPath: encryptedPath);

    final encryptedDb =
        await cipher.openEncrypted(encryptedPath, key: deviceKey);
    try {
      final temp = Directory(path('marker-backup-temp'))..createSync();
      var stagedScans = 0;
      final artifact = await DatabaseBackupService(
        db: encryptedDb,
        passphrase: _passphrase,
        context: const BackupContext(
            agentId: _agent, deviceId: 'device-A', appVersion: 'test'),
        tempDirectory: temp,
        cipher: cipher,
        databaseKey: deviceKey,
      ).create(onStage: (stage) {
        stagedScans++;
        expectNoMarker(temp.listSync(recursive: true), marker,
            where: 'عند $stage');
      });
      expect(stagedScans, greaterThan(0));
      expectNoMarker(temp.listSync(recursive: true), marker, where: 'بعد الإنشاء');
      expect(temp.listSync(), isEmpty);
      expect(artifact.envelopeJson, isNot(contains(marker)));
      expect(artifact.manifest.hasEncryptedDatabase, isTrue);
    } finally {
      await encryptedDb.close();
    }
  });

  test('استعادة إلى هدف مشفّر: staging والمرشّح والهدف بلا علامة نصية', () async {
    const marker = 'R07-SYNTHETIC-MARKER-RESTORE';
    await env.db.insert('settings', {
      'key': 'marker',
      'value_json': jsonEncode(marker),
      'updated_at': 'now',
    });
    final artifact = await backup().create();
    expect(artifact.envelopeJson, isNot(contains(marker)));

    final cipher = SqlCipherDatabaseCipher(factory: databaseFactory);
    final targetKey = DatabaseKeyService(MemoryKeyManager()).generateKey();
    final target = path('marker-target.db');
    final staging = path('marker-staging.db');
    final scanned = <String>[];

    void scan() {
      for (final entity in env.dir.listSync()) {
        if (entity is! File) continue;
        final name = entity.uri.pathSegments.last;
        if (name.endsWith('.restore.lock') ||
            name.endsWith('.restore.intent')) {
          continue; // ملفات تنسيق صغيرة (طابع زمني) مقفلة أثناء العملية.
        }
        if (name.startsWith('marker-staging') ||
            name.startsWith('marker-target') ||
            name.contains('restore-candidate')) {
          scanned.add(entity.path);
          expectNoMarker([entity], marker);
        }
      }
    }

    final service = RestoreService(
      targetPath: target,
      stagingPath: staging,
      currentAgentId: _agent,
      cipher: cipher,
      databaseKey: targetKey,
      onPhase: (phase) async => scan(),
    );
    final verified = await service.verify(
        envelopeJson: artifact.envelopeJson, passphrase: _passphrase);
    expect(verified.stagingKey, isNotNull);
    scan();

    final outcome = await service.commit(verified, authorized: true);
    expect(outcome.committed, isTrue);
    scan();
    expect(scanned, isNotEmpty);

    // البيانات موجودة منطقياً داخل الهدف المشفّر فقط.
    final db = await cipher.openEncrypted(target, key: targetKey);
    try {
      expect(await db.query('settings', where: "key = 'marker'"), hasLength(1));
      expect(await db.rawQuery('PRAGMA integrity_check'), [
        {'integrity_check': 'ok'}
      ]);
    } finally {
      await db.close();
    }
    final plain = await openDatabase(target, singleInstance: false);
    await expectLater(
        plain.query('settings'), throwsA(isA<DatabaseException>()));
    await plain.close();
  });

  test('الحمولات القديمة النصية ما زالت تُستعاد (توافق خلفي)', () async {
    final artifact = await backup().create();
    final plainPath = path('legacy-plain.db');
    await env.db.rawQuery(
        "VACUUM INTO '${plainPath.replaceAll("'", "''")}'");
    final plainBytes = await File(plainPath).readAsBytes();

    // مغلف قديم: نفس manifest بلا حقول التشفير الداخلي.
    final manifestJson = artifact.manifest.toJson()
      ..remove('databaseEncryption')
      ..remove('databaseSalt');
    final legacyManifest = BackupManifest.fromJson(manifestJson);
    expect(legacyManifest.hasEncryptedDatabase, isFalse);
    final legacyEnvelope = await BackupEnvelopeV2.seal(
      databaseBytes: Uint8List.fromList(plainBytes),
      manifest: legacyManifest,
      passphrase: _passphrase,
    );

    final target = path('legacy-target.db');
    await env.db.rawQuery(
        "VACUUM INTO '${target.replaceAll("'", "''")}'");
    final staging = path('legacy-staging.db');
    final service = RestoreService(
        targetPath: target, stagingPath: staging, currentAgentId: _agent);
    final verified = await service.verify(
        envelopeJson: legacyEnvelope, passphrase: _passphrase);
    // حمولة قديمة = staging نصي؛ يبقى بنداً مفتوحاً في R07 حتى تُستهلك كل
    // النسخ القديمة، لكن الاستعادة نفسها محفوظة التوافق.
    expect(verified.stagingKey, isNull);
    final outcome = await service.commit(verified, authorized: true);
    expect(outcome.committed, isTrue);
  });
}
