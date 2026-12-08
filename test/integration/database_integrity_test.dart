// R07 Phase 3: سلامة القاعدة المنقولة: المخطط والفهارس والمشغلات والقيود
// وتسلسل AUTOINCREMENT واتساق اللقطة مع WAL.
@Tags(['integration'])
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:wakeel_app/data/backup/backup_format.dart';
import 'package:wakeel_app/data/backup/database_backup_service.dart';
import 'package:wakeel_app/data/backup/restore_service.dart';
import 'package:wakeel_app/data/crypto/database_cipher.dart';
import 'package:wakeel_app/data/crypto/key_manager.dart';
import 'package:wakeel_app/data/db/database.dart';

import '../support/financial_fixtures.dart';
import '../support/relational_env.dart';

const String _passphrase = 'synthetic backup passphrase';
const String _agent = 'agent-synthetic-1';

Future<List<Map<String, Object?>>> _schema(DatabaseExecutor db) => db.rawQuery('''
  SELECT type, name, tbl_name, sql FROM sqlite_master
  WHERE name NOT LIKE 'sqlite_%' ORDER BY type, name
''');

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

  DatabaseBackupService backup() => DatabaseBackupService(
        db: env.db,
        passphrase: _passphrase,
        context: const BackupContext(
            agentId: _agent, deviceId: 'device-A', appVersion: 'test'),
      );

  test('الاستعادة تحفظ المخطط والفهارس والمشغلات والقيود وتسلسل AUTOINCREMENT',
      () async {
    // فجوة في التسلسل: صفّان ثم حذف الأخير → max(id)=1 و seq=2.
    await env.db.insert('operation_events',
        {'op_id': 'seq-op', 'event': 'claimed', 'at': 't1'});
    await env.db.insert('operation_events',
        {'op_id': 'seq-op', 'event': 'committed', 'at': 't2'});
    await env.db.delete('operation_events', where: 'id = 2');
    // حركة قديمة بعمليّة معروفة لاختبار حارس التكرار بعد الاستعادة.
    await env.db.insert('transactions', {
      'row_uid': 'guard-row',
      'legacy_seq': 900001,
      'origin': 'legacy',
      'id': 'guard-row',
      'op_id': 'guard-op',
      'kind': 'payment',
      'raw_type': 'income',
      'amount': 10.0,
      'source': 'local',
      'raw_json': '{}',
      'created_at': 'now',
    });

    final schemaBefore = await _schema(env.db);
    final sequenceBefore =
        await env.db.query('sqlite_sequence', orderBy: 'name');
    final artifact = await backup().create();

    final target = path('integrity-target.db');
    final service = RestoreService(
      targetPath: target,
      stagingPath: path('integrity-staging.db'),
      currentAgentId: _agent,
    );
    final verified = await service.verify(
        envelopeJson: artifact.envelopeJson, passphrase: _passphrase);
    await service.commit(verified, authorized: true);

    final db = await openDatabase(target,
        singleInstance: false,
        onConfigure: (db) async {
          await db.execute('PRAGMA foreign_keys = ON');
        });
    try {
      expect(await _schema(db), schemaBefore,
          reason: 'جدول/فهرس/مشغّل مفقود أو مختلف');
      expect(await db.query('sqlite_sequence', orderBy: 'name'),
          sequenceBefore,
          reason: 'تسلسل AUTOINCREMENT لم يُنقل');

      final newId = await db.insert('operation_events',
          {'op_id': 'seq-op', 'event': 'replayed', 'at': 't3'});
      expect(newId, 3, reason: 'أُعيد استخدام معرّف محذوف');

      // مشغّل حارس العمليات المكررة ما زال فعّالاً.
      await expectLater(
        db.insert('transactions', {
          'row_uid': 'guard-new',
          'legacy_seq': 1,
          'origin': 'new',
          'op_id': 'guard-op',
          'kind': 'payment',
          'raw_type': 'income',
          'amount': 1.0,
          'source': 'local',
          'raw_json': '{}',
          'created_at': 'now',
        }),
        throwsA(isA<DatabaseException>()),
      );

      // قيد CHECK على origin.
      await expectLater(
        db.insert('transactions', {
          'row_uid': 'check-row',
          'legacy_seq': 2,
          'origin': 'bogus',
          'kind': 'payment',
          'amount': 1.0,
          'source': 'local',
          'raw_json': '{}',
          'created_at': 'now',
        }),
        throwsA(isA<DatabaseException>()),
      );

      // مفتاح أجنبي: دفعة بلا حركة أصلية.
      await expectLater(
        db.insert('payments', {'transaction_uid': 'missing-row'}),
        throwsA(isA<DatabaseException>()),
      );

      expect(await db.rawQuery('PRAGMA integrity_check'), [
        {'integrity_check': 'ok'}
      ]);
      expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
    } finally {
      await db.close();
    }
  });

  test('بصمة المخطط تُنقل، تُرفض عند عدم التطابق، والنسخ القديمة بلا حقل تُقبل',
      () async {
    final artifact = await backup().create();
    expect(artifact.manifest.schemaFingerprint,
        matches(RegExp(r'^[0-9a-f]{64}$')));
    final service = RestoreService(
      targetPath: path('schema-target.db'),
      stagingPath: path('schema-staging.db'),
      currentAgentId: _agent,
    );
    final verified = await service.verify(
        envelopeJson: artifact.envelopeJson, passphrase: _passphrase);
    expect(verified.manifest.schemaFingerprint,
        artifact.manifest.schemaFingerprint);

    final plainPath = path('schema-plain.db');
    await env.db.rawQuery("VACUUM INTO '${plainPath.replaceAll("'", "''")}'");
    final plainBytes = Uint8List.fromList(await File(plainPath).readAsBytes());

    Future<String> sealWith(Map<String, dynamic> manifestJson) =>
        BackupEnvelopeV2.seal(
          databaseBytes: plainBytes,
          manifest: BackupManifest.fromJson(manifestJson),
          passphrase: _passphrase,
        );

    final tampered = artifact.manifest.toJson()
      ..['schemaFingerprint'] = 'a' * 64
      ..remove('databaseEncryption')
      ..remove('databaseSalt');
    final mismatch = RestoreService(
      targetPath: path('schema-mismatch-target.db'),
      stagingPath: path('schema-mismatch-staging.db'),
      currentAgentId: _agent,
    );
    await expectLater(
      mismatch.verify(
          envelopeJson: await sealWith(tampered), passphrase: _passphrase),
      throwsA(isA<BackupVerificationException>()),
    );

    final old = artifact.manifest.toJson()
      ..remove('schemaFingerprint')
      ..remove('databaseEncryption')
      ..remove('databaseSalt');
    final oldVerified = await mismatch.verify(
        envelopeJson: await sealWith(old), passphrase: _passphrase);
    expect(oldVerified.manifest.schemaFingerprint, isEmpty);
  });

  test('مفتاح خاطئ يُرفض ولا رجوع صامت إلى قراءة نصية', () async {
    final cipher = SqlCipherDatabaseCipher(factory: databaseFactory);
    final key = DatabaseKeyService(MemoryKeyManager()).generateKey();
    final target = path('wrong-key.db');
    final db = await cipher.openEncrypted(target, key: key);
    await db.execute('CREATE TABLE secret_data (value TEXT)');
    await db.insert('secret_data', {'value': 'SYNTHETIC-SECRET'});
    await db.close();

    await expectLater(
      cipher.openEncrypted(
          target, key: DatabaseKeyService(MemoryKeyManager()).generateKey()),
      throwsA(isA<DatabaseWrongKeyException>()),
    );
    final plain = await openDatabase(target, singleInstance: false);
    try {
      await expectLater(plain.rawQuery('SELECT * FROM secret_data'),
          throwsA(isA<DatabaseException>()));
    } finally {
      await plain.close();
    }
  });

  test('النسخة تشمل WAL الملتزم غير المفحوص', () async {
    await env.db.insert('settings', {
      'key': 'wal-marker',
      'value_json': '1',
      'updated_at': 'now',
    });
    // بيانات ملتزمة في WAL بلا checkpoint.
    final wal = File('${env.dbPath}-wal');
    expect(await wal.exists(), isTrue);
    expect((await wal.length()) > 0, isTrue, reason: 'لا WAL لاختبار اللقطة');

    final artifact = await backup().create();
    final target = path('wal-target.db');
    final service = RestoreService(
      targetPath: target,
      stagingPath: path('wal-staging.db'),
      currentAgentId: _agent,
    );
    final verified = await service.verify(
        envelopeJson: artifact.envelopeJson, passphrase: _passphrase);
    await service.commit(verified, authorized: true);

    final db = await openDatabase(target, singleInstance: false);
    try {
      expect(await db.query('settings', where: "key = 'wal-marker'"),
          hasLength(1),
          reason: 'فُقدت كتابة WAL ملتزمة من اللقطة');
      expect(await db.rawQuery('PRAGMA integrity_check'), [
        {'integrity_check': 'ok'}
      ]);
    } finally {
      await db.close();
    }
  });
}
