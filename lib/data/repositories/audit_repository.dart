import '../access/read_session.dart';
import '../models/support_rows.dart';

/// سجلات التدقيق والمطابقة والتعارضات وتاريخ التصفير المالي.
class AuditRepository {
  const AuditRepository();

  Future<List<AuditCorrectionRow>> corrections(ReadSession s) async =>
      (await s.query('audit_corrections', orderBy: 'id ASC'))
          .map(AuditCorrectionRow.new)
          .toList();

  Future<List<ReconciliationRow>> reconciliation(ReadSession s) async =>
      (await s.query('reconciliation_rows', orderBy: 'id ASC'))
          .map(ReconciliationRow.new)
          .toList();

  Future<List<MergeConflictRow>> mergeConflicts(ReadSession s) async =>
      (await s.query('merge_conflicts', orderBy: 'id ASC'))
          .map(MergeConflictRow.new)
          .toList();

  Future<List<FinanceResetRow>> resetHistory(ReadSession s) async =>
      (await s.query('finance_reset_history', orderBy: 'id ASC'))
          .map(FinanceResetRow.new)
          .toList();
}
