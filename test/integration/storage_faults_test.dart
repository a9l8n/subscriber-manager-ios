// R07 Phase 3: حقن أعطال التخزين في مساري النسخ والاستعادة (امتلاء، فشل كتابة/
// مزامنة/إعادة تسمية/حذف، سجل تنظيف تالف، بقايا WAL/SHM).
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
import 'package:wakeel_app/data/backup/staging_cleanup_journal.dart';
import 'package:wakeel_app/data/backup/storage_operations.dart';
import 'package:wakeel_app/data/db/database.dart';

import '../support/financial_fixtures.dart';
import '../support/relational_env.dart';

const String _passphrase = 'synthetic backup passphrase';
const String _agent = 'agent-synthetic-1';

class _Plan {
  String? failWritePath;
  String? failWritePrefix;
  String failureKind = 'enospc';
  bool partialWrite = false;
  String? failFlushPath;
  String? failRenameFromSuffix;
  String? failRenameTo;
  String? failDeletePrefix;
  bool createWalOnStagingWrite = false;
}

class _FaultyStorage implements StorageOperations {
  _FaultyStorage(this.inner, this.plan);
  final StorageOperations inner;
  final _Plan plan;

  @override
  Future<bool> exists(String path) => inner.exists(path);

  @override
  Future<List<int>> readBytes(String path) => inner.readBytes(path);

  @override
  Future<void> writeBytes(String path, List<int> bytes, {bool flush = true}) async {
    final matches = plan.failWritePath == path ||
        (plan.failWritePrefix != null && path.startsWith(plan.failWritePrefix!));
    if (matches && plan.createWalOnStagingWrite) {
      // محاكاة مرافقات SQLite المتبقية حتى لو فشلت الكتابة الأساسية.
      await inner.writeBytes('$path-wal', utf8.encode('WAL'));
      await inner.writeBytes('$path-shm', utf8.encode('SHM'));
    }
    if (matches) {
      if (plan.partialWrite) {
        await inner.writeBytes(path, bytes.sublist(0, bytes.length ~/ 2));
      }
      throw StorageFailure('write', path, plan.failureKind);
    }
    if (plan.failFlushPath == path && flush) {
      await inner.writeBytes(path, bytes, flush: false);
      throw StorageFailure('write', path, 'flush');
    }
    await inner.writeBytes(path, bytes, flush: flush);
  }

  @override
  Future<void> rename(String from, String to) {
    if ((plan.failRenameFromSuffix != null &&
            from.endsWith(plan.failRenameFromSuffix!)) ||
        (plan.failRenameTo != null && to.startsWith(plan.failRenameTo!))) {
      throw StorageFailure('rename', to, 'rename_failed');
    }
    return inner.rename(from, to);
  }

