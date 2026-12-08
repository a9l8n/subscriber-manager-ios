import 'dart:io';

import '../db/database_scheduler.dart';
import 'database_backup_service.dart';
import 'restore_service.dart';
import 'staging_cleanup_journal.dart';

/// القاعدة في حالة غير مستقرة (journal استعادة غير محسوم، سجل تنظيف تالف،
/// أو استبدال لم يكتمل): يُمنع فتحها للاستخدام العادي حتى مراجعة يدوية.
class UnstableDatabaseException implements Exception {
  final String path;
  final String reason;
  const UnstableDatabaseException(this.path, this.reason);
  @override
  String toString() => 'UnstableDatabaseException($path: $reason)';
}

/// بوابة بدء التشغيل: تُشغَّل **قبل** فتح قاعدة البيانات للاستخدام العادي.
///
/// - لا تفعل شيئاً إن لم توجد آثار استعادة/تنظيف (لا ملفات قفل ولا سجلات).
/// - تحت القفل الحصري نفسه الذي يستخدمه RestoreService.
/// - تفشل مغلقة: الحالات غير المحسومة ترمي [UnstableDatabaseException]
///   ولا يُفتح اتصال عادي بعدها.
class DatabaseStartupRecovery {
  const DatabaseStartupRecovery._();

  /// اصطلاح مسار staging للتطبيق/السيرفر. اختبارات الاستعادة تستطيع تمرير
  /// مسارها الخاص، لكن مسار بدء التشغيل يستخدم هذا الاصطلاح الثابت.
  static const String stagingSuffix = '.restore-staging.db';

  static String stagingPathFor(String dbPath) => '$dbPath$stagingSuffix';

  /// هل توجد آثار تستدعي تشغيل الاسترداد قبل الفتح؟
  ///
  /// لا يُعدّ ملف `staging-cleanup.json.lock` الفارغ أثراً: التطهير لا يحذفه،
  /// واعتباره أثراً يعني تشغيل الاسترداد عند كل فتح.
  static Future<bool> hasPendingWork({
    required String targetPath,
    required String stagingPath,
  }) async {
    final parent = File(targetPath).parent;
    if (!await parent.exists()) return false;
    if (await DatabaseBackupService.backupTempRoot(targetPath).exists()) {
      return true;
    }

    for (final p in [
      '$targetPath.restore-journal.json',
      '$targetPath.staging-cleanup.json',
      '$targetPath.staging-cleanup.json.writing',
      stagingPath,
      '$stagingPath.enc',
      for (final suffix in const ['-wal', '-shm', '-journal'])
        '$stagingPath$suffix',
    ]) {
      if (await File(p).exists()) return true;
    }

    String canon(String value) =>
        Platform.isWindows ? value.toLowerCase() : value;
    final prefixes = [
      for (final suffix in const [
        '.restore-journal.json.corrupt-',
        '.restore-candidate-',
        '.before-restore-',
        '.mismatched-',
      ])
        canon('$targetPath$suffix'),
      canon('$stagingPath.stale-'),
    ];
    for (final entity in parent.listSync()) {
      final p = canon(entity.path);
      if (prefixes.any(p.startsWith)) return true;
    }
    return false;
  }

  /// يشغّل الاسترداد عند الحاجة ويعيد تقريره، أو null إن لم يوجد ما يستدعي.
  ///
  /// يرمي [UnstableDatabaseException] للحالات التي تمنع الفتح، و
  /// [StagingCleanupJournalException] تُغلَّف داخلها لأن سجل تنظيف تالفاً
  /// يعني أن الحذف الآمن غير مضمون.
  static Future<StartupRecoveryReport?> runIfNeeded({
    required String targetPath,
    String? stagingPath,
    String currentAgentId = '',
    Duration lockTimeout = const Duration(seconds: 10),
  }) async {
    final staging = stagingPath ?? stagingPathFor(targetPath);
    if (!await hasPendingWork(
        targetPath: targetPath, stagingPath: staging)) {
      return null;
    }
    final journalPath = '$targetPath.restore-journal.json';
    final hasJournal = await File(journalPath).exists();
    if (!hasJournal && await _hasCorruptJournal(targetPath)) {
      // journal تالف سابق حُفظ جانباً ولم يُراجَع: الحالة غير معروفة، لا فتح.
      throw UnstableDatabaseException(
          targetPath, 'restore-journal-corrupt-awaiting-review');
    }
    final service = RestoreService(
      targetPath: targetPath,
      stagingPath: staging,
      currentAgentId: currentAgentId,
    );
    StartupRecoveryReport report;
    try {
      report = await service.recoverForStartup(lockTimeout: lockTimeout);
    } on StagingCleanupJournalException catch (error) {
      throw UnstableDatabaseException(
          targetPath, 'cleanup-journal: ${error.message}');
    }
    if (report.blocked) {
      throw UnstableDatabaseException(targetPath, report.restore);
    }
    final journal = File(journalPath);
    if (await journal.exists()) {
      final phase = _journalPhase(await journal.readAsString());
      if (phase != 'done' && phase != 'rolled-back') {
        throw UnstableDatabaseException(
            targetPath, 'restore-journal: ${phase ?? 'unreadable'}');
      }
    }
    if (await _hasCorruptJournal(targetPath)) {
      throw UnstableDatabaseException(
          targetPath, 'restore-journal-corrupt-awaiting-review');
    }
    // لا يُنشأ اتصال على مسار مفقود بعد وجود آثار: الفتح العادي كان سينشئ
    // قاعدة فارغة ويخفي فقدان الأصل.
    if (!await File(targetPath).exists()) {
      throw UnstableDatabaseException(targetPath, 'target-missing');
    }
    // بقايا نسخ مؤقتة من انهيار سابق: تُحذف تحت القفل الحصري بعد التأكد أن
    // القاعدة مستقرة، ولا يمسّ ذلك القاعدة ولا آخر نسخة سليمة.
    await DatabaseScheduler.exclusive(
      targetPath,
      () => DatabaseBackupService.cleanupOrphanTempDirs(targetPath),
      lockTimeout: lockTimeout,
    );
    return report;
  }

  static Future<bool> _hasCorruptJournal(String targetPath) async {
    final parent = File(targetPath).parent;
    if (!await parent.exists()) return false;
    final prefix = Platform.isWindows
        ? '$targetPath.restore-journal.json.corrupt-'.toLowerCase()
        : '$targetPath.restore-journal.json.corrupt-';
    return parent.listSync().any((entity) {
      final p = Platform.isWindows ? entity.path.toLowerCase() : entity.path;
      return p.startsWith(prefix);
    });
  }

  /// يقرأ phase من journal دون تعديله؛ null إذا تعذّر.
  static String? _journalPhase(String text) {
    final match = RegExp(r'"phase"\s*:\s*"([^"]+)"').firstMatch(text);
    return match?.group(1);
  }
}
