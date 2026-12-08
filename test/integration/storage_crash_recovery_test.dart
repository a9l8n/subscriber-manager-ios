// R07 Phase 3: انهيار حقيقي (عملية مستقلة تُنهى قسرياً) أثناء النسخ والتحقق
// والمرشّح والتنظيف والاسترداد، ثم إعادة تشغيل واسترداد بالكود الحقيقي.
@Tags(['integration'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:wakeel_app/data/backup/database_backup_service.dart';
import 'package:wakeel_app/data/backup/financial_integrity_fingerprint.dart';
import 'package:wakeel_app/data/backup/restore_service.dart';
import 'package:wakeel_app/data/db/database.dart';

import '../support/financial_fixtures.dart';
import '../support/relational_env.dart';

const String _passphrase = 'synthetic backup passphrase';

Future<String> _sha256Text(String text) async {
  final digest = await Sha256().hash(utf8.encode(text));
  return digest.bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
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

  Future<String> makeTarget(String name) async {
    final target = path(name);
    await env.db.rawQuery("VACUUM INTO '${target.replaceAll("'", "''")}'");
    return target;
  }

  Future<String> fingerprintOf(String dbPath) async {
    final db =
        await openDatabase(dbPath, readOnly: true, singleInstance: false);
    try {
      return await FinancialIntegrityFingerprint.compute(db);
    } finally {
      await db.close();
    }
  }

  /// يشغّل العملية الفرعية حتى تُنهي نفسها قسرياً عند [mode].
  Future<int> crashAt(String mode, {String sha = ''}) async {
    final marker =
        File('${env.dir.path}${Platform.pathSeparator}reached-$mode');
    final process = await Process.start(
      'dart',
      ['tool/storage_crash_child.dart', mode, env.dir.path, sha],
      runInShell: true,
      workingDirectory: Directory.current.path,
    );
    final errors = StringBuffer();
    process.stderr.transform(utf8.decoder).listen(errors.write);
    process.stdout.drain<void>();
    final deadline = DateTime.now().add(const Duration(seconds: 120));
    while (!marker.existsSync() && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(marker.existsSync(), isTrue,
        reason: 'لم تصل العملية للنقطة $mode: $errors');
    final code = await process.exitCode.timeout(const Duration(seconds: 60));
    expect(code, isNot(0), reason: 'لم تُنهَ العملية قسرياً');
    expect(int.parse(marker.readAsStringSync().trim()), isNot(pid));
    return code;
  }

  test('انهيار أثناء النسخ: تنظيف الحمولة المؤقتة عند إعادة التشغيل', () async {
    final source = await makeTarget('source.db');
    final sourceFingerprint = await fingerprintOf(source);
    final lastBackup = path('last-good.enc');
    await File(lastBackup).writeAsString('LAST-GOOD-BACKUP');

    await crashAt('backup-temp');
    expect(Directory(path('backup-temp')).listSync(), isNotEmpty);

    final sourceDb = await databaseFactory.openDatabase(source,
        options: OpenDatabaseOptions(singleInstance: false));
    try {
      final service = DatabaseBackupService(
        db: sourceDb,
        passphrase: _passphrase,
        context: const BackupContext(
            agentId: 'agent', deviceId: 'device', appVersion: 'test'),
      );
      final report = await service.recoverPendingCleanup();
      expect(report.deleted, isNotEmpty);
      final again = await service.recoverPendingCleanup();
      expect(again.deleted, isEmpty);
    } finally {
      await sourceDb.close();
    }

    expect(Directory(path('backup-temp')).listSync(), isEmpty);
    expect(await File('$source.staging-cleanup.json').exists(), isFalse);
    expect(await File(lastBackup).readAsString(), 'LAST-GOOD-BACKUP');
    expect(await fingerprintOf(source), sourceFingerprint);
  });

  test('انهيار أثناء التحقق: عائلة staging تُنظَّف والهدف سليم', () async {
    final target = await makeTarget('target.db');
    final fingerprint = await fingerprintOf(target);
    final staging = path('staging.db');

    await crashAt('verify-staging');
    expect(await File(staging).exists(), isTrue);

    final db =
        await WakeelDatabase.open(path: target, restoreStagingPath: staging);
    await db.close();

    for (final suffix in ['', '-wal', '-shm', '.stale-old']) {
      expect(await File('$staging$suffix').exists(), isFalse,
          reason: 'بقيت staging$suffix');
    }
    expect(await fingerprintOf(target), fingerprint);
  });

  test('انهيار بعد إنشاء المرشّح: المرشّح اليتيم يُحذف والهدف سليم', () async {
    final target = await makeTarget('target.db');
    final fingerprint = await fingerprintOf(target);
    final candidate = '$target.restore-candidate-2026.db';

    await crashAt('candidate');
    expect(await File(candidate).exists(), isTrue);

    final db = await WakeelDatabase.open(
        path: target, restoreStagingPath: path('staging.db'));
    await db.close();

    for (final suffix in ['', '-wal', '-shm']) {
      expect(await File('$candidate$suffix').exists(), isFalse);
    }
    expect(await fingerprintOf(target), fingerprint);
  });

  test('انهيار داخل التنظيف نفسه: السجل القديم لا يمنع إكماله', () async {
    final target = await makeTarget('target.db');
    final staging = path('staging.db');
    final rollback = '$target.before-restore-protected';
    await File(rollback).writeAsString('ORIGINAL-ROLLBACK');
    final lastBackup = path('last-good.enc');
    await File(lastBackup).writeAsString('LAST-BACKUP');
    final targetBytes = await File(target).readAsBytes();

    await crashAt('cleanup-recovery');
    expect(await File(staging).exists(), isFalse,
        reason: 'حُذف قبل الانهيار');
    expect(await File('$staging-wal').exists(), isTrue);

    final service = RestoreService(
        targetPath: target, stagingPath: staging, currentAgentId: 'agent');
    final report = await service.recoverPendingCleanup();
    expect(report.deleted.toSet(), {'$staging-wal', '$staging.stale-1'});
    final again = await service.recoverPendingCleanup();
    expect(again.deleted, isEmpty);

    expect(await File('$target.staging-cleanup.json').exists(), isFalse);
    expect(await File(target).readAsBytes(), targetBytes);
    expect(await File(rollback).readAsString(), 'ORIGINAL-ROLLBACK');
    expect(await File(lastBackup).readAsString(), 'LAST-BACKUP');
  });

  test('انهيار داخل الاسترداد: إعادة التشغيل تكمل بلا فقدان أو تكرار',
      () async {
    final target = await makeTarget('target.db');
    final originalBytes = await File(target).readAsBytes();
    final fingerprint = await fingerprintOf(target);
    final txCount = await _count(target, 'transactions');

    await crashAt('recovery-crash', sha: await _sha256Text('STAGING'));

    final service = RestoreService(
        targetPath: target, stagingPath: path('staging.db'),
        currentAgentId: 'agent');
    final first = await service.recoverForStartup();
    expect(first.restore, 'rolled-back');
    final second = await service.recoverForStartup();
    expect(second.restore, 'already-rolled-back');

    expect(await File(target).readAsBytes(), originalBytes);
    expect(await fingerprintOf(target), fingerprint);
    expect(await _count(target, 'transactions'), txCount,
        reason: 'تكرار أو فقدان عمليات مالية');
  });

  test('journal بحالة done لا يُتراجع عنه بعد إعادة التشغيل', () async {
    final target = await makeTarget('target.db');
    await crashAt('commit-done', sha: await _sha256Text('NEW-DATABASE'));

    final service = RestoreService(
        targetPath: target, stagingPath: path('staging.db'),
        currentAgentId: 'agent');
    expect(await service.recover(), 'already-done');
    expect(await File(target).readAsString(), 'NEW-DATABASE');
    expect(await File('$target.before-restore-harness').readAsString(),
        'OLD-DATABASE');
  });
}

Future<int> _count(String dbPath, String table) async {
  final db =
      await openDatabase(dbPath, readOnly: true, singleInstance: false);
  try {
    final rows = await db.rawQuery('SELECT COUNT(*) AS n FROM $table');
    return (rows.first['n'] as num).toInt();
  } finally {
    await db.close();
  }
}
