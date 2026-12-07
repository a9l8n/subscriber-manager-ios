import '../access/read_session.dart';
import '../models/closed_period_rows.dart';

/// الأشهر والدورات المقفلة: سجل تاريخي لا يُعدَّل، مع مدينيها ولقطة معرّفات عملياتها.
class ClosedPeriodRepository {
  const ClosedPeriodRepository();

  Future<List<ClosedPeriodRow>> all(ReadSession s) async =>
      (await s.query('closed_periods', orderBy: 'rowid ASC'))
          .map(ClosedPeriodRow.new)
          .toList();

  Future<ClosedPeriodRow?> byId(ReadSession s, String id) async {
    final row = await s.first('closed_periods', where: 'id = ?', whereArgs: [id]);
    return row == null ? null : ClosedPeriodRow(row);
  }

  Future<List<ClosedPeriodDebtorRow>> debtors(ReadSession s, String periodId) async =>
      (await s.query('closed_period_debtors',
              where: 'period_id = ?',
              whereArgs: [periodId],
              orderBy: 'subscriber_id ASC'))
          .map(ClosedPeriodDebtorRow.new)
          .toList();

  Future<List<String>> uids(ReadSession s, String periodId) async => [
        for (final row in await s.query('closed_period_uids',
            where: 'period_id = ?', whereArgs: [periodId], orderBy: 'uid ASC'))
          '${row['uid']}'
      ];
}
