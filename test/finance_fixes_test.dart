import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/services/finance/closed_period_compat.dart';
import 'package:wakeel_app/services/finance/owner_ledger.dart';

void main() {
  final legacy = <String, dynamic>{
    'id': 'x',
    'label': 'حساب تشرين الثاني ٢٠٢٦',
    'from': '2026-11-01',
    'to': '2026-11-18',
    'summary': {'income': 0, 'expense': 0, 'net': 0, 'debt': 350000},
    'debts': [
      {'customerId': 'a', 'name': 'أ', 'debt': 35000},
      {'customerId': 'b', 'name': 'ب', 'debt': 140000},
    ],
  };

  test('المخطط القديم يُحوَّل للعرض: شهر وأسماء ومدينون بلا null', () {
    expect(isLegacyClosedPeriod(legacy), isTrue);
    final n = normalizeClosedPeriod(legacy);
    expect(n['month'], '2026-11');
    expect(n['activations'], 0);
    expect((n['debtors'] as List).length, 2);
    expect(n['debtTotal'], 175000);
    expect(n['legacy'], isTrue);
    expect(n['isTest'], isTrue);
    // الأصل لم يتغيّر
    expect(legacy.containsKey('debtors'), isFalse);
    expect(legacy['month'], isNull);
  });

  test('المخطط الحالي لا يُمَسّ', () {
    final cur = {'month': '2026-12', 'cycleFrom': '2026-12-01T00:00:00Z', 'debtors': []};
    expect(isLegacyClosedPeriod(cur), isFalse);
    expect(identical(normalizeClosedPeriod(cur), cur), isTrue);
  });

  test('دفتر المالك: رأس مال ومسحوبات وتحويلات وإلغاء', () {
    final e = [
      {'kind': 'openingCash', 'amount': 100000},
      {'kind': 'capitalIn', 'amount': 1360000},
      {'kind': 'withdrawal', 'amount': 200000},
      {'kind': 'cashToCard', 'amount': 140000},
      {'kind': 'capitalOut', 'amount': 50000, 'voided': true},
      {'kind': 'bogus', 'amount': 5},
    ];
    final s = OwnerLedger.summarize(e);
    expect(s.capitalIn, 1360000);
    expect(s.capitalOut, 0);
    expect(s.withdrawals, 200000);
    expect(s.capitalOutstanding, 1360000);
    expect(s.cashDelta, 1360000 - 200000 - 140000);
    expect(s.cardDelta, 140000);
    expect(s.expectedCash(618000), 100000 + 618000 + 1020000);
  });

  test('تحقق الإدخال', () {
    expect(OwnerLedger.validate('capitalIn', 0), isNotNull);
    expect(OwnerLedger.validate('x', 5), isNotNull);
    expect(OwnerLedger.validate('withdrawal', 5), isNull);
  });
}
