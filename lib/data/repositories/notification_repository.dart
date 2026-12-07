import '../access/read_session.dart';
import '../models/support_rows.dart';

/// سجل مركز الإشعارات الداخلي.
class NotificationRepository {
  const NotificationRepository();

  Future<List<NotificationLogRow>> log(ReadSession s) async =>
      (await s.query('notification_log', orderBy: 'at DESC, id DESC'))
          .map(NotificationLogRow.new)
          .toList();

  Future<NotificationLogRow?> byId(ReadSession s, String id) async {
    final row = await s.first('notification_log', where: 'id = ?', whereArgs: [id]);
    return row == null ? null : NotificationLogRow(row);
  }

  Future<List<NotificationSeenRow>> seen(ReadSession s) async =>
      (await s.query('notification_seen', orderBy: 'at ASC'))
          .map(NotificationSeenRow.new)
          .toList();
}
