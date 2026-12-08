import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:sqflite/sqflite.dart';

import '../access/read_session.dart';
import '../db/unit_of_work.dart';
import 'backup_format.dart';

class BackupQueueRow {
  const BackupQueueRow({
    required this.id,
    required this.backupId,
    required this.status,
    required this.manifestJson,
    required this.encryptedSha256,
    this.encryptedPath,
    this.provider,
    this.providerRef,
    this.attempts = 0,
    this.error,
    this.createdAt,
  });

  factory BackupQueueRow.fromRow(Map<String, Object?> row) => BackupQueueRow(
        id: ((row['id'] as num?) ?? 0).toInt(),
        backupId: '${row['backup_id']}',
        status: '${row['status']}',
        manifestJson: '${row['manifest_json']}',
        encryptedSha256: '${row['encrypted_sha256'] ?? ''}',
        encryptedPath: row['encrypted_path']?.toString(),
        provider: row['provider']?.toString(),
        providerRef: row['provider_ref']?.toString(),
        attempts: ((row['attempts'] as num?) ?? 0).toInt(),
        error: row['error']?.toString(),
        createdAt: row['created_at']?.toString(),
      );

  final String? createdAt;
  final int id;
  final String backupId;
  final String status;
  final String manifestJson;
  final String encryptedSha256;
  final String? encryptedPath;
  final String? provider;
  final String? providerRef;
  final int attempts;
  final String? error;
}

/// مزوّد سحابي (Google Drive مستقبلاً). لا واجهة حذف أو استبدال إطلاقاً.
abstract class CloudBackupProvider {
  String get name;
  Future<String> upload({
    required String backupId,
    required String content,
    required String sha256,
  });
  Future<String?> download(String providerRef);
}

/// مزوّد وهمي للاختبارات: ذاكرة فقط، ويرفض استبدال نسخة موجودة.
class MemoryCloudProvider implements CloudBackupProvider {
  final Map<String, String> objects = {};
  bool offline = false;
  int uploads = 0;

  @override
  String get name => 'memory';

  @override
  Future<String> upload({
    required String backupId,
    required String content,
    required String sha256,
  }) async {
    if (offline) throw StateError('المزوّد غير متصل (محاكاة)');
    final existing = objects[backupId];
    if (existing != null) {
      if (existing == content) return backupId;
      throw StateError('لا يُستبدل محتوى نسخة موجودة: $backupId');
    }
    objects[backupId] = content;
    uploads++;
    return backupId;
  }

  @override
  Future<String?> download(String providerRef) async {
    if (offline) throw StateError('المزوّد غير متصل (محاكاة)');
    return objects[providerRef];
  }
}

/// طابور نسخ دائم: رفع → تحقق من المحتوى المرفوع → تسجيل.
///
/// - الرفع خارج أي معاملة قاعدة بيانات.
/// - لا حذف ولا استبدال لأي نسخة.
/// - فشل/انقطاع = `interrupted` مع بقاء آخر نسخة موثقة كما هي.
class BackupQueueService {
  BackupQueueService({required this.db, DateTime Function()? now})
      : _now = now ?? DateTime.now;

  final Database db;
  final DateTime Function() _now;

  String get _stamp => _now().toUtc().toIso8601String();

  Future<void> enqueue(BackupArtifact artifact,
      {required String encryptedPath}) async {
    await UnitOfWork(db).run((txn) async {
      await txn.insert('backup_queue', {
        'backup_id': artifact.backupId,
        'created_at': _stamp,
        'updated_at': _stamp,
        'status': 'queued',
        'encrypted_path': encryptedPath,
        'encrypted_sha256': artifact.envelopeSha256,
        'manifest_json': jsonEncode(artifact.manifest.toJson()),
        'attempts': 0,
      });
      await txn.insert('backup_history', {
        'backup_id': artifact.backupId,
        'event': 'queued',
        'at': _stamp,
      });
    });
  }

  Future<List<BackupQueueRow>> all() async {
    final rows = await ReadSession.run(
        db, (session) => session.query('backup_queue', orderBy: 'id ASC'));
    return [for (final row in rows) BackupQueueRow.fromRow(row)];
  }

