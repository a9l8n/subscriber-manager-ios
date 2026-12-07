import 'package:sqflite/sqflite.dart';

import '../db/unit_of_work.dart';
import 'write_errors.dart';

/// كتابة أرصدة الترحيل والنوايا وسياسة الدمج.
class DebtWriteRepository {
  DebtWriteRepository(this.txn);

  final UnitOfWorkTxn txn;

  Future<void> putBasis(String subscriptionId,
      {required double base, required int cutoff}) async {
    await txn.insert(
      'debt_basis',
      {
        'subscription_id': subscriptionId,
        'base_amount': base,
        'cutoff_id': cutoff,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> putMergePolicy(String subscriptionId, String policy) async {
    if (policy != 'sum' && policy != 'customer') {
      throw ArgumentError.value(policy, 'policy');
    }
    await txn.insert(
      'debt_merge_policy',
      {'subscription_id': subscriptionId, 'policy': policy},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  /// سجل عملية دين (نظير `_debtOps` القديم).
  Future<void> putOperation({
    required String opKey,
    String? subscriberId,
    required double added,
  }) async {
    await txn.insert(
      'debt_operations',
      {
        'op_key': opKey,
        'subscriber_id': subscriberId,
        'added': added,
        'raw_json': '{}',
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> putIntent({
    required String opId,
    required String subscriberId,
    required double amount,
    String? chargeNote,
    String? payNote,
    double? portalCost,
    bool paid = false,
    String status = 'pending',
    String? endBefore,
  }) async {
    final stamp = DateTime.now().toUtc().toIso8601String();
    await txn.insert('debt_intents', {
      'op_id': opId,
      'subscriber_id': subscriberId,
      'amount': amount,
      'charge_note': chargeNote,
      'pay_note': payNote,
      'portal_cost': portalCost,
      'paid': paid ? 1 : 0,
      'status': status,
      'end_before': endBefore,
      'created_at': stamp,
      'updated_at': stamp,
      'raw_json': '{}',
      'revision': 0,
    });
  }

  /// انتقال حالة النية بقفل إصدار صريح.
  Future<void> setIntentStatus(
    String opId,
    String status, {
    int? expectedRevision,
    String? reason,
  }) async {
    const allowed = {'pending', 'review', 'recovered', 'dismissed'};
    if (!allowed.contains(status)) throw ArgumentError.value(status, 'status');
    final rows = await txn.query('debt_intents',
        where: 'op_id = ?', whereArgs: [opId], limit: 1);
    if (rows.isEmpty) throw StateError('نية غير موجودة: $opId');
    final current = ((rows.first['revision'] as num?) ?? 0).toInt();
    if (expectedRevision != null && expectedRevision != current) {
      throw StaleWriteException(
        table: 'debt_intents',
        key: opId,
        expectedRevision: expectedRevision,
        actualRevision: current,
      );
    }
    final changed = await txn.update(
      'debt_intents',
      {
        'status': status,
        if (reason != null) 'reason': reason,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
        'revision': current + 1,
      },
      where: 'op_id = ? AND revision = ?',
      whereArgs: [opId, current],
    );
    if (changed != 1) {
      throw StaleWriteException(
        table: 'debt_intents',
        key: opId,
        expectedRevision: current,
        actualRevision: -1,
      );
    }
  }
}
