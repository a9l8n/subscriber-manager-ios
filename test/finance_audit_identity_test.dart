import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/services/finance/finance_engine.dart';
import 'package:wakeel_app/services/finance/finance_time.dart';

Map<String, dynamic> _t(String id, String type, num amt, String at, {String cid = 'c1', String? op}) => {
      'id': id,
      if (op != null) 'opId': op,
      'type': type,
      'amount': amt,
      'createdAt': at,
      'customerId': cid,
    };

void main() {
  test('مسح خام − المستبعد = المقبوض (لا فرق غير مفسَّر) مع تكرار ومحذوف وحدود نوفمبر/ديسمبر', () {
    final tx = [
      _t('1', 'income', 10000, '2026-11-30T20:59:59Z'), // 23:59:59 بغداد 30/11 → نوفمبر
      _t('2', 'income', 20000, '2026-11-30T21:00:00Z'), // 00:00 بغداد 1/12 → ديسمبر
      _t('3', 'activation_paid', 35000, '2026-12-01T08:00:00Z', op: 'op_a'),
      _t('4', 'income', 5000, '2026-12-01T09:00:00Z', op: 'op_b'),
    ];
    final hist = [
      // نفس العملية بالمخزنين (مكررة)
      {'id': 'h1', 'opId': 'op_a', 'type': 'activation_paid', 'amount': 35000, 'createdAt': '2026-12-01T08:00:00Z', 'subId': 'c1'},
    ];
    final e = FinanceEngine.build(
        transactions: tx, history: hist, tombstones: {'op_b'});
    final dec = FinRange.monthOf('2026-12');
    final nov = FinRange.monthOf('2026-11');
    final collectedDec = e.summarize(dec).collected;
    final rawDec = 20000 + 35000 + 5000 + 35000; // مسح خام بلا إزالة تكرار/محذوف
    final exclDec = e.excluded
        .where((t) => finCollectedKinds.contains(t.kind) && t.wall != null && dec.contains(t.wall!))
        .fold<double>(0, (a, t) => a + t.amount);
    expect(collectedDec, 20000 + 35000);
    expect(rawDec - exclDec, collectedDec, reason: 'الفرق مفسَّر بالكامل بالمستبعد');
    expect(e.summarize(nov).collected, 10000);
    expect(e.summarize(dec).payers, 1, reason: 'نفس المشترك c1 مرتين');
  });
}
