import 'dart:convert';

import '../access/read_session.dart';
import '../models/debt_rows.dart';

/// قراءة أرصدة الترحيل والنوايا وسجل عمليات الدين.
class DebtRepository {
  const DebtRepository();

  Future<List<DebtBasisRow>> basis(ReadSession s) async =>
      (await s.query('debt_basis', orderBy: 'subscription_id ASC'))
          .map(DebtBasisRow.new)
          .toList();

  Future<Map<String, Object?>> basisAsMap(ReadSession s) async => {
        for (final row in await basis(s))
          row.subscriptionId: {'b': row.baseAmount, 'c': row.cutoffId},
      };

  Future<List<DebtMirrorRow>> mirror(ReadSession s) async =>
      (await s.query('debt_mirror', orderBy: 'subscription_id ASC'))
          .map(DebtMirrorRow.new)
          .toList();

  Future<Map<String, Object?>> mirrorAsMap(ReadSession s) async =>
      {for (final row in await mirror(s)) row.subscriptionId: row.amount};

  Future<List<DebtMergePolicyRow>> mergePolicies(ReadSession s) async =>
      (await s.query('debt_merge_policy', orderBy: 'subscription_id ASC'))
          .map(DebtMergePolicyRow.new)
          .toList();

  Future<Map<String, Object?>> mergePolicyAsMap(ReadSession s) async =>
      {for (final row in await mergePolicies(s)) row.subscriptionId: row.policy};

  Future<List<DebtOperationRow>> operations(ReadSession s) async =>
      (await s.query('debt_operations', orderBy: 'op_key ASC'))
          .map(DebtOperationRow.new)
          .toList();

  /// سجل قديم غامض: `raw_json` هنا هو المستند التاريخي الوحيد المحفوظ
  /// (لا يُعدَّل)، و`added` عمود مُطبَّع للاستعلام.
  Future<Map<String, Object?>> operationsAsMap(ReadSession s) async => {
        for (final row in await operations(s))
          row.opKey: jsonDecode(row.rawJson),
      };

  Future<List<DebtIntentRow>> intents(ReadSession s) async =>
      (await s.query('debt_intents', orderBy: 'created_at ASC, op_id ASC'))
          .map(DebtIntentRow.new)
          .toList();

  Future<DebtIntentRow?> intent(ReadSession s, String opId) async {
    final row = await s.first('debt_intents', where: 'op_id = ?', whereArgs: [opId]);
    return row == null ? null : DebtIntentRow(row);
  }

  Future<Map<String, Object?>> intentsAsMap(ReadSession s) async {
    final out = <String, Object?>{};
    for (final row in await intents(s)) {
      out[row.opId] = {
        'id': row.subscriberId,
        'amount': row.amount,
        if (row.chargeNote != null) 'chargeNote': row.chargeNote,
        if (row.payNote != null) 'payNote': row.payNote,
        if (row.portalCost != null) 'portalCost': row.portalCost,
        'paid': row.paid,
        'status': row.status,
        if (row.reason != null) 'reason': row.reason,
        if (row.source != null) 'source': row.source,
        if (row.endBefore != null) 'endBefore': row.endBefore,
        if (row.confirmedAt != null) 'confirmedAt': row.confirmedAt,
        'at': row.createdAt,
        'updatedAt': row.updatedAt,
      };
    }
    return out;
  }

  Future<List<DebtServiceExceptionRow>> serviceExceptions(ReadSession s) async =>
      (await s.query('debt_service_exceptions', orderBy: 'exception_key ASC'))
          .map(DebtServiceExceptionRow.new)
          .toList();
}
