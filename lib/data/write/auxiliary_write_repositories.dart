import 'package:sqflite/sqflite.dart';

import '../db/unit_of_work.dart';

/// كتابة قراءات ONT وآخر لقطة لكل مشترك.
class OntWriteRepository {
  OntWriteRepository(this.txn);
  final UnitOfWorkTxn txn;

  Future<void> insertReading({
    required String username,
    String? subscriberId,
    String? deviceKey,
    String? status,
    double? rxPower,
    required String readAt,
    required String source,
  }) async {
    await txn.insert('ont_readings', {
      'subscriber_id': subscriberId,
      'username': username,
      'device_key': deviceKey,
      'status': status,
      'rx_power': rxPower,
      'read_at': readAt,
      'source': source,
    });
  }

  Future<void> upsertLatest({
    required String subscriberId,
    String? username,
    String? deviceKey,
    String? status,
    double? rxPower,
    String? readAt,
  }) async {
    await txn.insert(
      'ont_latest',
      {
        'subscriber_id': subscriberId,
        'username': username,
        'device_key': deviceKey,
        'status': status,
        'rx_power': rxPower,
        'read_at': readAt,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> putTried(String username, String triedAt) async {
    await txn.insert(
      'ont_tried',
      {'username': username, 'tried_at': triedAt},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }
}

/// كتابة سجلات الواتساب المحلية (لا ترسل أي رسالة بنفسها).
class WhatsappWriteRepository {
  WhatsappWriteRepository(this.txn);
  final UnitOfWorkTxn txn;

  Future<void> putConsent(String subscriberId, String status, {String? at}) async {
    await txn.insert(
      'wa_consents',
      {'subscriber_id': subscriberId, 'status': status, 'at': at},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> enqueueOutbox({
    required String opId,
    required String kind,
    required String payloadJson,
    String? status,
    String? createdAt,
  }) async {
    await txn.insert('wa_outbox', {
      'op_id': opId,
      'kind': kind,
      'payload_json': payloadJson,
      'status': status,
      'created_at': createdAt ?? DateTime.now().toUtc().toIso8601String(),
    });
  }

  Future<void> updateOutbox(String opId,
      {String? status, bool? rejected, String? error}) async {
    final changed = await txn.update(
      'wa_outbox',
      {
        if (status != null) 'status': status,
        if (rejected != null) 'rejected': rejected ? 1 : 0,
        if (error != null) 'error': error,
      },
      where: 'op_id = ?',
      whereArgs: [opId],
    );
    if (changed != 1) throw StateError('طلب صادر غير موجود: $opId');
  }

  Future<void> putRevision(String subscriberId, int rev,
      {String? fp, String? at, String? expires, double? debt}) async {
    await txn.insert(
      'wa_revisions',
      {
        'subscriber_id': subscriberId,
        'rev': rev,
        'fp': fp,
        'at': at,
        'expires': expires,
        'debt': debt,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> putHandledEvent(String eventId, String handledAt) async {
    await txn.insert(
      'wa_handled_events',
      {'event_id': eventId, 'handled_at': handledAt},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }
}

/// كتابة سجل الإشعارات الداخلية.
class NotificationWriteRepository {
  NotificationWriteRepository(this.txn);
  final UnitOfWorkTxn txn;

  Future<void> record({
    required String id,
    String? kind,
    String? ref,
    String? title,
    String? body,
    String? eventKey,
    String? type,
    required String at,
  }) async {
    await txn.insert(
      'notification_log',
      {
        'id': id,
        'kind': kind,
        'ref': ref,
        'title': title,
        'body': body,
        'event_key': eventKey,
        'type': type,
        'at': at,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> markSeen(String id, String at) async {
    await txn.insert(
      'notification_seen',
      {'id': id, 'at': at},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }
}

/// كتابة سجلات التدقيق والمطابقة والتعارضات.
class AuditWriteRepository {
  AuditWriteRepository(this.txn);
  final UnitOfWorkTxn txn;

  Future<void> addCorrection(String id, String rawJson, {String? appliedAt}) async {
    await txn.insert('audit_corrections',
        {'id': id, 'applied_at': appliedAt, 'raw_json': rawJson});
  }

  Future<void> addReconciliation({
    String? kind,
    String? subscriberId,
    String? name,
    double? before,
    double? after,
    String? reason,
    String? at,
  }) async {
    await txn.insert('reconciliation_rows', {
      'kind': kind,
      'subscriber_id': subscriberId,
      'name': name,
      'before_amount': before,
      'after_amount': after,
      'reason': reason,
      'at': at,
    });
  }

  Future<void> addMergeConflict({
    String? kind,
    String? key,
    String? keptJson,
    String? otherJson,
    String? at,
  }) async {
    await txn.insert('merge_conflicts', {
      'kind': kind,
      'conflict_key': key,
      'kept_json': keptJson,
      'other_json': otherJson,
      'at': at,
    });
  }

  Future<void> addResetHistory(String id, String rawJson) async {
    await txn.insert('finance_reset_history', {'id': id, 'raw_json': rawJson});
  }
}