  Future<BackupQueueRow?> lastVerified() async {
    final row = await ReadSession.run(
      db,
      (session) => session.first('backup_queue',
          where: "status = 'verified'", orderBy: 'id DESC'),
    );
    return row == null ? null : BackupQueueRow.fromRow(row);
  }

  Future<BackupQueueRow?> _byId(int id) async {
    final row = await ReadSession.run(db,
        (session) => session.first('backup_queue', where: 'id = ?', whereArgs: [id]));
    return row == null ? null : BackupQueueRow.fromRow(row);
  }

  /// يعالج أقدم عنصر مؤجل/منقطع. يرجع null إذا لا يوجد عمل.
  /// يرمي الخطأ بعد تسجيله (لا يمرّ فشل بصمت).
  Future<BackupQueueRow?> processNext(CloudBackupProvider provider) async {
    final next = await ReadSession.run(
      db,
      (session) => session.first(
        'backup_queue',
        where: "status IN ('queued','interrupted')",
        // الأقدم أولاً، وما تكرر فشله يتأخر فلا يحجب ما بعده.
        orderBy: 'attempts ASC, id ASC',
      ),
    );
    if (next == null) return null;
    final row = BackupQueueRow.fromRow(next);

    final claimed = await UnitOfWork(db).run((txn) async {
      final changed = await txn.update(
        'backup_queue',
        {
          'status': 'uploading',
          'attempts': row.attempts + 1,
          'updated_at': _stamp,
        },
        where: "id = ? AND status IN ('queued','interrupted')",
        whereArgs: [row.id],
      );
      if (changed != 1) return false;
      await txn.insert('backup_history', {
        'backup_id': row.backupId,
        'event': 'uploading',
        'at': _stamp,
      });
      return true;
    });
    if (!claimed) return null;

    try {
      final encryptedPath = row.encryptedPath;
      if (encryptedPath == null || !await File(encryptedPath).exists()) {
        throw StateError('ملف النسخة المشفرة مفقود');
      }
      final content = await File(encryptedPath).readAsString();
      if (await _sha256(utf8.encode(content)) != row.encryptedSha256) {
        throw StateError('الملف المحلي لا يطابق البصمة المسجلة');
      }
      var ref = row.providerRef ?? row.backupId;
      var remote = await provider.download(ref);
      if (remote == null) {
        ref = await provider.upload(
          backupId: row.backupId,
          content: content,
          sha256: row.encryptedSha256,
        );
        remote = await provider.download(ref);
      }
      if (remote == null || await _sha256(utf8.encode(remote)) != row.encryptedSha256) {
        throw StateError('تحقق المحتوى المرفوع فشل');
      }
      await UnitOfWork(db).run((txn) async {
        final changed = await txn.update(
          'backup_queue',
          {
            'status': 'verified',
            'provider': provider.name,
            'provider_ref': ref,
            'error': null,
            'updated_at': _stamp,
          },
          where: "id = ? AND status = 'uploading'",
          whereArgs: [row.id],
        );
        if (changed != 1) throw StateError('تغيّرت حالة الطابور أثناء الرفع');
        await txn.insert('backup_history', {
          'backup_id': row.backupId,
          'event': 'verified',
          'detail_json': jsonEncode({'provider': provider.name, 'ref': ref}),
          'at': _stamp,
        });
      });
      return await _byId(row.id);
    } catch (error) {
      await UnitOfWork(db).run((txn) async {
        await txn.update(
          'backup_queue',
          {
            'status': 'interrupted',
            'error': '${error.runtimeType}',
            'updated_at': _stamp,
          },
          where: "id = ? AND status = 'uploading'",
          whereArgs: [row.id],
        );
        await txn.insert('backup_history', {
          'backup_id': row.backupId,
          'event': 'interrupted',
          'detail_json': jsonEncode({'error': '${error.runtimeType}'}),
          'at': _stamp,
        });
      });
      rethrow;
    }
  }

  static Future<String> _sha256(List<int> bytes) async {
    final digest = await Sha256().hash(bytes);
    return digest.bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }
}
