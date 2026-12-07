import '../access/read_session.dart';
import '../models/operation_rows.dart';

/// سجل العمليات الدائم: أساس منع التكرار ومراجعة التعارضات.
class OperationRepository {
  const OperationRepository();

  Future<OperationRow?> byId(ReadSession s, String opId) async {
    final row = await s.first('operations', where: 'op_id = ?', whereArgs: [opId]);
    return row == null ? null : OperationRow(row);
  }

  Future<List<OperationRow>> all(ReadSession s) async =>
      (await s.query('operations', orderBy: 'created_at ASC, op_id ASC'))
          .map(OperationRow.new)
          .toList();

  Future<List<OperationRow>> byStatus(ReadSession s, String status) async =>
      (await s.query('operations',
              where: 'status = ?',
              whereArgs: [status],
              orderBy: 'created_at ASC, op_id ASC'))
          .map(OperationRow.new)
          .toList();

  Future<List<OperationConflictRow>> conflicts(ReadSession s,
          {String? status}) async =>
      (await s.query('operation_conflicts',
              where: status == null ? null : 'status = ?',
              whereArgs: status == null ? null : [status],
              orderBy: 'id ASC'))
          .map(OperationConflictRow.new)
          .toList();
}
