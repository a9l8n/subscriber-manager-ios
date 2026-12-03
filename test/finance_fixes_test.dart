import 'dart:io';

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

  String src(String p) => File(p).readAsStringSync();

  test('«استلمته» عند تخفيض الدين يسجل قبضاً (addPayment) وليس waiver', () {
    final t = src('lib/screens/subscriber_detail_screen.dart');
    final i = t.indexOf('if (received) {');
    expect(i, greaterThan(0));
    final branch = t.substring(i, i + 260);
    expect(branch, contains('addPayment('));
    expect(branch.split('} else {').first, isNot(contains('setDebt(')));
  });

  test('حذف الزبون يؤرشف حركاته قبل الإزالة', () {
    final t = src('lib/services/app_state.dart');
    final d = t.indexOf('Future<void> deleteSubscriberData');
    final body = t.substring(d, d + 1800);
    expect(body.indexOf("'subscriber_delete'"), greaterThan(0));
    expect(body.indexOf("'subscriber_delete'"),
        lessThan(body.indexOf("localState['customers'] =")));
  });

  test('تسوية الرصيد الدائن لا تُنفَّذ إلا بعد حوار تأكيد، والمبلغ مقيّد بالرصيد', () {
    final ui = src('lib/screens/owner_ledger_screen.dart');
    expect(ui.indexOf('تأكيد التسوية'), lessThan(ui.indexOf('settleCreditCustomer')));
    expect(ui, contains('if (ok == true)'));
    final st = src('lib/services/app_state.dart');
    expect(st, contains('لا يوجد رصيد دائن بهذا المبلغ'));
  });

  test('الأرشيف القديم لا يُعرض مسدَّداً ولا يُسدَّد منه', () {
    final ui = src('lib/screens/month_archive_screen.dart');
    expect(ui, contains("p['legacy'] != true && now <= 0"));
    expect(ui, contains("p['legacy'] == true"));
  });

  test('لا قيم افتتاحية افتراضية: دفتر فارغ = صفر', () {
    final s = OwnerLedger.summarize(const []);
    expect(s.expectedCash(0), 0);
    expect(s.expectedCash(618000), 618000);
    expect(s.expectedCard(), 0);
    expect(s.openingWallet, 0);
  });

  test('إلغاء حركة بالدفتر يزيل أثرها لا الحركة', () {
    final e = [
      {'kind': 'withdrawal', 'amount': 100000, 'voided': true},
      {'kind': 'withdrawal', 'amount': 50000},
    ];
    expect(OwnerLedger.summarize(e).withdrawals, 50000);
  });
}
