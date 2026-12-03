import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/services/finance/audit_corrections.dart';

Map<String, dynamic> c(String id, String pid) =>
    {'id': id, 'portalSubscriptionId': pid, 'ledgerAdjust': 0.0, 'ledgerV': 1};
Map<String, dynamic> t(String id, String cid, String type, num a) =>
    {'id': id, 'customerId': cid, 'type': type, 'amount': a};

double bal(List<Map<String, dynamic>> tx, String cid) {
  var s = 0.0;
  for (final x in tx.where((x) => x['customerId'] == cid)) {
    final a = (x['amount'] as num).toDouble();
    if (x['type'] == 'charge') s += a;
    if (x['type'] == 'income' || x['type'] == 'waiver') s -= a;
  }
  return s;
}

void main() {
  List<Map<String, dynamic>> custs() =>
      [c('h', '11516856'), c('f', '11517000'), c('p', '11865738'), c('o', '1')];
  List<Map<String, dynamic>> txs() => [
        t('1', 'h', 'income', 35000),
        t('2', 'f', 'income', 35000),
        t('3', 'p', 'charge', 45000),
        t('4', 'p', 'waiver', 10000),
        t('5', 'o', 'charge', 35000),
      ];

  test('الخطة: حامد/فاضل استحقاق 35,000 فقط، فليحة إعادة تصنيف، والرصيد النهائي صحيح', () {
    final plan = planAuditCorrections(customers: custs(), transactions: txs(), applied: {});
    expect(plan.ok, isTrue);
    expect(plan.addCharges.length, 2);
    expect(plan.reclassify.single['txId'], '4');
    expect(plan.before['11516856'], -35000);
    expect(plan.before['11865738'], 35000);
    // محاكاة التطبيق
    final tx = txs();
    for (final a in plan.addCharges) {
      tx.add(t('n${tx.length}', a['customerId'], 'charge', a['amount']));
    }
    tx.firstWhere((x) => x['id'] == '4')['type'] = 'income';
    expect(bal(tx, 'h'), 0);
    expect(bal(tx, 'f'), 0);
    expect(bal(tx, 'p'), 35000); // دين فليحة يبقى
    expect(bal(tx, 'o'), 35000); // غيرهم لا يتأثر
    // لا قبض جديد: مجموع income = القبوض الأصلية + 10,000 المعاد تصنيفها
    expect(tx.where((x) => x['type'] == 'income').fold<num>(0, (s, x) => s + (x['amount'] as num)), 80000);
    expect(tx.where((x) => x['type'] == 'waiver').length, 0);
  });

  test('منع التكرار: بعد التطبيق لا خطة، والحالة الجديدة تتعارض', () {
    expect(planAuditCorrections(customers: custs(), transactions: txs(), applied: {auditCorrectionId}).ok, isFalse);
    final tx = txs()..add(t('9', 'h', 'charge', 35000));
    final plan = planAuditCorrections(customers: custs(), transactions: tx, applied: {});
    expect(plan.ok, isFalse);
    expect(plan.conflicts, isNotEmpty);
  });

  test('تعارض واحد يلغي كل التعديلات (all-or-nothing)', () {
    final tx = txs()..removeWhere((x) => x['id'] == '4');
    final plan = planAuditCorrections(customers: custs(), transactions: tx, applied: {});
    expect(plan.ok, isFalse);
    expect(plan.conflicts.length, 1);
    expect(plan.addCharges, isEmpty);
    expect(plan.reclassify, isEmpty);
    expect(plan.after, isEmpty);
  });

  test('رقم حركة مكرر لمشترك آخر يمنع التصحيح', () {
    final tx = txs()..add(t('4', 'o', 'waiver', 10000));
    final result = planAuditCorrections(
        customers: custs(), transactions: tx, applied: {});
    expect(result.ok, isFalse);
    expect(result.reclassify, isEmpty);
    expect(result.addCharges, isEmpty);
  });

  test('الرصيد الدائن المتوقع يجب أن يظهر في السجل الفعلي', () {
    final cs = custs();
    cs.first.remove('ledgerV');
    expect(planAuditCorrections(
        customers: cs, transactions: txs(), applied: {}).ok, isFalse);
    cs.first['ledgerV'] = 1;
    cs.first['ledgerAdjust'] = 'NaN';
    expect(planAuditCorrections(
        customers: cs, transactions: txs(), applied: {}).ok, isFalse);
  });

  test('زبون مكرر أو غائب يوقف التنفيذ', () {
    final cs = custs()..add(c('h2', '11516856'));
    expect(planAuditCorrections(customers: cs, transactions: txs(), applied: {}).ok, isFalse);
  });
}
