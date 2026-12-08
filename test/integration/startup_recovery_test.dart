// R07 Phase 3: بوابة الاسترداد عند بدء التشغيل قبل فتح القاعدة للاستخدام.
@Tags(['integration'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:wakeel_app/data/backup/financial_integrity_fingerprint.dart';
import 'package:wakeel_app/data/backup/restore_service.dart';
import 'package:wakeel_app/data/backup/startup_recovery.dart';
import 'package:wakeel_app/data/db/database.dart';

import '../support/financial_fixtures.dart';
import '../support/relational_env.dart';

Future<String> _sha256File(String path) async {
  final digest = await Sha256().hash(await File(path).readAsBytes());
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
    await env.db
        .rawQuery("VACUUM INTO '${target.replaceAll("'", "''")}'");
    return target;
  }

  Future<String> fingerprintOf(String dbPath) async {
    final db = await openDatabase(dbPath,
        readOnly: true, singleInstance: false);
    try {
      return await FinancialIntegrityFingerprint.compute(db);
    } finally {
      await db.close();
    }
  }

  test('حالة needs-manual تمنع الفتح، والاسترداد اليدوي ثم الآلي يعيد الأصل',
      () async {
    final target = await makeTarget('startup-manual.db');
    final fingerprint = await fingerprintOf(target);
    final staging = path('startup-manual-staging.db');
    final before = '$target.before-restore-x';
    final savedOriginal = '$target.saved-original';
    await File(target).rename(savedOriginal);
    await File(staging).writeAsString('ENCRYPTED-STAGING');
    await File('$target.restore-journal.json').writeAsString(jsonEncode({
      'phase': 'prepared',
      'target': target,
      'staging': staging,
      'before': before,
      'stagingSha256': await _sha256File(staging),
      'backupId': 'x',
      'at': 'x',
    }));

    await expectLater(
      WakeelDatabase.open(path: target, restoreStagingPath: staging),
      throwsA(isA<UnstableDatabaseException>()),
    );
    // لم تُنشأ قاعدة فارغة ولا فُتح اتصال عادي.
    expect(await File(target).exists(), isFalse);
    expect(await File(staging).exists(), isFalse,
        reason: 'بقيت staging رغم أنها من عائلة التنظيف');
    expect(await File('$target.restore-journal.json').exists(), isTrue);

    // قرار يدوي: إعادة الأصل إلى مسار before المذكور في السجل.
    await File(savedOriginal).rename(before);
    final db =
        await WakeelDatabase.open(path: target, restoreStagingPath: staging);
    await db.close();
    expect(await fingerprintOf(target), fingerprint);
    expect(await File(before).exists(), isFalse);
  });

  test('journal تالف: يُحفظ جانباً ويُمنع الفتح حتى قرار يدوي', () async {
    final target = await makeTarget('startup-corrupt.db');
    final journal = '$target.restore-journal.json';
    await File(journal).writeAsString('{not json');

    await expectLater(
      WakeelDatabase.open(path: target),
      throwsA(isA<UnstableDatabaseException>()),
    );
    expect(await File(journal).exists(), isFalse);
    final corrupt = env.dir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.contains('restore-journal.json.corrupt-'))
        .toList();
    expect(corrupt, hasLength(1));
    expect(await corrupt.single.readAsString(), '{not json');

    // الفتح التالي ما زال ممنوعاً: وجود journal تالف غير مُراجَع كافٍ.
    await expectLater(
      WakeelDatabase.open(path: target),
      throwsA(isA<UnstableDatabaseException>()),
    );

    // قرار يدوي: التخلص من سجل الحالة المجهولة بعد المراجعة.
    await corrupt.single.delete();
    final db = await WakeelDatabase.open(path: target);
    await db.close();
  });

  test('مرشّح استعادة يتيم يُنظَّف عند الفتح والهدف لا يتغيّر', () async {
    final target = await makeTarget('startup-candidate.db');
    final fingerprint = await fingerprintOf(target);
    final candidate = '$target.restore-candidate-2026.db';
    await File(candidate).writeAsString('CANDIDATE');
    await File('$candidate-wal').writeAsString('WAL');
    await File('$candidate-shm').writeAsString('SHM');

    final db =
        await WakeelDatabase.open(path: target, restoreStagingPath: path('startup-candidate-staging.db'));
    await db.close();
    expect(await File(candidate).exists(), isFalse);
    expect(await File('$candidate-wal').exists(), isFalse);
    expect(await File('$candidate-shm').exists(), isFalse);
    expect(await fingerprintOf(target), fingerprint);
  });

  test('سجل تنظيف تالف: فشل مغلق ولا يُحذف شيء', () async {
    final target = await makeTarget('startup-journal-corrupt.db');
    final journal = '$target.staging-cleanup.json';
    await File(journal).writeAsString('{"version":1,"entries":"not-a-list"}');

    await expectLater(
      WakeelDatabase.open(path: target),
      throwsA(isA<UnstableDatabaseException>()),
    );
    expect(await File(journal).exists(), isTrue,
        reason: 'سجل تالف لا يُحذف بصمت');
  });

  test('مجلد نسخ مؤقت يتيم يُنظَّف والمحتوى غير المعروف يُترك', () async {
    final target = await makeTarget('startup-orphan-temp.db');
    final sep = Platform.pathSeparator;
    final root = Directory('$target.backup-tmp')..createSync();
    final safe = Directory('${root.path}${sep}run-0123456789abcdef')
      ..createSync();
    await File('${safe.path}${sep}portable-0123456789abcdef.db')
        .writeAsString('ENCRYPTED');
    await File('${safe.path}${sep}portable-0123456789abcdef.db-wal')
        .writeAsString('ENCRYPTED-WAL');
    final unknown = Directory('${root.path}${sep}run-fedcba9876543210')
      ..createSync();
    final keep = File('${unknown.path}${sep}user-notes.txt')
      ..writeAsString('KEEP');

    final db = await WakeelDatabase.open(
        path: target, restoreStagingPath: path('startup-orphan-staging.db'));
    await db.close();

    expect(safe.existsSync(), isFalse);
    expect(unknown.existsSync(), isTrue, reason: 'حُذف محتوى غير معروف');
    expect(keep.readAsStringSync(), 'KEEP');
  });

  test('مسار نظيف: لا يُنشأ أي ملف قفل أو سجل أثناء الفتح', () async {
    final target = await makeTarget('startup-clean.db');
    final before = env.dir.listSync().map((e) => e.path).toSet();
    final db = await WakeelDatabase.open(
        path: target, restoreStagingPath: path('startup-clean-staging.db'));
    await db.close();
    bool recoveryArtifact(String p) =>
        p.contains('staging-cleanup') ||
        p.contains('restore-journal') ||
        p.contains('restore-candidate') ||
        p.contains('before-restore');
    final added = env.dir
        .listSync()
        .map((e) => e.path)
        .where((p) => !before.contains(p) && recoveryArtifact(p))
        .toList();
    expect(added, isEmpty, reason: 'آثار جانبية: $added');
  });

  test('الاسترداد قابل للتكرار: المرة الثانية لا تغيّر شيئاً', () async {
    final target = await makeTarget('startup-idempotent.db');
    final original = await File(target).readAsBytes();
    final fingerprint = await fingerprintOf(target);
    final staging = path('startup-idempotent-staging.db');
    final before = '$target.before-restore-y';
    await File(target).rename(before);
    await File(staging).writeAsString('STAGING');
    await File('$target.restore-journal.json').writeAsString(jsonEncode({
      'phase': 'prepared',
      'target': target,
      'staging': staging,
      'before': before,
      'stagingSha256': await _sha256File(staging),
      'backupId': 'x',
      'at': 'x',
    }));

    final service = RestoreService(
        targetPath: target, stagingPath: staging, currentAgentId: 'agent');
    final first = await service.recoverForStartup();
    expect(first.restore, 'rolled-back');
    final second = await service.recoverForStartup();
    expect(second.restore, 'already-rolled-back');
    expect(await File(target).readAsBytes(), original);
    expect(await fingerprintOf(target), fingerprint);
  });
}
