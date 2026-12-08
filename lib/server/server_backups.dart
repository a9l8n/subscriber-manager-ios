/// نسخ السيرفر المشفّرة: الإنشاء وسياسة الاحتفاظ والنسخة اليومية التلقائية.
/// يستعملها مسار الـAPI والدورة الخلفية معاً حتى لا يختلف السلوك بينهما.
library;

import 'dart:convert';
import 'dart:io';

import 'package:sqflite/sqflite.dart';

import '../core/app_version.dart';
import '../data/access/read_session.dart';
import '../data/backup/backup_format.dart';
import '../data/backup/backup_queue.dart';
import '../data/backup/backup_retention.dart';
import '../data/backup/database_backup_service.dart';
import '../data/db/unit_of_work.dart';
import '../services/finance/finance_time.dart';
import 'api_tokens.dart';
import 'audit_log.dart';
import 'clock.dart';

/// مجلد النسخ المشفرة بجوار قاعدة البيانات (لا داخل مجلد النظام المؤقت).
Directory serverBackupDir(String dbPath) => Directory('$dbPath.backups');

File serverBackupFile(String dbPath, String backupId) =>
    File('${serverBackupDir(dbPath).path}${Platform.pathSeparator}'
        '$backupId.milano-backup.json');

/// الملف موجود ويطابق بصمته.
Future<bool> serverBackupIntact(File file, String sha) async =>
    await file.exists() && await ApiTokens.hash(await file.readAsString()) == sha;

/// يلتقط نسخة مشفّرة من القاعدة الحية ويسجلها بالطابور. العبارة لا تُخزَّن
/// هنا ولا تُسجَّل.
Future<BackupArtifact> createServerBackup({
  required Database db,
  required Clock clock,
  required String passphrase,
  required String deviceId,
  String? requestId,
}) async {
  final identity = await db.query('api_identity', where: 'id = 1', limit: 1);
  final service = DatabaseBackupService(
    db: db,
    passphrase: passphrase,
    context: BackupContext(
      agentId: identity.isEmpty
          ? 'unknown'
          : '${identity.first['portal_account_id']}',
      deviceId: deviceId,
      appVersion: appVersion,
    ),
    now: clock,
  );
  final artifact = await service.create();
  await serverBackupDir(db.path).create(recursive: true);
  final file = serverBackupFile(db.path, artifact.backupId);
  await service.writeArtifact(artifact, file.path);
  try {
    await BackupQueueService(db: db, now: clock)
        .enqueue(artifact, encryptedPath: file.path);
  } catch (_) {
    // لا نترك نسخة يتيمة بلا صف طابور.
    try {
      await file.delete();
    } catch (_) {}
    rethrow;
  }
  await AuditLog(db, clock: clock).append(
    action: 'backup.create',
    outcome: 'success',
    actor: deviceId,
    resource: 'backup:${artifact.backupId}',
    detail: {
      'backupId': artifact.backupId,
      'sha256': artifact.envelopeSha256,
      'ledgerEntries': artifact.manifest.ledgerEntries,
    },
    requestId: requestId,
  );
  return artifact;
}

/// يخطط (ويطبّق عند [apply]) سياسة الاحتفاظ على نسخ هذا السيرفر.
Future<Map<String, Object?>> applyServerRetention({
  required Database db,
  required Clock clock,
  required RetentionPolicy policy,
  required bool apply,
  required String actor,
  String? requestId,
  int? warnBytes,
}) async {
  final dbPath = db.path;
  final rows = await BackupQueueService(db: db).all();
  final protected = {
    for (final row in await db.query('backup_protected')) '${row['backup_id']}'
  };
  final sizes = <String, int>{};
  final candidates = <RetentionCandidate>[];
  for (final row in rows) {
    final file = serverBackupFile(dbPath, row.backupId);
    sizes[row.backupId] = await file.exists() ? await file.length() : 0;
    candidates.add(RetentionCandidate(
      backupId: row.backupId,
      createdAt: DateTime.tryParse(row.createdAt ?? ''),
      intact: await serverBackupIntact(file, row.encryptedSha256),
      protected: protected.contains(row.backupId),
      busy: row.status == 'uploading',
    ));
  }
  final plan = planRetention(candidates, policy);
  final deleted = <String>[];
  if (apply) {
    for (final id in plan.delete) {
      final removed = await UnitOfWork(db).run((txn) async {
        // أعيد الفحص داخل المعاملة: ربما حُميت النسخة بعد التخطيط.
        final guard = await txn.query('backup_protected',
            where: 'backup_id = ?', whereArgs: [id], limit: 1);
        if (guard.isNotEmpty) return false;
        final count = await txn.delete('backup_queue',
            where: "backup_id = ? AND status <> 'uploading'", whereArgs: [id]);
        if (count != 1) return false;
        await txn.insert('backup_history', {
          'backup_id': id,
          'event': 'retention_delete',
          'detail_json': jsonEncode(policy.toJson()),
          'at': clock().toUtc().toIso8601String(),
        });
        return true;
      });
      if (!removed) continue;
      final file = serverBackupFile(dbPath, id);
      if (await file.exists()) await file.delete();
      deleted.add(id);
      await AuditLog(db, clock: clock).append(
        action: 'backup.retention_delete',
        outcome: 'success',
        actor: actor,
        resource: 'backup:$id',
        requestId: requestId,
      );
    }
  }
  final totalBytes = sizes.values.fold<int>(0, (a, b) => a + b) -
      deleted.fold<int>(0, (a, id) => a + (sizes[id] ?? 0));
  return {
    'policy': policy.toJson(),
    'dryRun': !apply,
    'keep': plan.keep.length,
    'toDelete': plan.delete,
    'deleted': deleted,
    'damaged': [
      for (final c in candidates)
        if (!c.intact) c.backupId
    ],
    'totalBytes': totalBytes,
    if (warnBytes != null) 'overLimit': totalBytes > warnBytes,
  };
}

