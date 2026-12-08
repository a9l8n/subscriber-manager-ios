// M9: النسخ المشفّر المتسق، الطابور الدائم، والاستعادة الآمنة (staging + تحقق + تأكيد).
@Tags(['integration'])
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:wakeel_app/data/access/read_session.dart';
import 'package:wakeel_app/data/adapters/legacy_state_projector.dart';
import 'package:wakeel_app/data/backup/backup_format.dart';
import 'package:wakeel_app/data/backup/backup_queue.dart';
import 'package:wakeel_app/data/backup/database_backup_service.dart';
import 'package:wakeel_app/data/backup/financial_integrity_fingerprint.dart';
import 'package:wakeel_app/data/backup/restore_service.dart';
import 'package:wakeel_app/data/backup/storage_operations.dart';
import 'package:wakeel_app/data/db/database.dart';
import 'package:wakeel_app/data/db/database_scheduler.dart';
import 'package:wakeel_app/data/db/restore_coordinator.dart';
import 'package:wakeel_app/data/crypto/database_cipher.dart';
import 'package:wakeel_app/data/crypto/encrypted_database_migration.dart';
import 'package:wakeel_app/data/crypto/key_manager.dart';
import 'package:wakeel_app/data/db/migration_catalog.dart';
import 'package:wakeel_app/data/db/migration_runner.dart';
import 'package:wakeel_app/data/operations/financial_operation_service.dart';
import 'package:wakeel_app/services/app_state.dart';
import 'package:wakeel_app/services/cloud_backup_envelope.dart';
import 'package:wakeel_app/services/ftth_api.dart';

import '../support/financial_fingerprint.dart';
import '../support/financial_fixtures.dart';
import '../support/relational_fixture_seeder.dart';
import '../support/relational_env.dart';

class _FaultPlan {
  String? failRenameToPrefix;
  String? failWritePath;
  String? failWritePrefix;
  String? failFlushPrefix;
  bool partialWrite = false;
  List<int>? lastPartialBytes;
  bool? lastFlush;
  String writeFailureKind = 'enospc';
  int writeAttempts = 0;
  int renameAttempts = 0;
  String? failDeletePrefix;
  String deleteFailureKind = 'delete_failed';
  int deleteAttempts = 0;
  String? failReadPrefix;
}

class _FaultyStorage implements StorageOperations {
  _FaultyStorage(this.inner, this.plan);
  final StorageOperations inner;
  final _FaultPlan plan;

  @override
  Future<bool> exists(String path) => inner.exists(path);

  @override
  Future<List<int>> readBytes(String path) async {
    if (plan.failReadPrefix != null && path.startsWith(plan.failReadPrefix!)) {
      throw StorageFailure('read', path, 'io_error');
    }
    return inner.readBytes(path);
  }

  @override
  Future<void> writeBytes(String path, List<int> bytes, {bool flush = true}) async {
    plan.writeAttempts++;
    plan.lastFlush = flush;
    final matches = plan.failWritePath == path ||
        (plan.failWritePrefix != null &&
            path.startsWith(plan.failWritePrefix!));
    if (matches) {
      if (plan.partialWrite) {
        final half = bytes.sublist(0, bytes.length ~/ 2);
        plan.lastPartialBytes = half;
        await inner.writeBytes(path, half);
      }
      throw StorageFailure('write', path, plan.writeFailureKind);
    }
    if (plan.failFlushPrefix != null &&
        flush &&
        path.startsWith(plan.failFlushPrefix!)) {
      // البايتات كاملة لكن flush (المتانة) فشل: لا يجوز النشر.
      await inner.writeBytes(path, bytes, flush: false);
      throw StorageFailure('write', path, 'flush');
    }
    return inner.writeBytes(path, bytes, flush: flush);
  }

  @override
  Future<void> rename(String from, String to) async {
    plan.renameAttempts++;
    final prefix = plan.failRenameToPrefix;
    if (prefix != null && to.startsWith(prefix)) {
      throw StorageFailure('rename', to, 'rename_failed');
    }
    return inner.rename(from, to);
  }

  @override
  Future<void> delete(String path) async {
    plan.deleteAttempts++;
    if (plan.failDeletePrefix != null &&
        path.startsWith(plan.failDeletePrefix!)) {
      throw StorageFailure('delete', path, plan.deleteFailureKind);
    }
    return inner.delete(path);
  }
}

class _ReadFailStorage implements StorageOperations {
  _ReadFailStorage(this.inner);
  final StorageOperations inner;
  final List<String> deleted = [];

  @override
  Future<List<int>> readBytes(String path) async {
    throw StorageFailure('read', path, 'io_error');
  }

  @override
  Future<bool> exists(String path) => inner.exists(path);

  @override
  Future<void> writeBytes(String path, List<int> bytes, {bool flush = true}) =>
      inner.writeBytes(path, bytes, flush: flush);

  @override
  Future<void> rename(String from, String to) => inner.rename(from, to);

  @override
  Future<void> delete(String path) async {
    deleted.add(path);
    await inner.delete(path);
  }
}

Future<String> _sha256Text(String text) async {
  final digest = await Sha256().hash(utf8.encode(text));
  return digest.bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
}

const String _passphrase = 'synthetic backup passphrase';
const String _agent = 'agent-synthetic-1';
const String _deviceA = 'device-A';

int _appSeq = 0;

Future<AppState> _newApp() async {
  final app = AppState.forTest(
    api: FtthApi(client: MockClient((_) async => http.Response('{}', 404))),
    dbName: 'm9_app_${DateTime.now().microsecondsSinceEpoch}_${_appSeq++}.db',
  );
  app.notifier = (id, title, body, {String payload = ''}) async {};
  await app.loadLocal();
  return app;
}

Future<AppState> _appFromPath(String path) async {
  final db = await openDatabase(path, singleInstance: false);
  try {
    final projected =
        await ReadSession.run(db, const LegacyStateProjector().project);
    final app = await _newApp();
    await app.importBackup(projected, merge: false);
    return app;
  } finally {
    await db.close();
  }
}

