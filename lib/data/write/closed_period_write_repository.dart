import 'dart:convert';

import '../db/unit_of_work.dart';

/// كتابة دورة/شهر مقفل: السجل تاريخي ولا يُعدَّل بعد الإدراج.
class ClosedPeriodWriteRepository {
  ClosedPeriodWriteRepository(this.txn);

  final UnitOfWorkTxn txn;

  Future<void> insertPeriod(Map<String, Object?> values) async {
    await txn.insert('closed_periods', {
      ...values,
      'revision': 0,
    });
  }

  Future<void> addDebtor({
    required String periodId,
    required String subscriberId,
    required double debt,
    String? name,
    String phone = '',
  }) async {
    await txn.insert('closed_period_debtors', {
      'period_id': periodId,
      'subscriber_id': subscriberId,
      'debt': debt,
      'name': name,
      // الهاتف وقت الإقفال (للتذكير بالدين المؤرشف) بلا تغيير مخطط القاعدة.
      'raw_json': phone.trim().isEmpty ? null : jsonEncode({'phone': phone.trim()}),
    });
  }

  Future<void> addUid(String periodId, String uid) async {
    await txn.insert('closed_period_uids', {
      'period_id': periodId,
      'uid': uid,
    });
  }
}
