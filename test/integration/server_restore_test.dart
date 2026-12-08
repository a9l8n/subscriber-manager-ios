// استعادة نسخة إلى قاعدة السيرفر المشفّرة: هوية الوكيل، البصمة المالية،
// عدم إعادة الإرسال، ودور الاحتياطي. مفاتيح وبيانات اختبار فقط.
@Tags(['integration'])
library;

import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:wakeel_app/data/backup/backup_format.dart';
import 'package:wakeel_app/data/backup/database_backup_service.dart';
import 'package:wakeel_app/data/backup/financial_integrity_fingerprint.dart';
import 'package:wakeel_app/data/backup/restore_service.dart';
import 'package:wakeel_app/data/crypto/key_manager.dart';
import 'package:wakeel_app/data/crypto/server_database_encryption.dart';
import 'package:wakeel_app/data/db/database.dart';
import 'package:wakeel_app/data/db/migration_catalog.dart';
import 'package:wakeel_app/data/db/migration_runner.dart';
import 'package:wakeel_app/server/role_control.dart';
import 'package:wakeel_app/server/server_cli.dart';
import 'package:wakeel_app/server/server_restore.dart';

const _phrase = 'عبارة-اختبار-طويلة-123';

void main() {
  late Directory dir;
  late String primary, standby;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('milano_restore_');
    primary = '${dir.path}${Platform.pathSeparator}primary.db';
    standby = '${dir.path}${Platform.pathSeparator}standby.db';
  });

  tearDown(() async {
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  });

  ServerDatabaseEncryption encryption(int seed) => ServerDatabaseEncryption(
      keys: DatabaseKeyService(MemoryKeyManager(), random: Random(seed)));

  Future<WakeelDatabase> prepare(
      ServerDatabaseEncryption value, String path, String agent) async {
    final database = await value.open(path);
    await MigrationRunner(db: database.db, migrations: kMigrations).run();
    await database.db.insert('api_identity', {
      'id': 1,
      'portal_account_id': agent,
      'agent_name': 'وكيل اختبار',
      'updated_at': '',
    });
    await ServerRoleController(
            db: database.db,
            instanceId: await ServerRoleController.machineIdFor(path))
        .initialize();
    return database;
  }

  /// نسخة من «الرئيسي» فيها دين ورسالة منتظرة.
  Future<({String envelope, String fingerprint})> takeBackup() async {
    final database = await prepare(encryption(1), primary, 'P-1');
    final db = database.db;
    await db.insert('subscribers', {
      'id': 'C-1',
      'portal_subscription_id': 'S-1',
      'username': 'u1',
      'name': 'مشترك اختبار',
      'phone': '9647700000001',
      'opening_debt': 25000,
      'ledger_adjust': 0,
      'ledger_version': 1,
      'legacy_debt': 0,
      'suspended': 0,
      'legacy_seq': 1,
      'raw_json': '{}',
      'created_at': '',
      'updated_at': '',
    });
    await db.insert('wa_outbox', {
      'op_id': 'm1',
      'kind': 'reminder',
      'payload_json': '{}',
      'status': 'queued',
      'rejected': 0,
      'created_at': '2026-01-10T00:00:00Z',
    });
    await db.insert('api_devices', {
      'device_id': 'dev_p',
      'name': 'جهاز شريك',
      'platform': 'test',
      'role': 'partner',
      'status': 'active',
      'created_at': '2026-01-10T00:00:00Z',
    });
    await db.insert('api_sessions', {
      'session_id': 'ses_p',
      'device_id': 'dev_p',
      'token_hash': 'h1',
      'role': 'partner',
      'created_at': '2026-01-10T00:00:00Z',
      'expires_at': '2099-01-01T00:00:00Z',
    });
    await db.insert('api_device_credentials', {
      'device_id': 'dev_p',
      'secret_hash': 'h2',
      'created_at': '2026-01-10T00:00:00Z',
      'last_used_at': '2026-01-10T00:00:00Z',
    });
    await db.insert('wa_state', {
      'key': 'dispatch_enabled',
      'value_json': 'true',
      'updated_at': '',
    });
    final fingerprint = await FinancialIntegrityFingerprint.hash(
        await FinancialIntegrityFingerprint.snapshot(db));
    final artifact = await DatabaseBackupService(
      db: db,
      passphrase: _phrase,
      context: const BackupContext(
          agentId: 'P-1', deviceId: 'dev', appVersion: 'test'),
    ).create();
    await database.close();
    return (envelope: artifact.envelopeJson, fingerprint: fingerprint);
  }

  test('استعادة على حاسبة جديدة: البصمة محفوظة ولا إرسال ولا كتابة', () async {
    final backup = await takeBackup();
    final target = encryption(2);

    await expectLater(
        ServerRestore(encryption: target).run(
            databasePath: standby,
            envelopeJson: backup.envelope,
            passphrase: _phrase),
        throwsA(isA<ServerRestoreRefused>()
            .having((e) => e.code, 'code', 'agent-required')));

    final result = await ServerRestore(encryption: target).run(
        databasePath: standby,
        envelopeJson: backup.envelope,
        passphrase: _phrase,
        agentId: 'P-1');
    expect(result.standby, isTrue);
    expect(result.heldMessages, 1);
    expect(await ServerDatabaseEncryption.inspect(standby),
        ServerDatabaseState.encrypted);

    final database = await target.open(standby);
    final db = database.db;
    expect(
        await FinancialIntegrityFingerprint.hash(
            await FinancialIntegrityFingerprint.snapshot(db)),
        backup.fingerprint);
    expect((await db.query('wa_outbox')).single['status'], 'needs_review');
    expect(
        (await db.query('wa_state', where: "key = 'dispatch_enabled'"))
            .single['value_json'],
        'false');
    final role = await ServerRoleController(
            db: db,
            instanceId: await ServerRoleController.machineIdFor(standby))
        .read();
    expect(role.role, 'backup');
    expect(role.writable, isFalse);
    // النسخة لا تعيد دخول أي جهاز.
    expect((await db.query('api_sessions')).single['revoked_at'], isNotNull);
    expect(await db.query('api_device_credentials'), isEmpty);
    await database.close();
  });

  test('قاعدة مرتبطة بوكيل آخر لا تُستبدل', () async {
    final backup = await takeBackup();
    final target = encryption(3);
    await (await prepare(target, standby, 'P-2')).close();

    for (final agent in [null, 'P-1']) {
      await expectLater(
          ServerRestore(encryption: target).run(
              databasePath: standby,
              envelopeJson: backup.envelope,
              passphrase: _phrase,
              agentId: agent,
              allowOlder: true),
          throwsA(anyOf(isA<ServerRestoreRefused>(),
              isA<BackupOwnershipMismatch>())));
    }
    final database = await target.open(standby);
    expect((await database.db.query('api_identity')).single['portal_account_id'],
        'P-2');
    expect(await database.db.query('subscribers'), isEmpty);
    await database.close();
  });

  test('عبارة خاطئة لا تغيّر شيئاً، وعلامة استعادة ناقصة تمنع التشغيل',
      () async {
    final backup = await takeBackup();
    final target = encryption(4);
    await expectLater(
        ServerRestore(encryption: target).run(
            databasePath: standby,
            envelopeJson: backup.envelope,
            passphrase: 'عبارة-خاطئة-تماماً-999',
            agentId: 'P-1'),
        throwsA(anything));
    expect(await File(standby).exists(), isFalse);

    await File(ServerDatabaseEncryption.restoreMarkerPathFor(standby))
        .writeAsString('x');
    await expectLater(
        target.open(standby), throwsA(isA<ServerEncryptionStateException>()));
  });

  test('هدف غير مشفّر لا يُستبدل ولا يتغير', () async {
    final backup = await takeBackup();
    final target = encryption(2);
    await target.keys.loadOrCreateKey();
    final plain = await openDatabase(standby, singleInstance: false);
    await plain.execute('CREATE TABLE t (x INTEGER)');
    await plain.close();
    final before = await File(standby).readAsBytes();

    await expectLater(
        ServerRestore(encryption: target).run(
            databasePath: standby,
            envelopeJson: backup.envelope,
            passphrase: _phrase,
            agentId: 'P-1'),
        throwsA(isA<ServerRestoreRefused>()
            .having((e) => e.code, 'code', 'plaintext-target')));
    expect(await File(standby).readAsBytes(), before);
  });

  test('أمر الاستعادة يتطلب تأكيداً صريحاً', () {
    ServerCliCommand parse(List<String> args) =>
        parseServerCli(args, defaultDatabasePath: 'db', environment: const {});
    expect(() => parse(['--restore-backup', 'f']),
        throwsA(isA<ServerCliUsageException>()));
    expect(() => parse(['--confirm-restore']),
        throwsA(isA<ServerCliUsageException>()));
    final config = (parse([
      '--restore-backup',
      'f',
      '--confirm-restore',
      '--agent',
      'P-1'
    ]) as ServerCliRun)
        .config;
    expect(config.restoreBackupPath, 'f');
    expect(config.restoreAgent, 'P-1');
  });

  test('حمولة قديمة نصية تُرفض قبل كتابة أي ملف إلا بطلب صريح', () async {
    final taken = await takeBackup();
    final opened = await BackupEnvelopeV2.open(taken.envelope, _phrase);
    final manifest = BackupManifest.fromJson(opened.manifest.toJson()
      ..remove('databaseEncryption')
      ..remove('databaseSalt'));
    final legacy = await BackupEnvelopeV2.seal(
        databaseBytes: opened.databaseBytes,
        manifest: manifest,
        passphrase: _phrase);
    final target = '${dir.path}${Platform.pathSeparator}legacy.db';
    Future<void> restore({required bool allow}) =>
        ServerRestore(encryption: encryption(2)).run(
            databasePath: target,
            envelopeJson: legacy,
            passphrase: _phrase,
            agentId: 'P-1',
            allowLegacyPayload: allow);

    await expectLater(
        restore(allow: false),
        throwsA(isA<ServerRestoreRefused>()
            .having((e) => e.code, 'code', 'legacy-payload')));
    expect(await File(target).exists(), isFalse);
    expect(await File('$target.restore-staging').exists(), isFalse);
    // بالطلب الصريح تتجاوز الرفض (وهذه البايتات ليست نصية فتفشل لاحقاً).
    await expectLater(restore(allow: true),
        throwsA(isNot(isA<ServerRestoreRefused>())));
    expect(await File(target).exists(), isFalse);
  });

  test('نسخة بمخطط أقدم تُرحَّل ثم تُستعاد ببصمتها المالية نفسها', () async {
    final value = encryption(1);
    final old = await value.open(primary);
    await MigrationRunner(
            db: old.db,
            migrations: kMigrations
                .where((m) => m.version <= RestoreService.oldestRestorableSchema)
                .toList())
        .run();
    await old.db.insert('api_identity', {
      'id': 1,
      'portal_account_id': 'P-1',
      'agent_name': 'وكيل اختبار',
      'updated_at': '',
    });
    await old.db.insert('subscribers', {
      'id': 'C-1',
      'portal_subscription_id': 'S-1',
      'username': 'u1',
      'name': 'مشترك اختبار',
      'phone': '9647700000001',
      'opening_debt': 25000,
      'ledger_adjust': 0,
      'ledger_version': 1,
      'legacy_debt': 0,
      'suspended': 0,
      'legacy_seq': 1,
      'raw_json': '{}',
      'created_at': '',
      'updated_at': '',
    });
    final fingerprint = await FinancialIntegrityFingerprint.hash(
        await FinancialIntegrityFingerprint.snapshot(old.db));
    final artifact = await DatabaseBackupService(
      db: old.db,
      passphrase: _phrase,
      context: const BackupContext(
          agentId: 'P-1', deviceId: 'dev', appVersion: 'test'),
    ).create();
    expect(artifact.manifest.schemaVersion,
        RestoreService.oldestRestorableSchema);
    await old.close();

    final target = encryption(2);
    await ServerRestore(encryption: target).run(
        databasePath: standby,
        envelopeJson: artifact.envelopeJson,
        passphrase: _phrase,
        agentId: 'P-1');

    final database = await target.open(standby);
    final db = database.db;
    expect(
        (await db.rawQuery('SELECT MAX(version) AS v FROM schema_migrations'))
            .single['v'],
        kMigrations.last.version);
    expect(
        await FinancialIntegrityFingerprint.hash(
            await FinancialIntegrityFingerprint.snapshot(db)),
        fingerprint);
    expect((await db.query('subscribers')).single['opening_debt'], 25000);
    await database.close();
  });
}