/// كاتب متزامن في عزل مستقل: يكتب أزواجاً ذرّية (إعداد + حركة بنفس المعرّف).
Future<void> _pairedWriter(List<Object?> args) async {
  final out = args[0] as SendPort;
  final path = args[1] as String;
  final count = args[2] as int;
  sqfliteFfiInit();
  final db = await databaseFactoryFfi.openDatabase(
    path,
    options: OpenDatabaseOptions(
        singleInstance: false, onConfigure: WakeelDatabase.configure),
  );
  try {
    for (var i = 0; i < count; i++) {
      final op = 'pair-$i';
      await db.transaction((txn) async {
        await txn.insert('settings', {
          'key': op,
          'value_json': '1',
          'updated_at': 'now',
        });
        await txn.insert('transactions', {
          'row_uid': '$op:row',
          'legacy_seq': 100000 + i,
          'origin': 'new',
          'id': op,
          'op_id': op,
          'kind': 'payment',
          'raw_type': 'income',
          'amount': 100.0,
          'source': 'local',
          'raw_json': '{}',
          'created_at': 'now',
        });
      });
      if (i == 0) out.send('started');
    }
    out.send('done');
  } catch (error) {
    out.send('error:${error.runtimeType}');
  } finally {
    await db.close();
  }
}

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

  DatabaseBackupService backup({
    String passphrase = _passphrase,
    String device = _deviceA,
  }) =>
      DatabaseBackupService(
        db: env.db,
        passphrase: passphrase,
        context: BackupContext(
            agentId: _agent, deviceId: device, appVersion: 'test'),
      );

  Future<String> writeEnvelope(BackupArtifact artifact, String name) async {
    final output = path(name);
    await backup().writeArtifact(artifact, output);
    return output;
  }

  Future<String> copyTarget(String name) async {
    final target = path(name);
    final escaped = target.replaceAll("'", "''");
    await env.db.rawQuery("VACUUM INTO '$escaped'");
    return target;
  }

  /// بصمة السلامة المالية لقاعدة على القرص (تُفتح وتُغلق بلا اتصال دائم).
  Future<String> fingerprintOf(String dbPath) async {
    final db = await openDatabase(dbPath, readOnly: true, singleInstance: false);
    try {
      return await FinancialIntegrityFingerprint.compute(db);
    } finally {
      await db.close();
    }
  }

  /// إغلاق كامل كما يفعل `WakeelDatabase.close`: إلغاء التسجيل ثم إغلاق
  /// الاتصال ثم تحرير القفل المشترك، حتى يصبح القفل الحصري ممكناً.
  Future<void> closeEnvDatabase() async {
    DatabaseScheduler.unregister(env.db);
    await env.db.close();
    await RestoreCoordinator.releaseShared(env.dbPath);
  }

  /// البصمة المالية وسلامة القاعدة معاً قبل/بعد الاستعادة.
  Future<({String fingerprint, String integrity})> dbState(String dbPath) async {
    final db = await openDatabase(dbPath, readOnly: true, singleInstance: false);
    try {
      final fingerprint = await FinancialIntegrityFingerprint.compute(db);
      final integrity = await db.rawQuery('PRAGMA integrity_check');
      return (
        fingerprint: fingerprint,
        integrity: '${integrity.first.values.first}',
      );
    } finally {
      await db.close();
    }
  }

  test('نسخة مشفّرة → staging → استبدال مؤكد → بصمة ذهبية', () async {
    final artifact = await backup().create();
    expect(artifact.envelopeJson, isNot(contains('مشترك تجريبي 1')));
    expect(artifact.envelopeJson, isNot(contains('op-1')));
    final target = await copyTarget('live.db');
    final staging = path('restore-staging.db');

    final service = RestoreService(
      targetPath: target,
      stagingPath: staging,
      currentAgentId: _agent,
    );
    final verified = await service.verify(
      envelopeJson: artifact.envelopeJson,
      passphrase: _passphrase,
    );
    expect(verified.stale, isFalse);
    expect(verified.manifest.deviceId, _deviceA);

    // لا استبدال بلا تأكيد صريح.
    await expectLater(service.commit(verified, authorized: false),
        throwsStateError);

    final outcome = await service.commit(verified, authorized: true);
    expect(outcome.committed, isTrue);
    expect(outcome.beforePath, isNotNull);
    expect(File(outcome.beforePath!).existsSync(), isTrue);

    final restored = await _appFromPath(target);
    final golden = Map<String, dynamic>.from(jsonDecode(File(
            'test/fixtures/financial_fingerprints.golden.json')
        .readAsStringSync()) as Map);
    final diff = financialDiff(
        golden['local_ledger'], captureFinancialFingerprint(restored));
    expect(diff, isEmpty, reason: diff.take(20).join('\n'));
  });

  test('مفتاح/كلمة مرور خاطئة ونسخة معدّلة ومبتورة تُرفض', () async {
    final artifact = await backup().create();
    final service = RestoreService(
      targetPath: path('live.db'),
      stagingPath: path('stage.db'),
      currentAgentId: _agent,
    );
    await expectLater(
      service.verify(envelopeJson: artifact.envelopeJson, passphrase: 'wrong passphrase'),
      throwsA(isA<BackupAuthenticationFailed>()),
    );

    final value = jsonDecode(artifact.envelopeJson) as Map<String, dynamic>;
    final data = '${value['data']}';
    value['data'] = '${data.substring(0, data.length - 4)}AAAA';
    await expectLater(
      service.verify(envelopeJson: jsonEncode(value), passphrase: _passphrase),
      throwsA(isA<BackupAuthenticationFailed>()),
    );

    await expectLater(
      service.verify(
          envelopeJson: artifact.envelopeJson.substring(
              0, artifact.envelopeJson.length ~/ 2),
          passphrase: _passphrase),
      throwsA(isA<BackupFormatException>()),
    );
  });

  test('هوية وكيل مختلفة أو إصدار غير مدعوم يُرفض قبل staging', () async {
    final artifact = await backup().create();
    final base = artifact.manifest.toJson();

    Future<String> sealWith(Map<String, dynamic> changes) async {
      final manifest = BackupManifest.fromJson({...base, ...changes});
      return BackupEnvelopeV2.seal(
        databaseBytes: Uint8List.fromList([1, 2, 3]),
        manifest: manifest,
        passphrase: _passphrase,
      );
    }

    final otherAgent = await sealWith({'agentId': 'agent-other'});
    final service = RestoreService(
      targetPath: path('live.db'),
      stagingPath: path('stage.db'),
      currentAgentId: _agent,
    );
    await expectLater(
      service.verify(envelopeJson: otherAgent, passphrase: _passphrase),
      throwsA(isA<BackupOwnershipMismatch>()),
    );
    final newer = await sealWith({'schemaVersion': 999});
    await expectLater(
      service.verify(envelopeJson: newer, passphrase: _passphrase),
      throwsA(isA<UnsupportedBackupVersion>()),
    );
  });

  test('نسخة أقدم من عمليات أحدث تُرفض بلا تأكيد', () async {
    final artifact = await backup().create();
    await env.db.insert('settings', {
      'key': 'newer',
      'value_json': '1',
      'updated_at': 'now',
    });
    final service = RestoreService(
      targetPath: env.dbPath,
      stagingPath: path('stage.db'),
      currentAgentId: _agent,
    );
    await expectLater(
      service.verify(envelopeJson: artifact.envelopeJson, passphrase: _passphrase),
      throwsA(isA<StaleBackupException>()),
    );
    final older = await service.verify(
      envelopeJson: artifact.envelopeJson,
      passphrase: _passphrase,
      allowOlder: true,
    );
    expect(older.stale, isTrue);
    expect(older.warnings, isNotEmpty);
  });

  test('انقطاع أثناء إنشاء النسخة: لا ملف نصي دائم', () async {
    final temp = Directory(path('backup-temp'))..createSync();
    final service = DatabaseBackupService(
      db: env.db,
      passphrase: _passphrase,
      context: BackupContext(
          agentId: _agent, deviceId: _deviceA, appVersion: 'test'),
      tempDirectory: temp,
    );
    await expectLater(
      service.create(onStage: (stage) {
        if (stage == 'snapshot') throw StateError('انقطاع مُحاكى');
      }),
      throwsStateError,
    );
    expect(temp.listSync(), isEmpty, reason: 'بقي ملف لقطة نصي');

    final artifact = await service.create();
    expect(artifact.envelopeJson, isNotEmpty);
    expect(temp.listSync(), isEmpty);
  });

  test('الطابور: رفع وتحقق، انقطاع، استئناف، وبقاء آخر نسخة سليمة', () async {
    final artifact = await backup().create();
    final encryptedPath = await writeEnvelope(artifact, 'backup.enc');
    final queue = BackupQueueService(db: env.db);
    await queue.enqueue(artifact, encryptedPath: encryptedPath);
    await expectLater(queue.enqueue(artifact, encryptedPath: encryptedPath),
        throwsA(isA<DatabaseException>()));

    final provider = MemoryCloudProvider()..offline = true;
    await expectLater(queue.processNext(provider), throwsStateError);
    expect((await queue.all()).single.status, 'interrupted');
    expect(await queue.lastVerified(), isNull);

    provider.offline = false;
    final verified = await queue.processNext(provider);
    expect(verified?.status, 'verified');
    expect(provider.uploads, 1);
    expect((await queue.lastVerified())?.backupId, artifact.backupId);
    expect(await queue.processNext(provider), isNull);

    // إعادة التشغيل: الطابور الدائم يقرأ من القاعدة.
    final restarted = BackupQueueService(db: env.db);
    expect((await restarted.all()).single.status, 'verified');
  });

  test('الطابور: لا استبدال لنسخة سحابية موجودة بمحتوى مختلف', () async {
    final first = await backup().create();
    final second = await backup().create();
    final provider = MemoryCloudProvider();
    provider.objects[second.backupId] = 'different-content';
    final queue = BackupQueueService(db: env.db);
    await queue.enqueue(second,
        encryptedPath: await writeEnvelope(second, 'second.enc'));
    await expectLater(queue.processNext(provider), throwsStateError);
    expect(provider.objects[second.backupId], 'different-content');
    expect((await queue.all()).single.status, 'interrupted');
    expect(first.backupId, isNot(second.backupId));
  });

  test('انقطاع الاستعادة: استرجاع الأصل أو إكمال الأمام بأمان', () async {
    final artifact = await backup().create();
    final target = await copyTarget('live.db');
    final original = await File(target).readAsBytes();
    final staging = path('stage.db');

    final verifyService = RestoreService(
      targetPath: target,
      stagingPath: staging,
      currentAgentId: _agent,
    );
    final verified = await verifyService.verify(
        envelopeJson: artifact.envelopeJson, passphrase: _passphrase);

    // انقطاع بعد نقل الأصل وقبل تثبيت الجديد.
    final interrupted = RestoreService(
      targetPath: target,
      stagingPath: staging,
      currentAgentId: _agent,
      onPhase: (phase) async {
        if (phase == 'moved-before') throw StateError('انقطاع مُحاكى');
      },
    );
    await expectLater(
        interrupted.commit(verified, authorized: true), throwsStateError);
    expect(File(target).existsSync(), isFalse);
    expect(await interrupted.recover(), 'rolled-back');
    expect(await File(target).readAsBytes(), original);

    // إعادة التحقق ثم انقطاع بعد تثبيت الجديد.
    final verified2 = await verifyService.verify(
        envelopeJson: artifact.envelopeJson, passphrase: _passphrase);
    final interrupted2 = RestoreService(
      targetPath: target,
      stagingPath: staging,
      currentAgentId: _agent,
      onPhase: (phase) async {
        if (phase == 'moved-staging') throw StateError('انقطاع مُحاكى');
      },
    );
    await expectLater(
        interrupted2.commit(verified2, authorized: true), throwsStateError);
    expect(await interrupted2.recover(), 'completed-forward');
    final restored = await _appFromPath(target);
    expect(restored.customers, isNotEmpty);
  });

  test('الاستعادة تحفظ النوايا المعلّقة ولا تعيد تشغيلها', () async {
    final ops = FinancialOperationService(db: env.db);
    await ops.beginExternal(OperationRequest(
        opId: 'pending-op', kind: 'activation', subjectId: 'S1'));
    final artifact = await backup().create();
    final target = path('restore-target.db');
    final service = RestoreService(
      targetPath: target,
      stagingPath: path('stage.db'),
      currentAgentId: _agent,
    );
    final verified = await service.verify(
        envelopeJson: artifact.envelopeJson, passphrase: _passphrase);
    await service.commit(verified, authorized: true);

    final restoredDb = await openDatabase(target, singleInstance: false);
    try {
      final pending = await restoredDb.query('operations',
          where: "status = 'pending'");
      expect(pending, hasLength(1));
      expect(pending.single['op_id'], 'pending-op');
      final events = await restoredDb.query('operation_events');
      expect(events.map((e) => e['event']), ['claimed']);
    } finally {
      await restoredDb.close();
    }
  });

  test('الأسرار تمنع النسخ ولا تظهر في النسخة', () async {
    await env.db.insert('settings', {
      'key': 'portalPassword',
      'value_json': '"SYNTHETIC-SECRET"',
      'updated_at': 'now',
    });
    final temp = Directory(path('secret-temp'))..createSync();
    final service = DatabaseBackupService(
      db: env.db,
      passphrase: _passphrase,
      context: BackupContext(
          agentId: _agent, deviceId: _deviceA, appVersion: 'test'),
      tempDirectory: temp,
    );
    await expectLater(
        service.create(), throwsA(isA<BackupContainsSecretsException>()));
    expect(temp.listSync(), isEmpty);
  });

  test('التوافق مع النسخ القديمة (v1/iCloud JSON)', () async {
    final legacyState = {
      'version': 1,
      'customers': <Object>[],
      'transactions': <Object>[],
      'settings': {'themeName': 'rose'},
    };
    final envelope = await CloudBackupEnvelope.seal(
        jsonEncode(legacyState), _passphrase,
        version: 'legacy', now: DateTime.utc(2026));
    expect(BackupEnvelopeV2.classify(envelope),
        BackupPayloadKind.legacyEncryptedV1);
    final opened =
        await BackupEnvelopeV2.openLegacyJson(envelope, _passphrase);
    expect((opened['settings'] as Map)['themeName'], 'rose');

    final plain = jsonEncode(legacyState);
    expect(BackupEnvelopeV2.classify(plain), BackupPayloadKind.legacyJson);
    expect(
        ((await BackupEnvelopeV2.openLegacyJson(plain, null))['settings']
            as Map)['themeName'],
        'rose');

    final v2 = await backup().create();
    await expectLater(
        BackupEnvelopeV2.openLegacyJson(v2.envelopeJson, _passphrase),
        throwsA(isA<BackupFormatException>()));
  });

  test('نسخة من قاعدة مشفّرة محمولة إلى جهاز بمفتاح مختلف', () async {
    final plainPath = path('cipher-source-plain.db');
    final source = await WakeelDatabase.open(path: plainPath);
    await MigrationRunner(db: source.db, migrations: kMigrations).run();
    await seedRelationalState(
        source.db, financialFixtures['local_ledger']!());
    await source.close();

    final cipher = SqlCipherDatabaseCipher(factory: databaseFactory);
    final deviceKey =
        DatabaseKeyService(MemoryKeyManager()).generateKey();
    final encryptedPath = path('cipher-source.db');
    await EncryptedDatabaseMigration(
      cipher: cipher,
      keyService: DatabaseKeyService(MemoryKeyManager(deviceKey)),
      migrations: kMigrations,
    ).run(plaintextPath: plainPath, encryptedPath: encryptedPath);

    final encryptedDb =
        await cipher.openEncrypted(encryptedPath, key: deviceKey);
    try {
      final temp = Directory(path('cipher-backup-temp'))..createSync();
      final artifact = await DatabaseBackupService(
        db: encryptedDb,
        passphrase: _passphrase,
        context: const BackupContext(
            agentId: _agent, deviceId: _deviceA, appVersion: 'test'),
        tempDirectory: temp,
        cipher: cipher,
        databaseKey: deviceKey,
      ).create();
      expect(artifact.envelopeJson,
          isNot(contains(DatabaseKeyService.hex(deviceKey))));
      expect(temp.listSync(), isEmpty,
          reason: 'بقيت لقطة نصية مؤقتة بعد النسخ');

      // جهاز آخر: لا يملك مفتاح القاعدة الأصلي، يكفيه عبارة النسخة.
      final service = RestoreService(
        targetPath: path('no-such-target.db'),
        stagingPath: path('cipher-stage.db'),
        currentAgentId: _agent,
      );
      final verified = await service.verify(
          envelopeJson: artifact.envelopeJson, passphrase: _passphrase);
      // staging مشفّر: يُفتح بمفتاح مشتق من عبارة النسخة، لا كنص.
      final stagingKey = await BackupEnvelopeV2.deriveDatabaseKey(
        passphrase: _passphrase,
        salt: base64Decode(artifact.manifest.databaseSalt),
      );
      final stagingDb = await cipher.openEncrypted(verified.stagingPath,
          key: stagingKey);
      try {
        final projected =
            await ReadSession.run(stagingDb, const LegacyStateProjector().project);
        final restored = await _newApp();
        await restored.importBackup(projected, merge: false);
        final golden = Map<String, dynamic>.from(jsonDecode(File(
                'test/fixtures/financial_fingerprints.golden.json')
            .readAsStringSync()) as Map);
        final diff = financialDiff(
            golden['local_ledger'], captureFinancialFingerprint(restored));
        expect(diff, isEmpty, reason: diff.take(20).join('\n'));
      } finally {
        await stagingDb.close();
      }
    } finally {
      await encryptedDb.close();
    }
  });

  test('استعادة إلى قاعدة مشفرة بمفتاح جهاز جديد', () async {
    final artifact = await backup().create();
    final cipher = SqlCipherDatabaseCipher(factory: databaseFactory);
    final targetKey = DatabaseKeyService(MemoryKeyManager()).generateKey();
    final target = path('enc-restore-target.db');
    final staging = path('enc-restore-stage.db');
    final service = RestoreService(
      targetPath: target,
      stagingPath: staging,
      currentAgentId: _agent,
      cipher: cipher,
      databaseKey: targetKey,
    );
    final verified = await service.verify(
        envelopeJson: artifact.envelopeJson, passphrase: _passphrase);
    final outcome = await service.commit(verified, authorized: true);
    expect(outcome.committed, isTrue);
    expect(File(staging).existsSync(), isFalse,
        reason: 'بقي staging نصي بعد الاستعادة المشفرة');

    final db = await cipher.openEncrypted(target, key: targetKey);
    try {
      final projected =
          await ReadSession.run(db, const LegacyStateProjector().project);
      final app = AppState.forTest(
        api: FtthApi(client: MockClient((_) async => http.Response('{}', 404))),
        dbName: 'm9_enc_${DateTime.now().microsecondsSinceEpoch}.db',
      );
      app.notifier = (id, title, body, {String payload = ''}) async {};
      await app.loadLocal();
      await app.importBackup(projected, merge: false);
      final golden = Map<String, dynamic>.from(jsonDecode(File(
              'test/fixtures/financial_fingerprints.golden.json')
          .readAsStringSync()) as Map);
      final diff = financialDiff(
          golden['local_ledger'], captureFinancialFingerprint(app));
      expect(diff, isEmpty, reason: diff.take(20).join('\n'));
    } finally {
      await db.close();
    }

    // المفتاح الهدف فقط يفتح؛ ولا SQLite عادي.
    await expectLater(
      cipher.openEncrypted(target,
          key: DatabaseKeyService(MemoryKeyManager()).generateKey()),
      throwsA(isA<DatabaseWrongKeyException>()),
    );
    final plain = await openDatabase(target, singleInstance: false);
    await expectLater(
        plain.query('subscribers'), throwsA(isA<DatabaseException>()));
    await plain.close();
  });

  test('حقن أعطال: مفتاح جهاز خاطئ وانقطاع عند إنشاء المرشّح', () async {
    final cipher = SqlCipherDatabaseCipher(factory: databaseFactory);
    final rightKey = DatabaseKeyService(MemoryKeyManager()).generateKey();
    final target = path('fault-target.db');

    // قاعدة هدف مشفرة قائمة بالمفتاح الصحيح.
    final first = await backup().create();
    final firstService = RestoreService(
      targetPath: target,
      stagingPath: path('fault-stage-1.db'),
      currentAgentId: _agent,
      cipher: cipher,
      databaseKey: rightKey,
    );
    await firstService.commit(
      await firstService.verify(
          envelopeJson: first.envelopeJson, passphrase: _passphrase),
      authorized: true,
    );

    // محاولة استبدال بمفتاح جهاز خاطئ: تُرفض قبل أي تعديل.
    final second = await backup().create();
    final wrongKey = DatabaseKeyService(MemoryKeyManager()).generateKey();
    final wrongService = RestoreService(
      targetPath: target,
      stagingPath: path('fault-stage-2.db'),
      currentAgentId: _agent,
      cipher: cipher,
      databaseKey: wrongKey,
    );
    // قراءة الحالة الحالية للهدف المشفّر بمفتاح خاطئ تُرفض.
    await expectLater(
        wrongService.verify(
            envelopeJson: second.envelopeJson, passphrase: _passphrase),
        throwsA(isA<DatabaseWrongKeyException>()));

    // الهدف ما زال يُفتح بالمفتاح الصحيح.
    final stillThere = await cipher.openEncrypted(target, key: rightKey);
    await stillThere.close();

    // انقطاع عند بداية إنشاء المرشح: لا تبديل والأصل سليم.
    final third = await backup().create();
    final interruptService = RestoreService(
      targetPath: target,
      stagingPath: path('fault-stage-3.db'),
      currentAgentId: _agent,
      cipher: cipher,
      databaseKey: rightKey,
      onPhase: (phase) async {
        if (phase == 'candidate-start') throw StateError('انقطاع مُحاكى');
      },
    );
    final thirdVerified = await interruptService.verify(
        envelopeJson: third.envelopeJson, passphrase: _passphrase);
    await expectLater(
        interruptService.commit(thirdVerified, authorized: true),
        throwsStateError);
    final intact = await cipher.openEncrypted(target, key: rightKey);
    await intact.close();
  });

  test('recovery لا يعلن الاكتمال على ملف ليس النسخة الجديدة', () async {
    final target = path('recover-target.db');
    final before = '$target.before-restore-test';
    final staging = path('gone-staging.db');
    await File(target).writeAsString('OLD-DB');
    await File(before).writeAsString('BEFORE-DB');
    final digest = await Sha256().hash(utf8.encode('NEW-DB'));
    final expectedSha = digest.bytes
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
    await File('$target.restore-journal.json').writeAsString(jsonEncode({
      'phase': 'prepared',
      'target': target,
      'staging': staging,
      'before': before,
      'stagingSha256': expectedSha,
      'backupId': 'test',
      'at': 'test',
    }));

    final service = RestoreService(
        targetPath: target, stagingPath: staging, currentAgentId: _agent);
    expect(await service.recover(), 'rolled-back-after-mismatch');
    expect(await File(target).readAsString(), 'BEFORE-DB');
    expect(await File(before).exists(), isFalse);
    final mismatched = env.dir
        .listSync()
        .where((e) => e.path.contains('$target.mismatched-'))
        .toList();
    expect(mismatched, hasLength(1),
        reason: 'الملف غير المطابق يجب أن يُحفظ لا يُحذف');
    expect(await File(mismatched.single.path).readAsString(), 'OLD-DB');
  });

  test('مراجعة SHA: بلا بصمة، هدف غير مطابق بلا أصل، وjournal تالف', () async {
    final target = path('sha-target.db');
    final staging = path('sha-staging.db');
    final before = '$target.before-restore-x';
    final journal = '$target.restore-journal.json';
    final service = RestoreService(
        targetPath: target, stagingPath: staging, currentAgentId: _agent);

    // journal قديم بلا SHA: السلوك القديم (اكتمال أمامي).
    await File(target).writeAsString('NEW');
    await File(journal).writeAsString(jsonEncode({
      'phase': 'prepared',
      'target': target,
      'staging': staging,
      'before': before,
      'backupId': 'x',
      'at': 'x',
    }));
    expect(await service.recover(), 'completed-forward');

    // هدف غير مطابق والأصل مفقود: لا حذف، بل needs-manual.
    await File(journal).writeAsString(jsonEncode({
      'phase': 'prepared',
      'target': target,
      'staging': staging,
      'before': before,
      'stagingSha256': await _sha256Text('EXPECTED'),
      'backupId': 'x',
      'at': 'x',
    }));
    expect(await service.recover(), 'needs-manual');
    expect(await File(target).exists(), isFalse);
    final mismatched = env.dir
        .listSync()
        .where((e) => e.path.contains('$target.mismatched-'))
        .toList();
    expect(mismatched, hasLength(1));

    // journal تالف: يُحفظ جانباً ولا يُحذف.
    await File(journal).writeAsString('{not json');
    expect(await service.recover(), 'journal-corrupt');
    expect(await File(journal).exists(), isFalse);
    expect(
        env.dir
            .listSync()
            .where((e) => e.path.contains('restore-journal.json.corrupt-'))
            .length,
        1);
  });

  test('فشل rename أثناء التبديل: الأصل محفوظ', () async {
    final artifact = await backup().create();
    final target = await copyTarget('fault-target.db');
    final staging = path('fault-staging.db');
    await File(target).copy(staging);
    final before = await File(target).readAsBytes();
    final service = RestoreService(
      targetPath: target,
      stagingPath: staging,
      currentAgentId: _agent,
      storage: _FaultyStorage(
        const IoStorageOperations(),
        _FaultPlan()..failRenameToPrefix = '$target.before-restore-',
      ),
    );
    final verification = RestoreVerification(
      manifest: artifact.manifest,
      stagingPath: staging,
      stale: false,
      warnings: const [],
      financial: const {},
    );
    await expectLater(service.commit(verification, authorized: true),
        throwsA(isA<StorageFailure>()));
    expect(await File(target).readAsBytes(), before);
    expect(await File(staging).exists(), isTrue);
  });

  test('كتابة جزئية أثناء staging: الهدف سليم وstaging يُنظَّف', () async {
    final artifact = await backup().create();
    final target = await copyTarget('fault-target2.db');
    final before = await File(target).readAsBytes();
    final staging = path('fault-staging2.db');
    final service = RestoreService(
      targetPath: target,
      stagingPath: staging,
      currentAgentId: _agent,
      storage: _FaultyStorage(
        const IoStorageOperations(),
        _FaultPlan()
          ..failWritePath = staging
          ..partialWrite = true,
      ),
    );
    await expectLater(
      service.verify(
          envelopeJson: artifact.envelopeJson, passphrase: _passphrase),
      throwsA(isA<StorageFailure>()),
    );
    expect(await File(target).readAsBytes(), before);
    expect(await File(staging).exists(), isFalse,
        reason: 'بقي staging نصي بعد الفشل');
  });

  test('فشل قراءة لقطة النسخ: لا نسخة ولا ملف مؤقت دائم', () async {
    final temp = Directory(path('backup-fail-temp'))..createSync();
    final storage = _ReadFailStorage(const IoStorageOperations());
    final service = DatabaseBackupService(
      db: env.db,
      passphrase: _passphrase,
      context: const BackupContext(
          agentId: _agent, deviceId: _deviceA, appVersion: 'test'),
      tempDirectory: temp,
      storage: storage,
    );
    await expectLater(service.create(), throwsA(isA<StorageFailure>()));
    expect(storage.deleted, isNotEmpty, reason: 'لم يُنظَّف الملف المؤقت');
    expect(temp.listSync(), isEmpty);
    expect(await env.db.query('subscribers'), isNotEmpty,
        reason: 'تأثرت قاعدة المصدر');
  });

  test('ENOSPC أثناء كتابة مخرج النسخة: المصدر وآخر نسخة سليمة لا يتغيران',
      () async {
    final outputPath = path('backup-output.enc');
    final first = await backup().create();
    await backup().writeArtifact(first, outputPath);
    final validBytes = await File(outputPath).readAsBytes();
    final sourceBefore = await FinancialIntegrityFingerprint.compute(env.db);

    final plan = _FaultPlan()
      ..failWritePrefix = '$outputPath.writing-'
      ..partialWrite = true;
    final faulty = DatabaseBackupService(
      db: env.db,
      passphrase: _passphrase,
      context: const BackupContext(
          agentId: _agent, deviceId: _deviceA, appVersion: 'test'),
      storage: _FaultyStorage(const IoStorageOperations(), plan),
    );
    final second = await faulty.create();

    await expectLater(faulty.writeArtifact(second, outputPath),
        throwsA(isA<StorageFailure>()));

    // قاعدة المصدر لم تتغير.
    expect(await FinancialIntegrityFingerprint.compute(env.db), sourceBefore);

    // آخر نسخة سليمة بقيت بايتاً ببايت وتُقبل كنسخة صالحة.
    expect(await File(outputPath).readAsBytes(), validBytes);
    final verified = await RestoreService(
      targetPath: path('unused-target.db'),
      stagingPath: path('enospc-stage.db'),
      currentAgentId: _agent,
    ).verify(envelopeJson: utf8.decode(validBytes), passphrase: _passphrase);
    expect(verified.manifest.backupId, first.backupId);

    // المخرج الجزئي لا يُقبل أبداً كنسخة صالحة.
    final partial = plan.lastPartialBytes;
    expect(partial, isNotNull);
    await expectLater(
      BackupEnvelopeV2.open(
          utf8.decode(partial!, allowMalformed: true), _passphrase),
      throwsA(isA<BackupFormatException>()),
    );

    // لا ملف مؤقت متبقٍ.
    expect(
      env.dir.listSync().where((e) => e.path.startsWith('$outputPath.writing-')),
      isEmpty,
    );
  });

  /// ينشر نسخة سليمة أولى، ثم يحقن فشلاً في نشر ثانية، ويتحقق أن المصدر
  /// والبصمة المالية وآخر نسخة سليمة لم تتغير، وأن الجزئي لم يُنشر.
  Future<_FaultPlan> expectPublicationFailure(
    String outputName,
    void Function(_FaultPlan plan, String outputPath) configure,
  ) async {
    final outputPath = path(outputName);
    final first = await backup().create();
    await backup().writeArtifact(first, outputPath);
    final validBytes = await File(outputPath).readAsBytes();
    final sourceBefore = await FinancialIntegrityFingerprint.compute(env.db);

    final plan = _FaultPlan();
    configure(plan, outputPath);
    final faulty = DatabaseBackupService(
      db: env.db,
      passphrase: _passphrase,
      context: const BackupContext(
          agentId: _agent, deviceId: _deviceA, appVersion: 'test'),
      storage: _FaultyStorage(const IoStorageOperations(), plan),
    );
    final second = await faulty.create();
    expect(second.envelopeJson, isNot(first.envelopeJson));

    await expectLater(faulty.writeArtifact(second, outputPath),
        throwsA(isA<StorageFailure>()));

    // المتانة: كتابة مخرج النسخة تطلب flush.
    expect(plan.lastFlush, isTrue);

    // قاعدة المصدر والبصمة المالية لم تتغيرا.
    expect(await FinancialIntegrityFingerprint.compute(env.db), sourceBefore);

    // آخر نسخة سليمة بقيت بايتاً ببايت (لم تُحذف قبل الاستبدال) وتُقبل.
    expect(await File(outputPath).readAsBytes(), validBytes);
    final verified = await RestoreService(
      targetPath: path('unused-$outputName.db'),
      stagingPath: path('staging-$outputName.db'),
      currentAgentId: _agent,
    ).verify(envelopeJson: utf8.decode(validBytes), passphrase: _passphrase);
    expect(verified.manifest.backupId, first.backupId);

    // المخرج الجديد لم يُنشر، ولا ملف مؤقت متبقٍ.
    expect(utf8.decode(validBytes), isNot(second.envelopeJson));
    expect(
      env.dir.listSync().where((e) => e.path.startsWith('$outputPath.writing-')),
      isEmpty,
    );
    return plan;
  }

  test('فشل flush أثناء نشر مخرج النسخة: لا نشر ويبقى السابق سليماً', () async {
    final plan = await expectPublicationFailure('flush-output.enc', (plan, output) {
      plan.failFlushPrefix = '$output.writing-';
    });
    expect(plan.writeAttempts, 1, reason: 'لا إعادة محاولة تدميرية');
  });

  test('فشل rename أثناء نشر مخرج النسخة: لا نشر ويبقى السابق سليماً', () async {
    final plan = await expectPublicationFailure('rename-output.enc', (plan, output) {
      plan.failRenameToPrefix = output;
    });
    expect(plan.renameAttempts, 1, reason: 'لا إعادة محاولة تدميرية');
  });

  test('فشل صلاحيات أثناء نشر مخرج النسخة (محقون): لا نشر ويبقى السابق سليماً',
      () async {
    final plan =
        await expectPublicationFailure('permission-output.enc', (plan, output) {
      plan.failWritePrefix = '$output.writing-';
      plan.writeFailureKind = 'permission_denied';
    });
    expect(plan.writeAttempts, 1, reason: 'لا إعادة محاولة تدميرية');
  });

  test('صلاحيات نظامية (Windows): هدف النسخة للقراءة فقط لا يُستبدل', () async {
    final outputPath = path('native-readonly-output.enc');
    final first = await backup().create();
    await backup().writeArtifact(first, outputPath);
    final validBytes = await File(outputPath).readAsBytes();
    final sourceBefore = await FinancialIntegrityFingerprint.compute(env.db);
    expect(Process.runSync('attrib', ['+R', outputPath]).exitCode, 0);
    addTearDown(() => Process.runSync('attrib', ['-R', outputPath]));
    final second = await backup().create();
    await expectLater(backup().writeArtifact(second, outputPath),
        throwsA(isA<FileSystemException>()));

    expect(await File(outputPath).readAsBytes(), validBytes);
    expect(await FinancialIntegrityFingerprint.compute(env.db), sourceBefore);
    expect(
      env.dir.listSync().where((e) => e.path.startsWith('$outputPath.writing-')),
      isEmpty,
    );
  }, skip: !Platform.isWindows ? 'Windows فقط (سمة للقراءة فقط)' : null);

  test('فشل صلاحيات أثناء staging الاستعادة (محقون): الهدف والنسخة السليمة سليمان',
      () async {
    final artifact = await backup().create();
    final outputPath = path('permission-restore-backup.enc');
    await backup().writeArtifact(artifact, outputPath);
    final validBackupBytes = await File(outputPath).readAsBytes();

    final target = await copyTarget('permission-target.db');
    final targetBefore = await File(target).readAsBytes();
    final fingerprintBefore = await fingerprintOf(target);
    final staging = path('permission-staging.db');

    final plan = _FaultPlan()
      ..failWritePath = staging
      ..writeFailureKind = 'permission_denied';
    final service = RestoreService(
      targetPath: target,
      stagingPath: staging,
      currentAgentId: _agent,
      storage: _FaultyStorage(const IoStorageOperations(), plan),
    );
    await expectLater(
      service.verify(
          envelopeJson: artifact.envelopeJson, passphrase: _passphrase),
      throwsA(isA<StorageFailure>()),
    );

    expect(plan.writeAttempts, 1, reason: 'لا إعادة محاولة تدميرية');
    expect(await File(target).readAsBytes(), targetBefore);
    expect(await fingerprintOf(target), fingerprintBefore);
    expect(await File(outputPath).readAsBytes(), validBackupBytes);
    expect(await File(staging).exists(), isFalse,
        reason: 'بقي staging بعد الفشل');
  });

  test('قفل استعادة نظامي من عملية منفصلة: commit يفشل مغلقاً بلا تعديل',
      () async {
    final artifact = await backup().create();
    final outputPath = path('locked-backup.enc');
    await backup().writeArtifact(artifact, outputPath);
    final validBackupBytes = await File(outputPath).readAsBytes();

    final target = await copyTarget('locked-target.db');
    final targetBefore = await File(target).readAsBytes();
    final fingerprintBefore = await fingerprintOf(target);
    final staging = path('locked-staging.db');
    final service = RestoreService(
        targetPath: target, stagingPath: staging, currentAgentId: _agent);
    final verified = await service.verify(
        envelopeJson: artifact.envelopeJson, passphrase: _passphrase);

    // عملية Dart منفصلة تحمل قفلاً مشتركاً نظامياً على <target>.restore.lock.
    final holder = await Process.start(
      'dart',
      ['run', 'tool/restore_lock_holder.dart', target, 'shared'],
      runInShell: true,
      workingDirectory: Directory.current.path,
    );
    addTearDown(holder.kill);
    final ready = Completer<void>();
    holder.stdout.transform(utf8.decoder).listen((chunk) {
      if (chunk.contains('locked') && !ready.isCompleted) ready.complete();
    });
    final errors = StringBuffer();
    holder.stderr.transform(utf8.decoder).listen(errors.write);
    await ready.future.timeout(const Duration(seconds: 60), onTimeout: () {
      holder.kill();
      throw StateError('لم تحصل العملية المنفصلة على القفل: $errors');
    });

    await expectLater(service.commit(verified, authorized: true),
        throwsA(isA<RestoreLockTimeout>()));

    expect(await File(target).readAsBytes(), targetBefore);
    expect(await fingerprintOf(target), fingerprintBefore);
    expect(await File(outputPath).readAsBytes(), validBackupBytes);
    expect(await File(staging).exists(), isTrue,
        reason: 'حُذف staging رغم الفشل');
    expect(await File('$target.restore-journal.json').exists(), isFalse);
    expect(await File(RestoreCoordinator.intentPathFor(target)).exists(), isFalse);
    expect(
      env.dir.listSync().where((e) => e.path.contains('.restore-candidate-')),
      isEmpty,
    );

    holder.stdin.writeln('go');
    await holder.stdin.flush();
    await holder.exitCode.timeout(const Duration(seconds: 30));
  });

  test('فشل حذف مؤقت النسخة بعد نجاحها: يُسجَّل دواماً ويُستعاد تحت القفل',
      () async {
    final temp = Directory(path('cleanup-success-temp'))..createSync();
    final plan = _FaultPlan()..failDeletePrefix = temp.path;
    final service = DatabaseBackupService(
      db: env.db,
      passphrase: _passphrase,
      context: const BackupContext(
          agentId: _agent, deviceId: _deviceA, appVersion: 'test'),
      tempDirectory: temp,
      storage: _FaultyStorage(const IoStorageOperations(), plan),
    );
    final sourceBefore = await FinancialIntegrityFingerprint.compute(env.db);

    final artifact = await service.create();
    expect(artifact.envelopeJson, isNotEmpty);
    expect(temp.listSync(), isNotEmpty, reason: 'لم يُحقن فشل الحذف');
    final journalPath = '${env.dbPath}.staging-cleanup.json';
    final journalText = await File(journalPath).readAsString();
    expect(journalText, isNot(contains(_passphrase)));
    expect(journalText, isNot(contains('milano.db-backup')));
    expect(journalText, isNot(contains(artifact.envelopeJson)));

    await closeEnvDatabase();
    final recovery = DatabaseBackupService(
      db: env.db,
      passphrase: _passphrase,
      context: const BackupContext(
          agentId: _agent, deviceId: _deviceA, appVersion: 'test'),
    );
    final report = await recovery.recoverPendingCleanup();
    expect(report.deleted, isNotEmpty);
    expect(temp.listSync(), isEmpty);
    expect(await File(journalPath).exists(), isFalse);

    final after = await dbState(env.dbPath);
    expect(after.fingerprint, sourceBefore);
    expect(after.integrity, 'ok');

    final again = await recovery.recoverPendingCleanup();
    expect(again.deleted, isEmpty);
  });

  test('فشل النسخ مع فشل التنظيف: الخطأ الأصلي يبقى ويُستعاد التنظيف', () async {
    final temp = Directory(path('cleanup-fail-temp'))..createSync();
    final plan = _FaultPlan()
      ..failReadPrefix = temp.path
      ..failDeletePrefix = temp.path;
    final service = DatabaseBackupService(
      db: env.db,
      passphrase: _passphrase,
      context: const BackupContext(
          agentId: _agent, deviceId: _deviceA, appVersion: 'test'),
      tempDirectory: temp,
      storage: _FaultyStorage(const IoStorageOperations(), plan),
    );
    final sourceBefore = await FinancialIntegrityFingerprint.compute(env.db);

    await expectLater(
      service.create(),
      throwsA(isA<StorageFailure>()
          .having((e) => e.operation, 'operation', 'read')),
    );

    expect(temp.listSync(), isNotEmpty);
    final journalPath = '${env.dbPath}.staging-cleanup.json';
    expect(await File(journalPath).exists(), isTrue);

    await closeEnvDatabase();
    final recovery = DatabaseBackupService(
      db: env.db,
      passphrase: _passphrase,
      context: const BackupContext(
          agentId: _agent, deviceId: _deviceA, appVersion: 'test'),
    );
    final report = await recovery.recoverPendingCleanup();
    expect(report.deleted, isNotEmpty);
    expect(temp.listSync(), isEmpty);
    expect(await File(journalPath).exists(), isFalse);

    final after = await dbState(env.dbPath);
    expect(after.fingerprint, sourceBefore);
    expect(after.integrity, 'ok');
  });

  test('فشل التحقق من الاستعادة مع فشل حذف staging: الخطأ الأصلي يبقى ويُستعاد',
      () async {
    final artifact = await backup().create();
    final outputPath = path('cleanup-restore-backup.enc');
    await backup().writeArtifact(artifact, outputPath);
    final backupBytes = await File(outputPath).readAsBytes();

    // صف أحدث من النسخة → التحقق يفشل بعد كتابة staging.
    await env.db.insert('settings', {
      'key': 'cleanup-newer',
      'value_json': '1',
      'updated_at': 'now',
    });
    final target = await copyTarget('cleanup-target.db');
    final targetBefore = await File(target).readAsBytes();
    final beforeState = await dbState(target);

    final staging = path('cleanup-staging.db');
    final plan = _FaultPlan()..failDeletePrefix = staging;
    final service = RestoreService(
      targetPath: target,
      stagingPath: staging,
      currentAgentId: _agent,
      storage: _FaultyStorage(const IoStorageOperations(), plan),
    );
    await expectLater(
      service.verify(
          envelopeJson: artifact.envelopeJson, passphrase: _passphrase),
      throwsA(isA<StaleBackupException>()),
    );

    expect(await File(staging).exists(), isTrue);
    final journalPath = '$target.staging-cleanup.json';
    final journalText = await File(journalPath).readAsString();
    expect(journalText, isNot(contains(_passphrase)));
    expect(journalText, isNot(contains('milano.db-backup')));
    expect(await File(target).readAsBytes(), targetBefore);
    expect(await File(outputPath).readAsBytes(), backupBytes);

    final recovery = RestoreService(
        targetPath: target, stagingPath: staging, currentAgentId: _agent);
    final report = await recovery.recoverPendingCleanup();
    expect(report.deleted, contains(staging));
    expect(await File(staging).exists(), isFalse);
    expect(await File(journalPath).exists(), isFalse);

    final afterState = await dbState(target);
    expect(afterState.fingerprint, beforeState.fingerprint);
    expect(afterState.integrity, 'ok');

    final again = await recovery.recoverPendingCleanup();
    expect(again.deleted, isEmpty);
  });

  test('استعادة التنظيف لا تحذف القاعدة النشطة ولا نسخة التراجع ولا آخر نسخة',
      () async {
    final target = await copyTarget('protect-target.db');
    final rollback = '$target.before-restore-test';
    await File(rollback).writeAsString('ROLLBACK-DB');
    final lastBackup = path('protect-backup.enc');
    final artifact = await backup().create();
    await backup().writeArtifact(artifact, lastBackup);

    final staging = path('protect-staging.db');
    await File(staging).writeAsString('PLAINTEXT-STAGING');
    final stale = '$staging.stale-old';
    await File(stale).writeAsString('OLD-STAGING');

    final journalPath = '$target.staging-cleanup.json';
    await File(journalPath).writeAsString(jsonEncode({
      'version': 1,
      'entries': [
        for (final p in [target, rollback, lastBackup, staging, stale])
          {
            'path': p,
            'kind': 'restore-staging',
            'root': staging,
            'recordedAt': 't',
          },
      ],
    }));

    final targetBefore = await File(target).readAsBytes();
    final rollbackBefore = await File(rollback).readAsBytes();
    final backupBefore = await File(lastBackup).readAsBytes();
    final stateBefore = await dbState(target);

    final service = RestoreService(
        targetPath: target, stagingPath: staging, currentAgentId: _agent);
    final report = await service.recoverPendingCleanup();
    expect(report.deleted.toSet(), {staging, stale});
    expect(report.refused.toSet(), {target, rollback, lastBackup});

    expect(await File(target).readAsBytes(), targetBefore);
    expect(await File(rollback).readAsBytes(), rollbackBefore);
    expect(await File(lastBackup).readAsBytes(), backupBefore);
    final stateAfter = await dbState(target);
    expect(stateAfter.fingerprint, stateBefore.fingerprint);
    expect(stateAfter.integrity, 'ok');

    final again = await service.recoverPendingCleanup();
    expect(again.deleted, isEmpty);
    expect(again.refused.toSet(), {target, rollback, lastBackup});
  });

  test('نسخة أثناء كتابة متزامنة: لقطة متماسكة بلا أزواج ناقصة', () async {
    final port = ReceivePort();
    addTearDown(port.close);
    final iterator = StreamIterator<dynamic>(port);
    final isolate = await Isolate.spawn(
        _pairedWriter, [port.sendPort, env.dbPath, 40]);
    addTearDown(isolate.kill);
    await iterator.moveNext(); // started
    expect(iterator.current, 'started');

    final artifact = await backup().create();
    while (await iterator.moveNext()) {
      if ('${iterator.current}' == 'done') break;
    }

    final staging = path('concurrent-stage.db');
    final service = RestoreService(
      targetPath: path('unused-target.db'),
      stagingPath: staging,
      currentAgentId: _agent,
    );
    final verified = await service.verify(
        envelopeJson: artifact.envelopeJson, passphrase: _passphrase);
    expect(verified.manifest.tableCounts['transactions'], greaterThan(0));

    final db = await SqlCipherDatabaseCipher(factory: databaseFactory)
        .openEncrypted(staging,
            key: await BackupEnvelopeV2.deriveDatabaseKey(
              passphrase: _passphrase,
              salt: base64Decode(artifact.manifest.databaseSalt),
            ));
    try {
      final pairs = await db.rawQuery('''
        SELECT t.op_id AS op FROM transactions t
        LEFT JOIN settings s ON s.key = t.op_id
        WHERE t.op_id LIKE 'pair-%' AND s.key IS NULL
      ''');
      expect(pairs, isEmpty, reason: 'حركة بلا إعدادها: زوج غير مكتمل');
      expect(await db.rawQuery('PRAGMA integrity_check'), [
        {'integrity_check': 'ok'}
      ]);
    } finally {
      await db.close();
    }
  });

  test('حداثة النسخة من سجل العمليات الدائم وكشف الانحراف', () async {
    await env.db.insert('operation_events', {
      'op_id': 'o1',
      'event': 'claimed',
      'at': 't1',
    });
    await env.db.insert('operation_events', {
      'op_id': 'o1',
      'event': 'committed',
      'at': 't2',
    });
    final artifact = await backup().create();
    final staging = path('stage-history.db');
    final service = RestoreService(
      targetPath: env.dbPath,
      stagingPath: staging,
      currentAgentId: _agent,
    );

    await env.db.insert('operation_events', {
      'op_id': 'o2',
      'event': 'claimed',
      'at': 't3',
    });
    await expectLater(
      service.verify(envelopeJson: artifact.envelopeJson, passphrase: _passphrase),
      throwsA(isA<StaleBackupException>()),
    );
    expect(File(staging).existsSync(), isFalse,
        reason: 'بقيت لقطة staging بعد فشل التحقق');
    final older = await service.verify(
      envelopeJson: artifact.envelopeJson,
      passphrase: _passphrase,
      allowOlder: true,
    );
    expect(older.stale, isTrue);

    // انحراف: تعديل حدث قديم داخل البادئة (بلا تغيير العدد).
    await env.db.update('operation_events', {'at': 'tampered'},
        where: "op_id = 'o1' AND event = 'claimed'");
    await expectLater(
      service.verify(
        envelopeJson: artifact.envelopeJson,
        passphrase: _passphrase,
        allowOlder: true,
      ),
      throwsA(isA<DivergentOperationHistoryException>()),
    );
  });

  test('R05: تاريخ مفقود/مقطوع لا يُصنَّف انحرافاً', () async {
    await env.db.insert('operation_events', {
      'op_id': 'o1',
      'event': 'claimed',
      'at': 't1',
    });
    await env.db.insert('operation_events', {
      'op_id': 'o1',
      'event': 'committed',
      'at': 't2',
    });
    final artifact = await backup().create();
    // فقدان الأحداث بالكامل (تاريخ مقطوع): لا ادعاء انحراف.
    await env.db.delete('operation_events');
    final service = RestoreService(
      targetPath: env.dbPath,
      stagingPath: path('stage-r05.db'),
      currentAgentId: _agent,
    );
    final verified = await service.verify(
      envelopeJson: artifact.envelopeJson,
      passphrase: _passphrase,
      allowOlder: true,
    );
    expect(verified.stale, isFalse);
    expect(verified.warnings.join(' '), contains('أحدث'));
  });

  test('الاستعادة ترفض الاتصالات النشطة على الهدف', () async {
    final target = await copyTarget('live-coord.db');
    final artifact = await backup().create();
    final service = RestoreService(
      targetPath: target,
      stagingPath: path('stage-coord.db'),
      currentAgentId: _agent,
    );
    final verified = await service.verify(
        envelopeJson: artifact.envelopeJson, passphrase: _passphrase);

    final first = await databaseFactory
        .openDatabase(target, options: OpenDatabaseOptions(singleInstance: false));
    final second = await databaseFactory
        .openDatabase(target, options: OpenDatabaseOptions(singleInstance: false));
    DatabaseScheduler.register(first);
    DatabaseScheduler.register(second);
    await expectLater(
        service.commit(verified, authorized: true), throwsStateError);

    DatabaseScheduler.unregister(first);
    DatabaseScheduler.unregister(second);
    await first.close();
    await second.close();
    final outcome = await service.commit(verified, authorized: true);
    expect(outcome.committed, isTrue);
  });

  test('تنظيف بقايا staging بعد انقطاع الاستعادة', () async {
    final target = await copyTarget('live-clean.db');
    final artifact = await backup().create();
    final staging = path('stage-clean.db');
    final service = RestoreService(
      targetPath: target,
      stagingPath: staging,
      currentAgentId: _agent,
      onPhase: (phase) async {
        if (phase == 'moved-before') throw StateError('انقطاع مُحاكى');
      },
    );
    final verified = await service.verify(
        envelopeJson: artifact.envelopeJson, passphrase: _passphrase);
    await expectLater(
        service.commit(verified, authorized: true), throwsStateError);
    // staging المشفّر يُحذف قبل التبديل؛ لا تبقى نسخة نصية.
    expect(File(staging).existsSync(), isFalse);
    final recovered = await service.recoverAndCleanupOnStartup();
    expect(recovered, 'rolled-back');
    expect(File(staging).existsSync(), isFalse,
        reason: 'بقي ملف staging بعد الاستعادة عند البدء');
    expect(File(target).existsSync(), isTrue);
  });
}
