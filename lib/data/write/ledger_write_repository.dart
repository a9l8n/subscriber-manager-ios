import 'dart:convert';

import '../../services/finance/finance_engine.dart';
import '../db/unit_of_work.dart';
import '../import/secret_scrubber.dart';

/// كتابة حركة مالية جديدة (append-only) مع امتدادها 1:1.
///
/// - `origin='new'` دائماً، والمشغّلات تمنع إعادة استخدام `op_id` تاريخي.
/// - لا تعديل ولا حذف لأي حركة قديمة.
/// - `raw_json` لقطة تدقيق ثابتة منقّاة، لا تُحدَّث لاحقاً.
class LedgerWriteRepository {
  LedgerWriteRepository(this.txn);

  final UnitOfWorkTxn txn;

  Future<String> insertEntry({
    required String rowUid,
    required String opId,
    required String type,
    required double amount,
    String id = '',
    String source = 'local',
    String? subscriberId,
    String? portalSubscriptionId,
    String? description,
    String? fundingAccount,
    String? category,
    String? archiveCycleId,
    String? archiveSubject,
    bool? priorDebtPayment,
    bool removed = false,
    String? rebateMonth,
    Map<String, Object?> extras = const {},
  }) async {
    if (opId.trim().isEmpty) {
      throw ArgumentError('opId مطلوب لكل حركة جديدة');
    }
    if (!amount.isFinite) throw ArgumentError.value(amount, 'amount');
    final seqRows = await txn.rawQuery(
        'SELECT COALESCE(MAX(legacy_seq), 0) + 1 AS next FROM transactions');
    final seq = ((seqRows.first['next'] as num?) ?? 1).toInt();
    final stamp = DateTime.now().toUtc().toIso8601String();
    final kind = finKindForTransaction({'type': type, 'category': category});

    final row = <String, Object?>{
      'row_uid': rowUid,
      'legacy_seq': seq,
      'origin': 'new',
      'id': id,
      'op_id': opId,
      'kind': kind.name,
      'raw_type': type,
      'amount': amount,
      'occurred_at_raw': stamp,
      'occurred_at_utc': stamp,
      'subscriber_id': subscriberId,
      'portal_subscription_id': portalSubscriptionId,
      'source': source,
      'description': description,
      'funding_account': fundingAccount,
      'archive_cycle_id': archiveCycleId,
      'archive_subject': archiveSubject,
      'prior_debt_payment': priorDebtPayment == null ? null : (priorDebtPayment ? 1 : 0),
      'removed': removed ? 1 : 0,
      'rebate_month': rebateMonth,
      'category': category,
      ...extras,
      'created_at': stamp,
    };
    row['raw_json'] = jsonEncode(SecretScrubber.scrub(row));
    await txn.insert('transactions', row);

    if (const {
      FinKind.payment,
      FinKind.cashActivation,
      FinKind.archivedDebt,
    }.contains(kind)) {
      await txn.insert('payments', {
        'transaction_uid': rowUid,
        'payment_subject': subscriberId ?? portalSubscriptionId,
        'funding_account': fundingAccount,
        'archive_cycle_id': archiveCycleId,
      });
    } else if (kind == FinKind.expense || kind == FinKind.portalFunding) {
      await txn.insert('expenses', {
        'transaction_uid': rowUid,
        'category': category,
        'funding_account': fundingAccount,
      });
    } else if (kind == FinKind.rebate) {
      await txn.insert('rebates', {
        'transaction_uid': rowUid,
        'rebate_month': rebateMonth ?? '',
      });
    }
    return rowUid;
  }

  Future<List<Map<String, Object?>>> entriesByOp(String opId) => txn.rawQuery(
        'SELECT row_uid, id, op_id, raw_type, amount FROM transactions WHERE op_id = ? ORDER BY legacy_seq ASC',
        [opId],
      );
}
