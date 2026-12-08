// النسخة اليومية التلقائية: متوقفة افتراضياً، مرة باليوم، قابلة للاستعادة،
// ولا تحذف إلا بتفعيل صريح. بيانات ومفاتيح اختبار فقط.
@Tags(['integration'])
library;

import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:wakeel_app/data/backup/backup_queue.dart';
import 'package:wakeel_app/data/crypto/key_manager.dart';
import 'package:wakeel_app/data/crypto/server_database_encryption.dart';
import 'package:wakeel_app/data/db/database.dart';
import 'package:wakeel_app/data/db/migration_catalog.dart';
import 'package:wakeel_app/data/db/migration_runner.dart';
import 'package:wakeel_app/server/background_monitor.dart';
import 'package:wakeel_app/server/push/push_service.dart';
import 'package:wakeel_app/server/server_backups.dart';
import 'package:wakeel_app/server/server_cli.dart';
import 'package:wakeel_app/server/server_restore.dart';

const _phrase = 'عبارة-اختبار-طويلة-123';

void main() {
  late Directory dir;
  late String path;
  late ServerDatabaseEncryption encryption;
  late WakeelDatabase database;
  late DateTime now;
  String? phrase;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('milano_auto_backup_');
    path = '${dir.path}${Platform.pathSeparator}server.db';
    encryption = ServerDatabaseEncryption(
        keys: DatabaseKeyService(MemoryKeyManager(), random: Random(1)));
    database = await encryption.open(path);
    await MigrationRunner(db: database.db, migrations: kMigrations).run();
    await database.db.insert('api_identity', {
      'id': 1,
      'portal_account_id': 'P-1',
      'agent_name': 'وكيل اختبار',
      'updated_at': '',
    });
    now = DateTime.utc(2026, 3, 10, 9);
    phrase = _phrase;
  });

  tearDown(() async {
    await database.close();
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  });

  AutoBackup auto({bool applyRetention = false}) => AutoBackup(
        db: database.db,
        clock: () => now,
        passphrase: () async => phrase,
        applyRetention: applyRetention,
      );

  Future<List<File>> files() async {
    final folder = serverBackupDir(path);
    if (!await folder.exists()) return const [];
    return folder.list().where((e) => e is File).cast<File>().toList();
  }

  test('متوقفة بلا عبارة ولا تكتب أي ملف', () async {
    phrase = null;
    expect(await auto().run(), AutoBackupResult.disabled);
    phrase = '';
    expect(await auto().run(), AutoBackupResult.disabled);
    expect(await files(), isEmpty);
  });

  test('قاعدة بلا وكيل مرتبط لا تُنسخ (نسختها غير قابلة للاستعادة)', () async {
    await database.db.delete('api_identity');
    expect(await auto().run(), AutoBackupResult.notBound);
    expect(await files(), isEmpty);
  });

  test('نسخة واحدة لكل يوم بغدادي، حتى بعد إعادة التشغيل', () async {
    expect(await auto().run(), AutoBackupResult.created);
    now = now.add(const Duration(hours: 5));
    // كائن جديد يحاكي إعادة تشغيل السيرفر.
    expect(await auto().run(), AutoBackupResult.notDue);
    expect(await files(), hasLength(1));
    // 21:00 UTC = منتصف ليل بغداد.
    now = DateTime.utc(2026, 3, 10, 21, 1);
    expect(await auto().run(), AutoBackupResult.created);
    expect(await files(), hasLength(2));
  });

  test('نسخة تالفة لا تُحسب فتؤخذ غيرها', () async {
    final service = auto();
    expect(await service.run(), AutoBackupResult.created);
    await serverBackupFile(path, service.lastBackupId!).writeAsString('x');
    now = now.add(const Duration(minutes: 1));
    expect(await service.run(), AutoBackupResult.created);
  });

  test('الفشل لا يتكرر كل دورة ويُسجَّل نوعه فقط', () async {
    phrase = 'قصيرة';
    final service = auto();
    expect(await service.run(), AutoBackupResult.failed);
    expect(service.lastError, 'BackupFormatException');
    now = now.add(const Duration(minutes: 1));
    expect(await service.run(), AutoBackupResult.backingOff);
    phrase = _phrase;
    now = now.add(const Duration(hours: 1));
    expect(await service.run(), AutoBackupResult.created);
    expect(service.lastError, isNull);
  });

  test('الحذف وفق السياسة لا يجري إلا بتفعيل صريح', () async {
    Future<void> manyDays(AutoBackup service) async {
      for (var day = 0; day < 17; day++) {
        now = DateTime.utc(2026, 3, 2 + day, 9);
        expect(await service.run(), AutoBackupResult.created);
      }
    }

    await manyDays(auto());
    expect(await files(), hasLength(17));
    final before = await files();
    now = DateTime.utc(2026, 3, 20, 9);
    expect(await auto(applyRetention: true).run(), AutoBackupResult.created);
    final after = await files();
    expect(after.length, lessThan(before.length + 1));
    final audited = await database.db.query('api_audit_log',
        where: "action = 'backup.retention_delete'");
    expect(audited, isNotEmpty);
    expect(audited.first['actor'], AutoBackup.actor);
  });

  test('النسخة التلقائية تُستعاد بأمر الاستعادة نفسه', () async {
    final service = auto();
    expect(await service.run(), AutoBackupResult.created);
    final envelope =
        await serverBackupFile(path, service.lastBackupId!).readAsString();
    final target = '${dir.path}${Platform.pathSeparator}restored.db';
    await ServerRestore(encryption: encryption).run(
        databasePath: target,
        envelopeJson: envelope,
        passphrase: _phrase,
        agentId: 'P-1');
    final restored = await encryption.open(target);
    try {
      final identity = await restored.db.query('api_identity');
      expect(identity.single['portal_account_id'], 'P-1');
    } finally {
      await restored.close();
    }
  });

  test('الدورة الخلفية ترفع إشعار النتيجة، ولا تنسخ على غير الكاتب', () async {
    var writable = false;
    await database.db.insert('api_devices', {
      'device_id': 'd1',
      'name': 'd1',
      'platform': 'test',
      'role': 'manager',
      'status': 'active',
      'created_at': now.toIso8601String(),
    });
    await PushService(db: database.db, clock: () => now).register('d1', 't1');
    final monitor = BackgroundMonitor(
      db: database.db,
      clock: () => now,
      push: PushService(db: database.db, clock: () => now),
      backups: auto(),
      mayWrite: () async => writable,
    );
    await monitor.tick();
    expect(await files(), isEmpty);
    writable = true;
    await monitor.tick();
    await monitor.tick();
    expect(await files(), hasLength(1));
    final events = await database.db.query('push_queue');
    expect(
        events
            .where((row) => row.values.any((v) => '$v'.endsWith(':created')))
            .length,
        1);
  });

  test('الدورة ترفع النسخة المشفّرة وتتحقق منها، وتتمهل بعد الفشل', () async {
    final cloud = MemoryCloudProvider()..offline = true;
    final monitor = BackgroundMonitor(
      db: database.db,
      clock: () => now,
      push: PushService(db: database.db, clock: () => now),
      backups: auto(),
      cloud: cloud,
    );
    Future<String> status() async =>
        '${(await database.db.query('backup_queue')).single['status']}';
    await monitor.tick();
    expect(await status(), 'interrupted');
    cloud.offline = false;
    now = now.add(const Duration(minutes: 1));
    await monitor.tick();
    expect(cloud.uploads, 0);
    now = now.add(const Duration(minutes: 15));
    await monitor.tick();
    expect(await status(), 'verified');
    expect(cloud.uploads, 1);
    final local = await (await files()).single.readAsString();
    expect(cloud.objects.values.single, local);
  });

  test('أوامر سطر التشغيل', () {
    ServerCliConfig parse(List<String> args) => (parseServerCli(args,
            defaultDatabasePath: 'x.db', environment: const {}) as ServerCliRun)
        .config;
    expect(parse([]).applyBackupRetention, isFalse);
    expect(parse(['--apply-backup-retention']).applyBackupRetention, isTrue);
    expect(parse(['--set-backup-passphrase']).setBackupPassphrase, isTrue);
    expect(parse(['--clear-backup-passphrase']).clearBackupPassphrase, isTrue);
    expect(
        () => parse(['--set-backup-passphrase', '--clear-backup-passphrase']),
        throwsA(isA<ServerCliUsageException>()));
  });
}
