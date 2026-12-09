import 'dart:convert';

import '../../services/finance/finance_engine.dart';
import '../../services/finance/finance_time.dart';
import '../db/unit_of_work.dart';
import '../import/secret_scrubber.dart';

/// كتابة حركة مالية جديدة (append-only) مع امتدادها 1:1.
///
/// - `origin='new'` دائماً، والمشغّلات تمنع إعادة استخدام `op_id` تاريخي.
/// - لا تعديل ولا حذف لأي حركة قديمة.
/// - `raw_json` لقطة تدقيق ثابتة منقّاة (تحمل الحقول التي يقرأها المحرك فقط)،
///   ولا تُحدَّث لاحقاً.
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
    DateTime? occurredAt,
  }) async {
    if (opId.trim().isEmpty) {
      throw ArgumentError('opId مطلوب لكل حركة جديدة');
    }
    if (!amount.isFinite) throw ArgumentError.value(amount, 'amount');
    final at = (occurredAt ?? DateTime.now()).toUtc();
    final atText = at.toIso8601String();
    final dayKey = BaghdadTime.dayKey(BaghdadTime.fromInstant(at));
    final seqRows = await txn.rawQuery(
        'SELECT COALESCE(MAX(legacy_seq), 0) + 1 AS next FROM transactions');
    final seq = ((seqRows.first['next'] as num?) ?? 1).toInt();
    final stamp = DateTime.now().toUtc().toIso8601String();
    final kind = finKindForTransaction({'type': type, 'category': category});
    // حركة محلية بلا معرّف تأخذ معرّف صفها: كل حركة جديدة قابلة للعنونة من
    // الواجهات (إلغاء/عكس) دون تغيير أي حركة تاريخية.
    final effectiveId = id.isEmpty && source == 'local' ? rowUid : id;

    final raw = <String, Object?>{
      'id': effectiveId,
      'opId': opId,
      'type': type,
      'amount': amount,
      'createdAt': atText,
      'date': dayKey,
      if (description != null) 'description': description,
      if (category != null) 'category': category,
      if (fundingAccount != null) 'fundingAccount': fundingAccount,
      if (archiveCycleId != null) 'archiveCycleId': archiveCycleId,
      if (archiveSubject != null) 'archiveSubject': archiveSubject,
      if (priorDebtPayment == true) 'priorDebtPayment': true,
      if (rebateMonth != null) 'rebateMonth': rebateMonth,
      ...extras,
    };

    await txn.insert('transactions', {
      'row_uid': rowUid,
      'legacy_seq': seq,
      'origin': 'new',
      'id': effectiveId,
      'op_id': opId,
      'kind': kind.name,
      'raw_type': type,
      'amount': amount,
      'occurred_at_raw': atText,
      'occurred_at_utc': atText,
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
      'work_kind': extras['workKind'],
      'work_month': extras['workMonth'],
      'work_ref': extras['workRef'],
      'item_name': extras['itemName'],
      'sale_price': extras['salePrice'],
      'capital_part': extras['capitalPart'],
      'work_expense_category': extras['workExpenseCategory'],
      'work_subscriber': extras['workSubscriber'],
      'created_at': stamp,
      'raw_json': jsonEncode(SecretScrubber.scrub(raw)),
    });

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

  /// تصحيح تدقيقي لنوع حركة قائمة (لا يُنشئ صفاً ولا يحذفه).
  /// يقارن النوع المتوقع داخل التحديث نفسه، فلا يُطبَّق على صف تغيّر.
  Future<void> reclassifyTransaction(
    String rowUid, {
    required String expectedRawType,
    required String newRawType,
    bool priorDebtPayment = true,
    String? description,
  }) async {
    final changed = await txn.update(
      'transactions',
      {
        'raw_type': newRawType,
        'kind': finKindOf(newRawType).name,
        'prior_debt_payment': priorDebtPayment ? 1 : null,
        if (description != null) 'description': description,
      },
      where: 'row_uid = ? AND raw_type = ?',
      whereArgs: [rowUid, expectedRawType],
    );
    if (changed != 1) {
      throw StateError(
          'الحركة $rowUid ليست بالنوع المتوقع $expectedRawType أو تغيّرت');
    }
  }

  Future<List<Map<String, Object?>>> entriesByOp(String opId) => txn.rawQuery(
        'SELECT row_uid, id, op_id, raw_type, amount FROM transactions WHERE op_id = ? ORDER BY legacy_seq ASC',
        [opId],
      );
}
