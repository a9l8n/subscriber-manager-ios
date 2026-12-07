import 'package:sqflite/sqflite.dart';

import '../db/unit_of_work.dart';
import '../models/support_rows.dart';

/// سجل إشعارات دائم: منع تكرار بنفس (النوع، المرجع، مفتاح الحدث)،
/// ودورة حياة صريحة open → resolved/dismissed.
class NotificationLedger {
  NotificationLedger({required this.db});

  final Database db;

  Future<({String id, bool created})> record({
    required String id,
    required String kind,
    required String ref,
    required String title,
    required String body,
    required String eventKey,
    required String type,
    required String at,
  }) async {
    late ({String id, bool created}) outcome;
    await UnitOfWork(db).run((txn) async {
      final existing = await txn.query(
        'notification_log',
        where: 'kind = ? AND ref = ? AND event_key = ?',
        whereArgs: [kind, ref, eventKey],
        limit: 1,
      );
      if (existing.isNotEmpty) {
        outcome = (id: '${existing.first['id']}', created: false);
        return;
      }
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
          'state': 'open',
        },
        conflictAlgorithm: ConflictAlgorithm.ignore,
      );
      final stored = await txn.query('notification_log',
          where: 'id = ?', whereArgs: [id], limit: 1);
      outcome = (
        id: stored.isEmpty ? id : '${stored.first['id']}',
        created: stored.isNotEmpty && '${stored.first['id']}' == id,
      );
    });
    return outcome;
  }

  Future<void> resolve(String id) => _setState(id, 'resolved');
  Future<void> dismiss(String id) => _setState(id, 'dismissed');

  Future<void> _setState(String id, String state) =>
      UnitOfWork(db).run((txn) async {
        final changed = await txn.update(
          'notification_log',
          {
            'state': state,
            'resolved_at': DateTime.now().toUtc().toIso8601String(),
          },
          where: "id = ? AND state = 'open'",
          whereArgs: [id],
        );
        if (changed == 1) return;
        final rows = await txn.query('notification_log',
            where: 'id = ?', whereArgs: [id], limit: 1);
        if (rows.isNotEmpty && '${rows.first['state']}' == state) return;
        throw StateError('لا يمكن تغيير حالة الإشعار $id');
      });

  Future<List<NotificationLogRow>> all({String? state}) async =>
      (await db.query('notification_log',
              where: state == null ? null : 'state = ?',
              whereArgs: state == null ? null : [state],
              orderBy: 'at DESC, id DESC'))
          .map(NotificationLogRow.new)
          .toList();
}
