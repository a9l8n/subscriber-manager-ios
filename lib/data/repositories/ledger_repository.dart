import '../access/read_session.dart';
import '../models/ledger_rows.dart';

/// قراءة السجل المالي الوحيد للمبالغ، وامتداداته 1:1، وسجل المحذوفات.
class LedgerRepository {
  const LedgerRepository();

  /// الترتيب الأصلي محفوظ عبر `legacy_seq` (ثم `row_uid` كفاصل حتمي).
  Future<List<LedgerEntryRow>> allTransactions(ReadSession s) async =>
      (await s.query('transactions', orderBy: 'legacy_seq ASC, row_uid ASC'))
          .map(LedgerEntryRow.new)
          .toList();

  Future<List<LedgerEntryRow>> bySource(ReadSession s, String source) async =>
      (await s.query('transactions',
              where: 'source = ?',
              whereArgs: [source],
              orderBy: 'legacy_seq ASC, row_uid ASC'))
          .map(LedgerEntryRow.new)
          .toList();

  Future<List<LedgerEntryRow>> localTransactions(ReadSession s) =>
      bySource(s, 'local');

  Future<List<LedgerEntryRow>> portalHistory(ReadSession s) =>
      bySource(s, 'portal');

  Future<LedgerEntryRow?> byRowUid(ReadSession s, String rowUid) async {
    final row =
        await s.first('transactions', where: 'row_uid = ?', whereArgs: [rowUid]);
    return row == null ? null : LedgerEntryRow(row);
  }

  Future<Map<String, PaymentRow>> payments(ReadSession s) async => {
        for (final row in await s.query('payments'))
          '${row['transaction_uid']}': PaymentRow(row),
      };

  Future<Map<String, ExpenseRow>> expenses(ReadSession s) async => {
        for (final row in await s.query('expenses'))
          '${row['transaction_uid']}': ExpenseRow(row),
      };

  Future<Map<String, RebateRow>> rebates(ReadSession s) async => {
        for (final row in await s.query('rebates'))
          '${row['transaction_uid']}': RebateRow(row),
      };

  /// ترتيب الإدراج الأصلي (rowid) محفوظ؛ لا يُعاد ترتيب السجل التاريخي.
  Future<List<DeletedOperationRow>> deletedOperations(ReadSession s) async =>
      (await s.query('deleted_operations', orderBy: 'rowid ASC'))
          .map(DeletedOperationRow.new)
          .toList();

  Future<List<String>> deletedOperationIds(ReadSession s) async => [
        for (final row in await s.query('deleted_operation_ids',
            orderBy: 'rowid ASC'))
          '${row['value']}'
      ];

  /// مجموعات `op_id` المكررة (تاريخياً): تُعرض، لا تُحذف ولا تُدمج.
  Future<List<Map<String, Object?>>> duplicateOpIds(ReadSession s) =>
      s.rawQuery('''
        SELECT op_id, COUNT(*) AS n FROM transactions
        WHERE op_id <> '' GROUP BY op_id HAVING COUNT(*) > 1 ORDER BY op_id
      ''');

  /// حركات مرتبطة بمشترك غير موجود (لا مفتاح أجنبي قصداً: البيانات القديمة تُقرأ).
  Future<List<Map<String, Object?>>> orphanSubscriberTransactions(ReadSession s) =>
      s.rawQuery('''
        SELECT t.row_uid, t.id, t.op_id, t.subscriber_id
        FROM transactions t
        LEFT JOIN subscribers c ON c.id = t.subscriber_id
        WHERE t.subscriber_id IS NOT NULL AND t.subscriber_id <> ''
          AND c.id IS NULL
        ORDER BY t.legacy_seq ASC
      ''');

  /// صفوف خزّن فيها SQLite قيمة ليست رقماً (بيانات قديمة تالفة).
  /// تُعرض للفحص ولا تُحوَّل إلى صفر.
  Future<List<Map<String, Object?>>> malformedAmounts(ReadSession s) =>
      s.rawQuery('''
        SELECT row_uid, id, op_id, amount, typeof(amount) AS stored_type
        FROM transactions
        WHERE typeof(amount) NOT IN ('integer', 'real')
        ORDER BY legacy_seq ASC
      ''');
}
