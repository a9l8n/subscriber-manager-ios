import '../access/read_session.dart';
import '../models/ont_rows.dart';

/// قراءات ONT والإشارة الضوئية: سجل تاريخي + آخر قراءة لكل مشترك.
class OntRepository {
  const OntRepository();

  Future<List<OntLatestRow>> latest(ReadSession s) async =>
      (await s.query('ont_latest', orderBy: 'subscriber_id ASC'))
          .map(OntLatestRow.new)
          .toList();

  Future<OntLatestRow?> latestFor(ReadSession s, String subscriberId) async {
    final row =
        await s.first('ont_latest', where: 'subscriber_id = ?', whereArgs: [subscriberId]);
    return row == null ? null : OntLatestRow(row);
  }

  Future<List<OntReadingRow>> readingsFor(ReadSession s, String subscriberId,
          {int limit = 100}) async =>
      (await s.query('ont_readings',
              where: 'subscriber_id = ?',
              whereArgs: [subscriberId],
              orderBy: 'read_at DESC, id DESC',
              limit: limit))
          .map(OntReadingRow.new)
          .toList();

  Future<List<OntArchivedDeviceRow>> archivedDevices(ReadSession s) async =>
      (await s.query('ont_archived_devices', orderBy: 'ended_at ASC, id ASC'))
          .map(OntArchivedDeviceRow.new)
          .toList();

  Future<List<OntTriedRow>> tried(ReadSession s) async =>
      (await s.query('ont_tried', orderBy: 'tried_at ASC'))
          .map(OntTriedRow.new)
          .toList();
}