  @override
  Future<void> delete(String path) {
    if (plan.failDeletePrefix != null &&
        path.startsWith(plan.failDeletePrefix!)) {
      throw StorageFailure('delete', path, 'delete_failed');
    }
    return inner.delete(path);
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

  DatabaseBackupService backup() => DatabaseBackupService(
        db: env.db,
        passphrase: _passphrase,
        context: const BackupContext(
            agentId: _agent, deviceId: 'device-A', appVersion: 'test'),
      );

  Future<String> makeTarget(String name) async {
    final target = path(name);
    await env.db.rawQuery("VACUUM INTO '${target.replaceAll("'", "''")}'");
    return target;
  }

  Future<String> fingerprintOf(String dbPath) async {
    final db = await openDatabase(dbPath,
        readOnly: true, singleInstance: false);
    try {
      final rows = await db.rawQuery('PRAGMA integrity_check');
      final counts = await db.rawQuery(
          'SELECT COUNT(*) AS n FROM transactions');
      return '${rows.first.values.first}:${counts.first['n']}';
    } finally {
      await db.close();
    }
  }

  void expectNoMarker(Iterable<FileSystemEntity> entities, String marker) {
    for (final entity in entities) {
      if (entity is! File) continue;
      final text = utf8.decode(entity.readAsBytesSync(), allowMalformed: true);
      expect(text, isNot(contains(marker)),
          reason: 'تسرّبت العلامة النصية إلى ${entity.path}');
    }
  }

  test('امتلاء القرص أثناء كتابة staging: الهدف والنسخة سليمان ولا staging',
      () async {
    final artifact = await backup().create();
    final target = await makeTarget('enospc-target.db');
    final targetBytes = await File(target).readAsBytes();
    final targetState = await fingerprintOf(target);
    final staging = path('enospc-staging.db');

    final service = RestoreService(
      targetPath: target,
      stagingPath: staging,
      currentAgentId: _agent,
      storage: _FaultyStorage(
          const IoStorageOperations(),
          _Plan()
            ..failWritePath = staging
            ..failureKind = 'enospc'),
    );
    await expectLater(
      service.verify(
          envelopeJson: artifact.envelopeJson, passphrase: _passphrase),
      throwsA(isA<StorageFailure>()),
    );
    expect(await File(staging).exists(), isFalse);
    expect(await File(target).readAsBytes(), targetBytes);
    expect(await fingerprintOf(target), targetState);
  });

  test('فشل flush بعد كتابة staging كاملة: لا يُقبل الجزئي ويُنظَّف',
      () async {
    final artifact = await backup().create();
    final target = await makeTarget('flush-target.db');
    final targetBytes = await File(target).readAsBytes();
    final staging = path('flush-staging.db');

    final service = RestoreService(
      targetPath: target,
      stagingPath: staging,
      currentAgentId: _agent,
      storage: _FaultyStorage(
          const IoStorageOperations(),
          _Plan()..failFlushPath = staging),
    );
    await expectLater(
      service.verify(
          envelopeJson: artifact.envelopeJson, passphrase: _passphrase),
      throwsA(isA<StorageFailure>()),
    );
    expect(await File(staging).exists(), isFalse);
    expect(await File(target).readAsBytes(), targetBytes);
  });

  test('فشل إعادة تسمية أثناء تحويل حمولة قديمة: لا نص ولا ملف مشفّر وسيط',
      () async {
    const marker = 'R07-PHASE3-LEGACY-MARKER';
    await env.db.insert('settings', {
      'key': 'marker',
      'value_json': jsonEncode(marker),
      'updated_at': 'now',
    });
    final v2 = await backup().create();
    final plainPath = path('legacy-plain.db');
    await env.db.rawQuery("VACUUM INTO '${plainPath.replaceAll("'", "''")}'");
    final plainBytes = await File(plainPath).readAsBytes();
    await File(plainPath).delete();
    final manifestJson = v2.manifest.toJson()
      ..remove('databaseEncryption')
      ..remove('databaseSalt');
    final legacyEnvelope = await BackupEnvelopeV2.seal(
      databaseBytes: Uint8List.fromList(plainBytes),
      manifest: BackupManifest.fromJson(manifestJson),
      passphrase: _passphrase,
    );

    final staging = path('legacy-convert-staging.db');
    final service = RestoreService(
      targetPath: path('legacy-convert-target.db'),
      stagingPath: staging,
      currentAgentId: _agent,
      storage: _FaultyStorage(
          const IoStorageOperations(),
          _Plan()
            ..failRenameFromSuffix = '.enc'
            ..failRenameTo = staging),
    );
    await expectLater(
      service.verify(envelopeJson: legacyEnvelope, passphrase: _passphrase),
      throwsA(isA<StorageFailure>()),
    );
    expect(await File(staging).exists(), isFalse);
    expect(await File('$staging.enc').exists(), isFalse);
    expectNoMarker(
      env.dir.listSync().where((e) => !e.path.startsWith(env.dbPath)),
      marker,
    );
  });

  test('فشل حذف staging و-WAL/SHM: يُسجَّل دواماً ويُستعاد تحت القفل',
      () async {
    final artifact = await backup().create();
    await env.db.insert('settings', {
      'key': 'newer-than-backup',
      'value_json': '1',
      'updated_at': 'now',
    });
    final target = await makeTarget('cleanup-fault-target.db');
    final targetBytes = await File(target).readAsBytes();
    final staging = path('cleanup-fault-staging.db');

    final service = RestoreService(
      targetPath: target,
      stagingPath: staging,
      currentAgentId: _agent,
      storage: _FaultyStorage(
          const IoStorageOperations(),
          _Plan()
            ..failDeletePrefix = staging
            ..createWalOnStagingWrite = true
            ..failWritePath = staging),
    );
    // كتابة staging نفسها تفشل عمداً بعد إنشاء WAL/SHM مصطنعين.
    await expectLater(
      service.verify(
          envelopeJson: artifact.envelopeJson, passphrase: _passphrase),
      throwsA(isA<StorageFailure>()),
    );
    expect(await File('$staging-wal').exists(), isTrue);
    expect(await File('$staging-shm').exists(), isTrue);
    final journalPath = '$target.staging-cleanup.json';
    expect(await File(journalPath).exists(), isTrue);
    expect(await File(target).readAsBytes(), targetBytes);

    final recovery = RestoreService(
        targetPath: target, stagingPath: staging, currentAgentId: _agent);
    final report = await recovery.recoverPendingCleanup();
    expect(report.deleted, containsAll(['$staging-wal', '$staging-shm']));
    expect(await File('$staging-wal').exists(), isFalse);
    expect(await File('$staging-shm').exists(), isFalse);
    expect(await File(journalPath).exists(), isFalse);
    expect(await File(target).readAsBytes(), targetBytes);
    expect((await recovery.recoverPendingCleanup()).deleted, isEmpty);
  });

  test('سجل تنظيف تالف: فشل مغلق ولا يُحذف أي ملف', () async {
    final target = await makeTarget('corrupt-journal-target.db');
    final victim = path('corrupt-journal-victim.tmp');
    await File(victim).writeAsString('VICTIM');
    final journal = '$target.staging-cleanup.json';
    await File(journal)
        .writeAsString('{"version":1,"entries":[{"path":');

    final service = RestoreService(
        targetPath: target,
        stagingPath: path('corrupt-journal-staging.db'),
        currentAgentId: _agent);
    await expectLater(service.recoverPendingCleanup(),
        throwsA(isA<StagingCleanupJournalException>()));
    expect(await File(victim).exists(), isTrue);
    expect(await File(journal).exists(), isTrue);
  });
}
