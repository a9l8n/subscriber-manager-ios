import 'dart:convert';
import 'dart:io';

import '../../core/app_version.dart';
import '../../data/access/read_session.dart';
import '../../data/backup/backup_queue.dart';
import '../../data/backup/backup_retention.dart';
import '../../data/db/unit_of_work.dart';
import '../../data/backup/database_backup_service.dart';
import '../api_server.dart';
import '../api_tokens.dart';
import '../audit_log.dart';
import '../permissions.dart';
import 'domain_support.dart';

/// أحدث نسخة ملفها موجود ويطابق بصمته، مع عمرها. null = لا نقطة استعادة
/// صالحة على هذا السيرفر (وجود صف بالطابور وحده لا يكفي).
Future<Map<String, Object?>?> _lastRestorePoint(
    String dbPath, List<BackupQueueRow> rows, DateTime now) async {
  for (final row in rows.reversed) {
    final file = _artifactFile(dbPath, row.backupId);
    if (!await file.exists()) continue;
    if (await ApiTokens.hash(await file.readAsString()) !=
        row.encryptedSha256) {
      continue;
    }
    final created = DateTime.tryParse(row.createdAt ?? '');
    return {
      'backupId': row.backupId,
      'createdAt': row.createdAt,
      'ageSeconds':
          created == null ? null : now.toUtc().difference(created).inSeconds,
    };
  }
  return null;
}

Future<bool> _intact(File file, String sha) async =>
    await file.exists() && await ApiTokens.hash(await file.readAsString()) == sha;

final RegExp _backupIdPattern = RegExp(r'^bk-[0-9]+-[0-9a-f]{12}$');

/// مجلد النسخ المشفرة بجوار قاعدة البيانات (لا داخل مجلد النظام المؤقت).
Directory _backupDir(String dbPath) => Directory('$dbPath.backups');

String _fileName(String backupId) => '$backupId.milano-backup.json';

File _artifactFile(String dbPath, String backupId) => File(
    '${_backupDir(dbPath).path}${Platform.pathSeparator}${_fileName(backupId)}');

String _requireDbPath(ApiRequestContext ctx) {
  final path = ctx.services.db.path;
  if (path.trim().isEmpty || path == ':memory:') {
    throw const ApiError(409, 'backup_unavailable',
        'النسخ الاحتياطي يحتاج قاعدة بيانات على القرص');
  }
  return path;
}

Future<Map<String, Object?>?> _queueRow(
        ApiRequestContext ctx, String backupId) =>
    ReadSession.run(ctx.services.db, (session) async {
      final row = await session
          .first('backup_queue', where: 'backup_id = ?', whereArgs: [backupId]);
      return row == null ? null : BackupQueueRow.fromRow(row).toRowJson();
    });

extension on BackupQueueRow {
  Map<String, Object?> toRowJson() => {
        'backupId': backupId,
        'status': status,
        if (createdAt != null) 'createdAt': createdAt,
        'encryptedSha256': encryptedSha256,
        'attempts': attempts,
        if (provider != null) 'provider': provider,
        if (error != null) 'error': error,
      };
}

int _retentionCount(Map<String, Object?> body, String key, int fallback) {
  final value = body[key];
  if (value == null) return fallback;
  if (value is! int || value < 1 || value > 1000) {
    throw ApiError.badRequest('الحقل "$key" يجب أن يكون عدداً بين 1 و1000');
  }
  return value;
}

/// يخطط (ويطبّق عند [apply]) سياسة الاحتفاظ على نسخ هذا السيرفر.
Future<Map<String, Object?>> _retention(
  ApiRequestContext ctx,
  DomainServices services,
  Map<String, Object?> body,
) async {
  final dbPath = _requireDbPath(ctx);
  final policy = RetentionPolicy(
    daily: _retentionCount(body, 'daily', 14),
    weekly: _retentionCount(body, 'weekly', 8),
    monthly: _retentionCount(body, 'monthly', 12),
  );
  final apply = body['apply'] == true;
  final warnBytes = body['warnBytes'];
  final rows = await BackupQueueService(db: services.db).all();
  final protected = {
    for (final row in await services.db.query('backup_protected'))
      '${row['backup_id']}'
  };
  final sizes = <String, int>{};
  final candidates = <RetentionCandidate>[];
  for (final row in rows) {
    final file = _artifactFile(dbPath, row.backupId);
    sizes[row.backupId] = await file.exists() ? await file.length() : 0;
    candidates.add(RetentionCandidate(
      backupId: row.backupId,
      createdAt: DateTime.tryParse(row.createdAt ?? ''),
      intact: await _intact(file, row.encryptedSha256),
      protected: protected.contains(row.backupId),
      busy: row.status == 'uploading',
    ));
  }
  final plan = planRetention(candidates, policy);
  final deleted = <String>[];
  if (apply) {
    for (final id in plan.delete) {
      final removed = await UnitOfWork(services.db).run((txn) async {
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
          'at': services.clock().toUtc().toIso8601String(),
        });
        return true;
      });
      if (!removed) continue;
      final file = _artifactFile(dbPath, id);
      if (await file.exists()) await file.delete();
      deleted.add(id);
      await AuditLog(services.db, clock: services.clock).append(
        action: 'backup.retention_delete',
        outcome: 'success',
        actor: ctx.requireAuth.deviceId,
        resource: 'backup:$id',
        requestId: ctx.requestId,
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
    if (warnBytes is int) 'overLimit': totalBytes > warnBytes,
  };
}

