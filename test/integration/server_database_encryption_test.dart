// R07 للسيرفر المركزي: قاعدة التشغيل مشفّرة فعلاً، لا رجوع صامت إلى SQLite
// عادية، والترحيل يحفظ البيانات والبصمة المالية ويُستأنف بعد الانقطاع.
@Tags(['integration'])
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:wakeel_app/data/backup/database_backup_service.dart';
import 'package:wakeel_app/data/backup/financial_integrity_fingerprint.dart';
import 'package:wakeel_app/data/crypto/database_cipher.dart';
import 'package:wakeel_app/data/crypto/key_manager.dart';
import 'package:wakeel_app/data/crypto/server_database_encryption.dart';
import 'package:wakeel_app/server/agent_identity.dart';
import 'package:wakeel_app/server/server_runtime.dart';

class _Portal implements PortalAuthenticator {
  @override
  Future<AgentIdentity> authenticate({
    required String username,
    required String password,
  }) async =>
      throw UnimplementedError();
}

class _Crash implements Exception {}

void main() {
  late Directory dir;
  late String path;
  late MemoryKeyManager keys;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('milano_srv_enc_');
    path = '${dir.path}${Platform.pathSeparator}server.db';
    keys = MemoryKeyManager();
  });

  tearDown(() async {
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  });

  ServerDatabaseEncryption encryption([MemoryKeyManager? manager]) =>
      ServerDatabaseEncryption(
          keys: DatabaseKeyService(manager ?? keys, random: Random(1)));

  Future<MilanoServerRuntime> start(ServerDatabaseEncryption? value) =>
      MilanoServerRuntime.start(
        databasePath: path,
        portalAuthenticator: _Portal(),
        port: 0,
        encryption: value,
      );

  const secret = 'مشترك-سري-للغاية-9647700001234';

  Future<String> seedPlaintext() async {
    final runtime = await start(null);
    await runtime.database.insert('subscribers', {
      'id': 'C-1',
      'portal_subscription_id': 'S-1',
      'username': 'u1',
      'name': secret,
      'phone': '9647700001234',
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
        await FinancialIntegrityFingerprint.snapshot(runtime.database));
    await runtime.stop();
    return fingerprint;
  }

  bool leaks(String file) =>
      latin1.decode(File(file).readAsBytesSync()).contains(
          latin1.decode(utf8.encode(secret)));

  Future<void> expectPlainSqliteRejected(String file) async {
    await expectLater(() async {
      final db = await openDatabase(file, singleInstance: false);
      try {
        await db.rawQuery('SELECT * FROM subscribers');
      } finally {
        await db.close();
      }
    }(), throwsA(isA<DatabaseException>()));
  }

  test('قاعدة جديدة تُنشأ مشفّرة، بلا أي نص صريح في ملفاتها', () async {
    final runtime = await start(encryption());
    await runtime.database.insert('subscribers', {
      'id': 'C-1',
      'name': secret,
      'legacy_seq': 1,
      'raw_json': '{}',
    });
    for (final entity in dir.listSync().whereType<File>()) {
      if (entity.path.endsWith('.lock')) continue;
      if (entity.path.endsWith('-shm')) continue; // فهرس WAL ممسوك بالنظام
      try {
        expect(leaks(entity.path), false, reason: entity.path);
      } on FileSystemException {
        // ملف مقفل من المحرك: يُفحص بعد الإيقاف أدناه.
      }
    }
    await runtime.stop();
    expect(await ServerDatabaseEncryption.inspect(path),
        ServerDatabaseState.encrypted);
    expect(leaks(path), false);
    await expectPlainSqliteRejected(path);
  });

  test('المفتاح الخاطئ والمفقود يمنعان التشغيل ولا يغيّران القاعدة', () async {
    await (await start(encryption())).stop();
    final before = File(path).readAsBytesSync();

    await expectLater(start(encryption(MemoryKeyManager(List.filled(32, 9)))),
        throwsA(isA<DatabaseWrongKeyException>()));
    await expectLater(start(encryption(MemoryKeyManager())),
        throwsA(isA<DatabaseKeyUnavailable>()));

    expect(File(path).readAsBytesSync(), before);
    final again = await start(encryption());
    await again.stop();
  });

  test('قاعدة نصية قائمة تُرفض ولا تُرحَّل ضمنياً', () async {
    await seedPlaintext();
    await expectLater(start(encryption()),
        throwsA(isA<PlaintextServerDatabaseException>()));
    expect(await ServerDatabaseEncryption.inspect(path),
        ServerDatabaseState.plaintext);
    expect(keys.key, isNull);
  });

  test('الترحيل يحفظ البيانات والبصمة المالية ويبقي الأصل للرجوع', () async {
    final fingerprint = await seedPlaintext();
    final result = await encryption().encrypt(path);

    expect(result.tableCounts['subscribers'], 1);
    expect(await File(result.plaintextCopyPath!).exists(), true);
    // إثبات أن كاشف التسرب يعمل: الأصل النصي يحوي القيمة فعلاً.
    expect(leaks(result.plaintextCopyPath!), true);
    expect(leaks(path), false);
    await expectPlainSqliteRejected(path);

    final runtime = await start(encryption());
    expect(
        await FinancialIntegrityFingerprint.hash(
            await FinancialIntegrityFingerprint.snapshot(runtime.database)),
        fingerprint);
    expect((await runtime.database.query('subscribers')).single['name'], secret);

    // النسخ الاحتياطي من القاعدة المشفّرة يعمل بعبارة مستقلة عن مفتاح الجهاز.
    final artifact = await DatabaseBackupService(
      db: runtime.database,
      passphrase: 'a long test passphrase',
      context: const BackupContext(
          agentId: 'A', deviceId: 'D', appVersion: 'test'),
    ).create();
    expect(artifact.manifest.tableCounts['subscribers'], 1);
    expect(artifact.envelopeJson.contains(secret), false);
    await runtime.stop();
  });

  test('الحذف الصريح يزيل الأصل النصي بعد التحقق', () async {
    await seedPlaintext();
    final result = await encryption().encrypt(path, discardPlaintext: true);
    expect(result.plaintextCopyPath, isNull);
    expect(
        await File(ServerDatabaseEncryption.plaintextCopyPathFor(path))
            .exists(),
        false);
    for (final entity in dir.listSync().whereType<File>()) {
      if (entity.path.endsWith('.lock')) continue;
      expect(leaks(entity.path), false, reason: entity.path);
    }
  });

  for (final phase in ['exported', 'swapping', 'moved-original']) {
    test('انقطاع عند $phase لا يفقد البيانات ولا ينشئ قاعدة فارغة', () async {
      final fingerprint = await seedPlaintext();
      await expectLater(
          encryption().encrypt(path, onPhase: (value) async {
            if (value == phase) throw _Crash();
          }),
          throwsA(isA<_Crash>()));

      await encryption().recoverInterrupted(path);
      final state = await ServerDatabaseEncryption.inspect(path);
      if (state == ServerDatabaseState.plaintext) {
        await encryption().encrypt(path);
      }
      final runtime = await start(encryption());
      expect(
          await FinancialIntegrityFingerprint.hash(
              await FinancialIntegrityFingerprint.snapshot(runtime.database)),
          fingerprint);
      await runtime.stop();
    });
  }

  test('قاعدة مفقودة مع أصل نصي باقٍ لا تُستبدل بقاعدة فارغة', () async {
    await seedPlaintext();
    await encryption().encrypt(path);
    await File(path).delete();
    await expectLater(
        start(encryption()), throwsA(isA<ServerEncryptionStateException>()));
    expect(await File(path).exists(), false);
  });
}
