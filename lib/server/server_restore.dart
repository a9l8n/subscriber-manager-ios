import 'dart:convert';
import 'dart:io';

import 'package:sqflite/sqflite.dart';

import '../data/backup/backup_format.dart';
import '../data/backup/restore_service.dart';
import '../data/crypto/server_database_encryption.dart';
import '../data/db/unit_of_work.dart';
import 'reminder_generator.dart';
import 'role_control.dart';
import 'wa_dispatcher.dart';

/// رفض استعادة قبل المساس بالقاعدة.
class ServerRestoreRefused implements Exception {
  const ServerRestoreRefused(this.code);

  /// `plaintext-target` أو `agent-required` أو `agent-mismatch` أو
  /// `legacy-payload`.
  final String code;

  @override
  String toString() => 'ServerRestoreRefused: $code';
}

class ServerRestoreResult {
  const ServerRestoreResult({
    required this.backupId,
    required this.standby,
    required this.heldMessages,
    this.beforePath,
  });

  final String backupId;

  /// القاعدة من حاسبة أخرى: أُعلنت احتياطية ولا تكتب حتى ترقية صريحة.
  final bool standby;

  /// رسائل كانت منتظرة في النسخة وحُوّلت للمراجعة.
  final int heldMessages;

  /// القاعدة السابقة محفوظة للرجوع.
  final String? beforePath;
}

/// استعادة نسخة احتياطية إلى قاعدة السيرفر **المشفّرة** والسيرفر متوقف
/// (المستدعي يمسك قفله).
///
/// - التحقق والاستبدال عبر `RestoreService` نفسه (بصمة مالية، مخطط، تأكيد).
/// - لا تغيير لهوية الوكيل: هدف مرتبط لا يقبل نسخة وكيل آخر، وهدف جديد يحتاج
///   تسمية الوكيل صراحة.
/// - ما كان منتظراً في النسخة قد يكون أُرسل بعدها: لا يُعاد إرساله، والجدولة
///   والتذكيرات تعود متوقفة.
/// - ما دامت علامة الاستعادة موجودة لا يُشغَّل السيرفر على قاعدة نصف مجهزة.
class ServerRestore {
  ServerRestore({required this.encryption, DateTime Function()? now})
      : _now = now ?? DateTime.now;

  final ServerDatabaseEncryption encryption;
  final DateTime Function() _now;

  Future<String?> _boundAgent(String path) async {
    final database = await encryption.open(path);
    try {
      final rows = await database.db
          .query('api_identity', where: 'id = 1', limit: 1);
      if (rows.isEmpty) return null;
      final id = '${rows.first['portal_account_id'] ?? ''}';
      return id.isEmpty ? null : id;
    } finally {
      await database.close();
    }
  }

  Future<ServerRestoreResult> run({
    required String databasePath,
    required String envelopeJson,
    required String passphrase,
    String? agentId,
    bool allowOlder = false,
    bool allowLegacyPayload = false,
  }) async {
    final path = databasePath;
    final marker = File(ServerDatabaseEncryption.restoreMarkerPathFor(path));
    final key = await ServerDatabaseEncryption.inspect(path) ==
            ServerDatabaseState.missing
        ? await encryption.keys.loadOrCreateKey()
        : await encryption.keys.requireExistingKey();
    RestoreService service(String agent) => RestoreService(
          targetPath: path,
          stagingPath: '$path.restore-staging',
          currentAgentId: agent,
          cipher: encryption.cipher,
          databaseKey: key,
          now: _now,
        );

    // استعادة سابقة انقطعت: تُحسم أولاً، ولا يُحذف أي ملف أصلي.
    final recovery = await service('').recoverForStartup();
    if (recovery.blocked) {
      throw ServerEncryptionStateException('restore-${recovery.restore}');
    }
    if (await marker.exists()) await marker.delete();

    final state = await ServerDatabaseEncryption.inspect(path);
    if (state == ServerDatabaseState.plaintext) {
      throw const ServerRestoreRefused('plaintext-target');
    }
    final bound =
        state == ServerDatabaseState.missing ? null : await _boundAgent(path);
    final named = (agentId ?? '').trim();
    if (bound != null && named.isNotEmpty && named != bound) {
      throw const ServerRestoreRefused('agent-mismatch');
    }
    final agent = bound ?? named;
    if (agent.isEmpty || agent == 'unknown') {
      throw const ServerRestoreRefused('agent-required');
    }

    // حمولة قديمة قاعدتها نصية داخل المغلف تمر بملف نصي لحظي عند التحويل
    // (R07)، فلا تُقبل في السيرفر إلا بطلب صريح. تُرفض قبل كتابة أي ملف.
    if (!allowLegacyPayload) {
      final payload = await BackupEnvelopeV2.open(envelopeJson, passphrase);
      if (!payload.manifest.hasEncryptedDatabase) {
        throw const ServerRestoreRefused('legacy-payload');
      }
    }

    final restore = service(agent);
    final verification = await restore.verify(
        envelopeJson: envelopeJson,
        passphrase: passphrase,
        allowOlder: allowOlder);
    await marker.writeAsString(verification.manifest.backupId, flush: true);
    final RestoreOutcome outcome;
    try {
      outcome = await restore.commit(verification, authorized: true);
    } catch (_) {
      final after = await restore.recoverForStartup();
      // لم يتبدّل شيء: القاعدة السابقة صالحة للتشغيل.
      if (!after.blocked && after.restore != 'done') await marker.delete();
      rethrow;
    }
    final settled = await _neutralize(path, verification.manifest.backupId);
    return ServerRestoreResult(
      backupId: outcome.backupId,
      standby: settled.standby,
      heldMessages: settled.held,
      beforePath: outcome.beforePath,
    );
  }

  Future<({bool standby, int held})> _neutralize(
      String path, String backupId) async {
    final marker = File(ServerDatabaseEncryption.restoreMarkerPathFor(path));
    final database = await encryption.open(path, duringRestore: true);
    try {
      final db = database.db;
      final stamp = _now().toUtc().toIso8601String();
      final held = await UnitOfWork(db).run((txn) async {
        final count = await txn.update(
          'wa_outbox',
          {'status': 'needs_review', 'error': 'restored', 'updated_at': stamp},
          where: "status IN ('queued', 'held', 'sending')",
        );
        await txn.update(
          'push_queue',
          {'status': 'dropped', 'updated_at': stamp},
          where: "status = 'queued'",
        );
        for (final key in const [
          WaDispatcher.enabledKey,
          ReminderGenerator.enabledKey,
        ]) {
          await txn.insert(
            'wa_state',
            {'key': key, 'value_json': 'false', 'updated_at': stamp},
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }
        // النسخة قد تعيد جلسة أو سر جهاز أُلغي بعدها: كل الأجهزة تدخل من جديد.
        await txn.update('api_sessions', {'revoked_at': stamp},
            where: 'revoked_at IS NULL');
        await txn.delete('api_device_credentials');
        await txn.insert('api_audit_log', {
          'at': stamp,
          'actor': 'console',
          'action': 'server.restore_backup',
          'resource': 'backup:$backupId',
          'outcome': 'success',
          'detail_json': jsonEncode({'heldMessages': count}),
        });
        return count;
      });
      final roles = ServerRoleController(
          db: db,
          instanceId: await ServerRoleController.machineIdFor(path),
          now: _now);
      final standby = (await roles.read()).foreignCopy;
      if (standby) {
        await roles.demoteToBackup(reason: 'استعادة نسخة من حاسبة أخرى');
      }
      await marker.delete();
      return (standby: standby, held: held);
    } finally {
      await database.close();
    }
  }
}