/// مسارات النسخ الاحتياطي المشفّر عبر الـAPI (CS7):
/// - الإنشاء يلتقط لقطة متماسكة من القاعدة الحية ويشفّرها بعبارة العميل
///   (`DatabaseBackupService` نفسه). العبارة لا تُخزَّن ولا تُسجَّل.
/// - الملف الناتج مشفّر فقط، ببصمة SHA-256 موثقة، ولا يُستبدل. لا يُحذف إلا
///   بطلب احتفاظ صريح (`apply`)؛ الافتراضي معاينة بلا حذف.
/// - الاستعادة ليست مساراً شبكياً: تحتاج إيقاف السيرفر وتأكيداً صريحاً.
List<ApiRoute> backupRoutes(DomainServices services) => [
      ApiRoute(
        method: 'POST',
        path: '/api/v1/backups',
        permission: Permission.backupRun,
        idempotent: true,
        handler: (ctx) async {
          final dbPath = _requireDbPath(ctx);
          final body = ctx.requireObjectBody();
          final passphrase = body['passphrase'];
          if (passphrase is! String || passphrase.length < 12) {
            throw ApiError.badRequest(
                'الحقل "passphrase" مطلوب ويجب ألا يقل عن 12 حرفاً');
          }
          if (passphrase.length > 1024) {
            throw ApiError.badRequest('عبارة التشفير طويلة جداً');
          }
          final auth = ctx.requireAuth;
          final identity = await ctx.services.auth.savedIdentity();
          final service = DatabaseBackupService(
            db: services.db,
            passphrase: passphrase,
            context: BackupContext(
              agentId: identity?.portalAccountId ?? 'unknown',
              deviceId: auth.deviceId,
              appVersion: appVersion,
            ),
            now: services.clock,
          );
          final artifact = await service.create();
          final dir = _backupDir(dbPath);
          await dir.create(recursive: true);
          final file = _artifactFile(dbPath, artifact.backupId);
          await service.writeArtifact(artifact, file.path);
          try {
            await BackupQueueService(db: services.db, now: services.clock)
                .enqueue(
              artifact,
              encryptedPath: file.path,
            );
          } catch (_) {
            // لا نترك نسخة يتيمة بلا صف طابور.
            try {
              await file.delete();
            } catch (_) {}
            rethrow;
          }
          await AuditLog(services.db, clock: services.clock).append(
            action: 'backup.create',
            outcome: 'success',
            actor: auth.deviceId,
            resource: 'backup:${artifact.backupId}',
            detail: {
              'backupId': artifact.backupId,
              'sha256': artifact.envelopeSha256,
              'ledgerEntries': artifact.manifest.ledgerEntries,
            },
            requestId: ctx.requestId,
          );
          return ApiResult(201, {
            'backupId': artifact.backupId,
            'sha256': artifact.envelopeSha256,
            'manifest': artifact.manifest.toJson(),
          });
        },
      ),
      ApiRoute(
        method: 'GET',
        path: '/api/v1/backups',
        permission: Permission.backupRun,
        handler: (ctx) async {
          final rows = await BackupQueueService(db: services.db).all();
          return ApiResult(200, {
            'items': [for (final row in rows) row.toRowJson()],
            'total': rows.length,
            'lastRestorePoint': await _lastRestorePoint(
                _requireDbPath(ctx), rows, services.clock()),
          });
        },
      ),
      ApiRoute(
        method: 'GET',
        path: '/api/v1/backups/:id',
        permission: Permission.backupRun,
        handler: (ctx) async {
          final id = (ctx.pathParams['id'] ?? '').trim();
          if (!_backupIdPattern.hasMatch(id)) {
            throw ApiError.badRequest('معرّف النسخة غير صالح');
          }
          final row = await _queueRow(ctx, id);
          if (row == null) throw ApiError.notFound('النسخة غير موجودة');
          final raw = await ReadSession.run(ctx.services.db, (session) async {
            final data = await session
                .first('backup_queue', where: 'backup_id = ?', whereArgs: [id]);
            return data?['manifest_json']?.toString();
          });
          Object? manifest;
          try {
            manifest = raw == null ? null : jsonDecode(raw);
          } on FormatException {
            manifest = null;
          }
          return ApiResult(200, {...row, 'manifest': manifest});
        },
      ),
      ApiRoute(
        method: 'GET',
        path: '/api/v1/backups/:id/envelope',
        // النسخة تحوي القاعدة كلها، ومنها بيانات المالك الحساسة.
        permission: Permission.serverAdmin,
        handler: (ctx) async {
          final id = (ctx.pathParams['id'] ?? '').trim();
          if (!_backupIdPattern.hasMatch(id)) {
            throw ApiError.badRequest('معرّف النسخة غير صالح');
          }
          final dbPath = _requireDbPath(ctx);
          final row = await _queueRow(ctx, id);
          if (row == null) throw ApiError.notFound('النسخة غير موجودة');
          final file = _artifactFile(dbPath, id);
          if (!await file.exists()) {
            throw const ApiError(
                409, 'backup_corrupt', 'ملف النسخة المشفرة مفقود من السيرفر');
          }
          final content = await file.readAsString();
          final sha = await ApiTokens.hash(content);
          if (sha != row['encryptedSha256']) {
            throw const ApiError(409, 'backup_corrupt',
                'ملف النسخة لا يطابق البصمة المسجلة؛ لا يُسلَّم');
          }
          return ApiResult(200, {
            'backupId': id,
            'sha256': sha,
            'envelope': content,
          });
        },
      ),
      ApiRoute(
        method: 'POST',
        path: '/api/v1/backups/retention',
        // الحذف لا رجعة فيه.
        permission: Permission.serverAdmin,
        idempotent: true,
        handler: (ctx) async => ApiResult(200,
            await _retention(ctx, services, ctx.requireObjectBody())),
      ),
      ApiRoute(
        method: 'PUT',
        path: '/api/v1/backups/:id/protect',
        permission: Permission.backupRun,
        idempotent: true,
        handler: (ctx) async {
          final id = (ctx.pathParams['id'] ?? '').trim();
          final value = ctx.requireObjectBody()['protected'];
          if (value is! bool) {
            throw ApiError.badRequest(
                'الحقل "protected" مطلوب ويجب أن يكون true أو false');
          }
          // رفع الحماية يعرّض النسخة للحذف: صلاحية المالك.
          if (!value && !ctx.requireAuth.can(Permission.serverAdmin)) {
            throw ApiError.forbidden();
          }
          if (await _queueRow(ctx, id) == null) {
            throw ApiError.notFound('النسخة غير موجودة');
          }
          if (value) {
            await services.db.rawInsert(
                'INSERT OR IGNORE INTO backup_protected (backup_id, at) VALUES (?, ?)',
                [id, services.clock().toUtc().toIso8601String()]);
          } else {
            await services.db.delete('backup_protected',
                where: 'backup_id = ?', whereArgs: [id]);
          }
          return ApiResult(200, {'backupId': id, 'protected': value});
        },
      ),
      ApiRoute(
        method: 'GET',
        path: '/api/v1/backups/:id/verify',
        permission: Permission.backupRun,
        handler: (ctx) async {
          final id = (ctx.pathParams['id'] ?? '').trim();
          if (!_backupIdPattern.hasMatch(id)) {
            throw ApiError.badRequest('معرّف النسخة غير صالح');
          }
          final dbPath = _requireDbPath(ctx);
          final row = await _queueRow(ctx, id);
          if (row == null) throw ApiError.notFound('النسخة غير موجودة');
          final file = _artifactFile(dbPath, id);
          String? actual;
          if (await file.exists()) {
            actual = await ApiTokens.hash(await file.readAsString());
          }
          return ApiResult(200, {
            'backupId': id,
            'valid': actual != null && actual == row['encryptedSha256'],
            'expectedSha256': row['encryptedSha256'],
            if (actual != null) 'actualSha256': actual,
          });
        },
      ),
    ];
