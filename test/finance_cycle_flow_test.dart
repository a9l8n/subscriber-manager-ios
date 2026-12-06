// تفعيل بدين لا يزيد المقبوضات، وتحصيل الدين القديم لا يدخل إيراد الدورة.
import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/services/finance/finance_engine.dart';
import 'package:wakeel_app/services/finance/finance_time.dart';
import 'package:wakeel_app/services/finance/owner_ledger.dart';

Map<String, dynamic> _tx(String id, String type, num amount, String at,
        {String cid = 'c1', Map<String, dynamic> extra = const {}}) =>
    {
      'id': id,
      'customerId': cid,
      'type': type,
      'amount': amount,
      'createdAt': at,
      'date': at.substring(0, 10),
      'description': '',
      ...extra,
    };

void main() {
  _more();
  final now = BaghdadTime.nowWall();
  final at = '${BaghdadTime.dayKey(now)}T10:00:00';

  test('تفعيل بدين 35,000: المقبوضات وصافي التدفق صفر', () {
    final e = FinanceEngine.build(transactions: [
      _tx('1', 'activation_debt', 35000, at),
      _tx('2', 'charge', 35000, at),
    ], history: const []);
    final s = e.summarize(FinRange.cycle());
    expect(s.collected, 0);
    expect(s.netCashFlow, 0);
    expect(s.subscriptionNetFlow, 0);
    expect(s.newCharges, 35000);
  });

  test('تحصيل دين قديم: يزيد حركة الصندوق ولا يدخل صافي اشتراكات الدورة', () {
    final e = FinanceEngine.build(
      transactions: [
        _tx('1', 'income', 20000, at, extra: {'priorDebtPayment': true}),
      ],
      history: const [],
    );
    final s = e.summarize(FinRange.cycle());
    expect(s.netCashFlow, 20000);
    expect(s.previousDebtCollected, 20000);
    expect(s.cycleSubscriptionReceipts, 0);
    expect(s.subscriptionNetFlow, 0);
  });

  test('تسديد المالك الكامل يصفّر المستحق ولا يخصم الصندوق مرتين', () {
    final entries = [
      {'id': 'a', 'kind': 'capitalIn', 'amount': 1577000},
      {'id': 'b', 'kind': 'settlement', 'amount': 1577000, 'cashAffected': false},
    ];
    final sum = OwnerLedger.summarize(entries);
    expect(sum.totalDue, 0);
    expect(sum.cashDelta, 1577000); // خروج النقد سُجّل سابقاً خارج الدفتر
    final live = OwnerLedger.summarize([
      entries.first,
      {'id': 'c', 'kind': 'settlement', 'amount': 500000},
    ]);
    expect(live.totalDue, 1077000);
    expect(live.cashDelta, 1077000);
  });
}

void _more() {
  test('تفاصيل تحصيل الديون السابقة تطابق مجموع الكارت', () {
    final now = BaghdadTime.nowWall();
    final at = '${BaghdadTime.dayKey(now)}T10:00:00';
    final e = FinanceEngine.build(transactions: [
      _tx('1', 'income', 20000, at, extra: {'priorDebtPayment': true}),
      _tx('2', 'income', 5000, at, cid: 'c2'),
    ], history: const []);
    final s = e.summarize(FinRange.cycle());
    expect(s.previousCollections.fold<double>(0, (n, c) => n + c.amount),
        s.previousDebtCollected);
    expect(s.previousCollections.length, 1);
  });
}