enum AutoBackupResult { disabled, notBound, notDue, backingOff, created, failed }

/// نسخة مشفّرة واحدة لكل يوم (بتوقيت بغداد). متوقفة ما لم يضبط المالك عبارة.
///
/// الحذف وفق سياسة الاحتفاظ المعتمدة (14/8/12) لا يجري إلا مع
/// [applyRetention] الصريح.
class AutoBackup {
  AutoBackup({
    required this.db,
    required this.clock,
    required this.passphrase,
    this.applyRetention = false,
    this.retryAfter = const Duration(hours: 1),
  });

  static const String actor = 'server:auto-backup';
  static const String historyEvent = 'auto_created';

  final Database db;
  final Clock clock;

  /// تُقرأ عند كل دورة من التخزين المحمي؛ null أو فارغة = متوقف.
  final Future<String?> Function() passphrase;
  final bool applyRetention;
  final Duration retryAfter;

  DateTime? _failedAt;

  /// نوع آخر خطأ فقط، بلا مسار أو سرّ.
  String? lastError;
  String? lastBackupId;

  static String _day(DateTime at) {
    final wall = BaghdadTime.nowWall(at);
    return '${wall.year}-${wall.month}-${wall.day}';
  }

  /// هل توجد نسخة تلقائية سليمة لهذا اليوم؟
  Future<bool> _doneToday(DateTime now) async {
    final rows = await ReadSession.run(
      db,
      (session) => session.query('backup_history',
          where: 'event = ?',
          whereArgs: [historyEvent],
          orderBy: 'id DESC',
          limit: 1),
    );
    if (rows.isEmpty) return false;
    final at = DateTime.tryParse('${rows.first['at']}');
    if (at == null || _day(at) != _day(now)) return false;
    final id = '${rows.first['backup_id']}';
    final queued = await db.query('backup_queue',
        where: 'backup_id = ?', whereArgs: [id], limit: 1);
    return queued.isNotEmpty &&
        await serverBackupIntact(serverBackupFile(db.path, id),
            '${queued.first['encrypted_sha256']}');
  }

  Future<AutoBackupResult> run() async {
    try {
      final phrase = await passphrase();
      if (phrase == null || phrase.isEmpty) return AutoBackupResult.disabled;
      // نسخة قاعدة بلا وكيل مرتبط يرفضها أمر الاستعادة، فلا تؤخذ.
      if ((await db.query('api_identity', where: 'id = 1', limit: 1)).isEmpty) {
        return AutoBackupResult.notBound;
      }
      final now = clock();
      if (await _doneToday(now)) return AutoBackupResult.notDue;
      final failed = _failedAt;
      if (failed != null && now.difference(failed) < retryAfter) {
        return AutoBackupResult.backingOff;
      }
      final artifact = await createServerBackup(
          db: db, clock: clock, passphrase: phrase, deviceId: actor);
      await db.insert('backup_history', {
        'backup_id': artifact.backupId,
        'event': historyEvent,
        'at': clock().toUtc().toIso8601String(),
      });
      lastBackupId = artifact.backupId;
      lastError = null;
      _failedAt = null;
    } catch (error) {
      _failedAt = clock();
      lastError = error.runtimeType.toString();
      return AutoBackupResult.failed;
    }
    if (applyRetention) {
      // فشل التنظيف لا يلغي نسخة نجحت.
      try {
        await applyServerRetention(
            db: db,
            clock: clock,
            policy: const RetentionPolicy(),
            apply: true,
            actor: actor);
      } catch (error) {
        lastError = error.runtimeType.toString();
      }
    }
    return AutoBackupResult.created;
  }
}
