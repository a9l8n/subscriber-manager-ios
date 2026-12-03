// اختبارات المحاسبة الموحّدة: تعريفات، تكرار، توقيت بغداد، دمج، نسخ/استرجاع، أداء.
//   flutter test test/finance_engine_test.dart
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/services/finance/finance_backup.dart';
import 'package:wakeel_app/services/finance/finance_engine.dart';
import 'package:wakeel_app/services/finance/finance_merge.dart';
import 'package:wakeel_app/services/finance/finance_time.dart';

Map<String, dynamic> tx(String id, String type, num amount, String at,
        {String cid = 'c1', String? opId, String? note}) =>
    {
      'id': id,
      if (opId != null) 'opId': opId,
      'customerId': cid,
      'type': type,
      'amount': amount,
      'createdAt': at,
      'date': at.length >= 10 ? at.substring(0, 10) : at,
      'description': note ?? '',
    };

Map<String, dynamic> hist(String id, String type, num amount, String at,
        {String sub = 'p1'}) =>
    {
      'id': id,
      'subId': sub,
      'type': type,
      'amount': amount,
      'createdAt': at,
      'date': at.substring(0, 10),
    };

FinanceEngine eng(List<Map> t, List<Map> h,
        {Map<String, String> c2s = const {},
        Set<String> tomb = const {},
        Map<String, FinOpening> opening = const {}}) =>
    FinanceEngine.build(
        transactions: t,
        history: h,
        customerToSubject: c2s,
        tombstones: tomb,
        opening: opening);

void main() {
  group('توقيت بغداد', () {
    test('UTC 21:30 يوم 31 = 00:30 يوم 1 ببغداد (حدّ الشهر)', () {
      final w = BaghdadTime.parse('2026-01-31T21:30:00.000Z')!;
      expect(BaghdadTime.monthKey(w), '2026-02');
      expect(BaghdadTime.dayKey(w), '2026-02-01');
    });
    test('UTC 20:59:59 يوم 31 ما زال الشهر السابق', () {
      final w = BaghdadTime.parse('2026-01-31T20:59:59Z')!;
      expect(BaghdadTime.monthKey(w), '2026-01');
    });
    test('نص بلا منطقة = ساعة بغداد نفسها، وتاريخ فقط = ذلك اليوم', () {
      expect(BaghdadTime.dayKey(BaghdadTime.parse('2026-03-05T23:50:00')!),
          '2026-03-05');
      expect(BaghdadTime.dayKey(BaghdadTime.parse('2026-03-05')!), '2026-03-05');
      expect(BaghdadTime.dayKey(BaghdadTime.parse('05/03/2026 10:00')!),
          '2026-03-05');
    });
    test('الفترات لا تعتمد على توقيت الجهاز: now ثابت يعطي نفس الحدود', () {
      final now = DateTime.utc(2026, 5, 31, 21, 5); // 00:05 يونيو ببغداد
      expect(FinRange.today(now).from, DateTime.utc(2026, 6, 1));
      expect(FinRange.month(now).from, DateTime.utc(2026, 6, 1));
      expect(FinRange.month(now).to, DateTime.utc(2026, 7, 1));
    });
    test('منتصف الليل بالضبط: [from, to)', () {
      final r = FinRange.monthOf('2026-02');
      expect(r.contains(DateTime.utc(2026, 2, 1)), isTrue);
      expect(r.contains(DateTime.utc(2026, 3, 1)), isFalse);
      expect(r.contains(DateTime.utc(2026, 2, 28, 23, 59, 59)), isTrue);
    });
  });

  group('تعريفات المقبوض والدافعين', () {
    final t = [
      tx('1', 'income', 50000, '2026-02-03T08:00:00Z', cid: 'c1'),
      tx('2', 'income', 25000, '2026-02-04T08:00:00Z', cid: 'c1'), // تسديد ثانٍ لنفس المشترك
      tx('3', 'activation_paid', 20000, '2026-02-05T08:00:00Z', cid: 'c2'),
      tx('4', 'activation_debt', 30000, '2026-02-06T08:00:00Z', cid: 'c3'),
      tx('5', 'charge', 30000, '2026-02-06T08:00:00Z', cid: 'c3'),
      tx('6', 'expense', 10000, '2026-02-07T08:00:00Z', cid: ''),
      tx('7', 'waiver', 5000, '2026-02-08T08:00:00Z', cid: 'c3'),
      tx('8', 'income', 999, '2026-01-10T08:00:00Z', cid: 'c9'), // شهر آخر
    ];
    final h = [hist('9', 'income', 40000, '2026-02-09T08:00:00Z', sub: 'p7')];
    final e = eng(t, h);
    final s = e.summarize(FinRange.monthOf('2026-02'));
    test('المقبوض = تسديد + تجديد نقدي من المخزنين', () {
      expect(s.payments, 50000 + 25000 + 40000);
      expect(s.cashActivations, 20000);
      expect(s.collected, 135000);
    });
    test('التفعيل بدين ليس مقبوضاً', () {
      expect(s.debtActivationsCount, 1);
      expect(s.collected, 135000);
    });
    test('الدافعون = مشتركون مميّزون (c1 مرة واحدة)', () {
      expect(s.payers, 3); // c1, c2, p7
    });
    test('صافي التدفق النقدي والمصروفات', () {
      expect(s.expenses, 10000);
      expect(s.netCashFlow, 135000 - 10000);
    });
    test('الراجع المتوقع لا يدخل المقبوض؛ الراجع المستلم يدخل التدفق فقط', () {
      final e2 = eng([
        ...t,
        {
          'id': '10',
          'type': 'rebate',
          'amount': 70000,
          'rebateMonth': '2026-01',
          'createdAt': '2026-02-10T08:00:00Z',
          'customerId': ''
        }
      ], h);
      final s2 = e2.summarize(FinRange.monthOf('2026-02'));
      expect(s2.collected, 135000);
      expect(s2.rebateReceived, 70000);
      expect(s2.netCashFlow, 135000 + 70000 - 10000);
      expect(e2.rebateForMonth('2026-01'), 70000);
    });
    test('شهر آخر لا يدخل', () {
      expect(e.summarize(FinRange.monthOf('2026-01')).payments, 999);
    });
  });

  group('الربح المحاسبي مقابل التدفق النقدي', () {
    test('تسديد دين سابق يرفع التدفق والمقبوض ولا يرفع الربح المحاسبي', () {
      final t = [
        tx('1', 'charge', 60000, '2026-01-10T08:00:00Z', cid: 'c1'),
        tx('2', 'income', 100000, '2026-02-10T08:00:00Z', cid: 'c1'),
        tx('3', 'expense', 10000, '2026-02-11T08:00:00Z', cid: ''),
      ];
      final s = eng(t, []).summarize(FinRange.monthOf('2026-02'));
      expect(s.collected, 100000);
      expect(s.priorDebtCollected, 60000);
      expect(s.netCashFlow, 100000 - 10000);
      expect(s.netProfitAccrual, -10000, reason: 'لا إيراد جديد بفبراير');
    });
    test('الافتتاحي يُحسب كدين سابق', () {
      final t = [tx('2', 'income', 50000, '2026-02-10T08:00:00Z', cid: 'c1')];
      final s = eng(t, [], opening: {'c1': const FinOpening(80000)})
          .summarize(FinRange.monthOf('2026-02'));
      expect(s.priorDebtCollected, 50000);
      expect(s.netProfitAccrual, 0);
    });
    test('دين نشأ وسُدّد بنفس الشهر: ربح الشهر يحتسبه مرة واحدة (عند النشوء)', () {
      final t = [
        tx('1', 'charge', 35000, '2026-02-02T08:00:00Z', cid: 'c1'),
        tx('2', 'income', 35000, '2026-02-03T08:00:00Z', cid: 'c1'),
      ];
      final s = eng(t, []).summarize(FinRange.monthOf('2026-02'));
      expect(s.priorDebtCollected, 0);
      expect(s.netProfitAccrual, 35000);
    });
    test('تجديد نقدي + دين جديد + راجع الشهر − مصروف − إعفاء', () {
      final t = [
        tx('1', 'activation_paid', 20000, '2026-02-02T08:00:00Z', cid: 'c1'),
        tx('2', 'charge', 30000, '2026-02-03T08:00:00Z', cid: 'c2'),
        tx('3', 'activation_debt', 30000, '2026-02-03T08:00:30Z', cid: 'c2'),
        tx('4', 'waiver', 5000, '2026-02-04T08:00:00Z', cid: 'c2'),
        tx('5', 'expense', 7000, '2026-02-05T08:00:00Z', cid: ''),
        {'id': '6', 'type': 'rebate', 'amount': 14000, 'rebateMonth': '2026-02', 'createdAt': '2026-03-02T08:00:00Z', 'customerId': ''},
      ];
      final s = eng(t, []).summarize(FinRange.monthOf('2026-02'));
      expect(s.rebateAccrued, 14000);
      expect(s.netProfitAccrual, 20000 + 30000 - 5000 + 14000 - 7000);
      expect(s.rebateReceived, 0, reason: 'استُلم بآذار لا فبراير (تدفق)');
      expect(s.unpairedCount, 0, reason: 'مقترن بإضافة دين');
    });
    test('تعديل الدين اليدوي لا يُحتسب إيراداً ولا إعفاءً', () {
      final t = [
        tx('1', 'charge', 9000, '2026-02-02T08:00:00Z', cid: 'c1', note: 'تعديل الدين'),
        tx('2', 'waiver', 4000, '2026-02-03T08:00:00Z', cid: 'c1', note: 'تعديل الدين'),
        tx('3', 'charge', 1000, '2026-02-04T08:00:00Z', cid: 'c1'),
      ];
      final s = eng(t, []).summarize(FinRange.monthOf('2026-02'));
      expect(s.adjustCharges, 9000);
      expect(s.adjustWaivers, 4000);
      expect(s.netProfitAccrual, 1000);
    });
    test('الراجع المستحق لا يُنسب ليوم/أسبوع', () {
      final t = [
        {'id': '6', 'type': 'rebate', 'amount': 14000, 'rebateMonth': '2026-02', 'createdAt': '2026-02-20T08:00:00Z', 'customerId': ''},
      ];
      final e = eng(t, []);
      expect(e.summarize(FinRange.monthOf('2026-02')).rebateAccrued, 14000);
      expect(e.summarize(FinRange(DateTime.utc(2026, 2, 20), DateTime.utc(2026, 2, 21))).rebateAccrued, 0);
    });
  });

  group('تسديد غير قابل للتصنيف', () {
    test('مشترك مجهول أو برصيدين متداخلين: يُعرض منفصلاً ولا يُخمَّن', () {
      final t = [
        tx('1', 'charge', 50000, '2026-01-10T08:00:00Z', cid: 'c1'),
        tx('2', 'income', 20000, '2026-02-10T08:00:00Z', cid: 'c1'),
        tx('3', 'income', 7000, '2026-02-11T08:00:00Z', cid: ''),
      ];
      final e = FinanceEngine.build(
          transactions: t, history: const [], ambiguous: {'c1'});
      final s = e.summarize(FinRange.monthOf('2026-02'));
      expect(s.unclassifiedPayments, 27000);
      expect(s.unclassifiedCount, 2);
      expect(s.priorDebtCollected, 0);
      expect(s.collectedOnCurrent, 0);
      expect(s.collected, 27000, reason: 'المقبوض الفعلي لا يتأثر بالتصنيف');
    });
  });

  group('تفعيل بدين بلا دين مقترن', () {
    test('بلا إضافة دين: يُبلَّغ ويُعرض منفصلاً ولا يدخل الربح', () {
      final t = [tx('1', 'activation_debt', 30000, '2026-02-03T08:00:00Z', cid: 'c2')];
      final e = eng(t, []);
      final s = e.summarize(FinRange.monthOf('2026-02'));
      expect(s.unpairedCount, 1);
      expect(s.unpairedDebtActivation, 30000);
      expect(s.netProfitAccrual, 0);
      expect(e.issues.any((i) => i.code == 'unpaired_debt_activation'), isTrue);
    });
    test('الإضافة تُستهلك مرة واحدة: تفعيلان وإضافة واحدة = تفعيل غير مقترن', () {
      final t = [
        tx('1', 'activation_debt', 30000, '2026-02-03T08:00:00Z', cid: 'c2'),
        tx('2', 'activation_debt', 30000, '2026-02-03T08:01:00Z', cid: 'c2'),
        tx('3', 'charge', 30000, '2026-02-03T08:00:10Z', cid: 'c2'),
      ];
      expect(eng(t, []).summarize(FinRange.monthOf('2026-02')).unpairedCount, 1);
    });
    test('إضافة بعيدة (> 5 دقائق) أو مبلغ مختلف لا تقترن', () {
      final t = [
        tx('1', 'activation_debt', 30000, '2026-02-03T08:00:00Z', cid: 'c2'),
        tx('2', 'charge', 30000, '2026-02-03T08:10:00Z', cid: 'c2'),
        tx('3', 'activation_debt', 40000, '2026-02-04T08:00:00Z', cid: 'c2'),
        tx('4', 'charge', 39999, '2026-02-04T08:00:00Z', cid: 'c2'),
      ];
      expect(eng(t, []).summarize(FinRange.monthOf('2026-02')).unpairedCount, 2);
    });
  });

  group('منع الاحتساب المزدوج', () {
    test('نفس المعرّف والمحتوى بالمخزنين: مرة واحدة + تقرير تكرار', () {
      final a = tx('555', 'income', 1000, '2026-02-03T08:00:00Z', cid: 'p1');
      final b = hist('555', 'income', 1000, '2026-02-03T08:00:00Z', sub: 'p1');
      final e = eng([a], [b]);
      expect(e.txs.length, 1);
      expect(e.issues.where((i) => i.code == 'duplicate').length, 1);
      expect(e.summarize(FinRange.monthOf('2026-02')).payments, 1000);
    });
    test('نفس المبلغ والتاريخ والمشترك بمعرّفين مختلفين = عمليتان (ليس دليلاً)', () {
      final e = eng([
        tx('1', 'income', 1000, '2026-02-03T08:00:00Z'),
        tx('2', 'income', 1000, '2026-02-03T08:00:00Z'),
      ], []);
      expect(e.txs.length, 2);
      expect(e.summarize(FinRange.monthOf('2026-02')).payments, 2000);
    });
    test('نفس المعرّف بمحتوى مختلف = تعارض: الاثنتان تُحتسبان ويُبلَّغ', () {
      final e = eng([tx('7', 'income', 1000, '2026-02-03T08:00:00Z')],
          [hist('7', 'income', 2500, '2026-02-03T08:00:00Z')]);
      expect(e.txs.length, 2);
      expect(e.issues.any((i) => i.code == 'conflict'), isTrue);
    });
    test('حركتان بلا معرّف متطابقتان تُحتسبان معاً ويُبلَّغ عن غياب المعرّف', () {
      final a = {'type': 'income', 'amount': 500, 'createdAt': '2026-02-03T08:00:00Z', 'customerId': 'c1'};
      final e = eng([a, Map<String, dynamic>.from(a)], []);
      expect(e.txs.length, 2);
      expect(e.issues.where((i) => i.code == 'no_id').length, 2);
      expect(e.txs[0].uid == e.txs[1].uid, isFalse);
    });
    test('حركة يتيمة local: بمخزن البوابة لا تُحتسب ولا تُحذف (تبقى بالمستبعدة)', () {
      final e = eng([], [hist('9', 'income', 777, '2026-02-03T08:00:00Z', sub: 'local:c1')]);
      expect(e.txs, isEmpty);
      expect(e.excluded.length, 1);
      expect(e.issues.single.code, 'orphan');
    });
    test('تحويل العميل المحلي لمفتاح بوابة: دافع واحد لا اثنان', () {
      final e = eng([tx('1', 'income', 100, '2026-02-03T08:00:00Z', cid: 'c1')],
          [hist('2', 'income', 100, '2026-02-04T08:00:00Z', sub: 'p1')],
          c2s: {'c1': 'p1'});
      expect(e.summarize(FinRange.monthOf('2026-02')).payers, 1);
    });
    test('المحذوف المعتمد لا يُحتسب', () {
      final e = eng([tx('1', 'income', 100, '2026-02-03T08:00:00Z')], [], tomb: {'1'});
      expect(e.txs, isEmpty);
    });
    test('حركات بلا تاريخ أو نوع مجهول لا تدخل المجاميع وتُبلَّغ', () {
      final e = eng([
        {'id': '1', 'type': 'income', 'amount': 5, 'customerId': 'c1'},
        {'id': '2', 'type': 'weird', 'amount': 5, 'createdAt': '2026-02-03T08:00:00Z'},
      ], []);
      final s = e.summarize(FinRange.monthOf('2026-02'));
      expect(s.collected, 0);
      expect(e.issues.map((i) => i.code), containsAll(['no_date', 'unknown_type']));
    });
  });

  group('التفاصيل القابلة للضغط تطابق المجاميع', () {
    test('مجموع query(المقبوض) = summarize.collected لكل فترة ونوع', () {
      final t = [
        tx('1', 'income', 100, '2026-02-03T08:00:00Z'),
        tx('2', 'activation_paid', 200, '2026-02-04T08:00:00Z', cid: 'c2'),
        tx('3', 'expense', 50, '2026-02-05T08:00:00Z', cid: ''),
      ];
      final e = eng(t, [hist('4', 'income', 400, '2026-02-06T08:00:00Z')]);
      final r = FinRange.monthOf('2026-02');
      final q = e.query(range: r, kinds: finCollectedKinds);
      expect(q.fold<double>(0, (a, x) => a + x.amount), e.summarize(r).collected);
      expect(q.first.amount, 400); // الأحدث أولاً
      expect(e.query(range: r, subject: 'c2').length, 1);
    });
  });

  group('دمج المزامنة والاستيراد', () {
    Map<String, dynamic> h(String id, num a, [String? op]) => {
          'id': id,
          if (op != null) 'opId': op,
          'subId': 'p1',
          'type': 'income',
          'amount': a,
          'createdAt': '2026-02-03T08:00:00Z'
        };
    test('اتحاد بالمعرّف: حركة من الجهاز الآخر لا تضيع', () {
      final r = FinanceMerge.mergeLists([h('1', 10)], [h('1', 10), h('2', 20)], {});
      expect(r.merged.map((x) => x['id']), ['1', '2']);
      expect(r.added, 1);
    });
    test('المحذوف المعتمد لا يُحيا من النسخة القادمة', () {
      final tomb = FinanceMerge.tombstones([{'id': '2'}], const []);
      final r = FinanceMerge.mergeLists([h('1', 10)], [h('2', 20)], tomb);
      expect(r.merged.length, 1);
      expect(r.skippedDeleted, 1);
    });
    test('tombstone بالـ opId وبـ deletedOpIds (بعد تجاوز سقف 500 للسجل)', () {
      final tomb = FinanceMerge.tombstones([{'opId': 'op_a'}], ['77']);
      final r = FinanceMerge.mergeLists(
          [], [h('3', 1, 'op_a'), h('77', 2), h('4', 3)], tomb);
      expect(r.merged.map((x) => x['id']), ['4']);
    });
    test('دمج مرتين لا يكرر (idempotent)', () {
      final a = [h('1', 10)];
      final b = [h('1', 10), h('2', 20)];
      final once = FinanceMerge.mergeLists(a, b, {}).merged;
      final twice = FinanceMerge.mergeLists(once, b, {}).merged;
      expect(twice.length, once.length);
    });
    test('تعارض المعرّف: الحالي يغلب ويُسجَّل التعارض، لا فقدان', () {
      final r = FinanceMerge.mergeLists([h('1', 10)], [h('1', 99)], {});
      expect(r.merged.single['amount'], 10);
      expect(r.conflicts.length, 1);
    });
    test('بلا معرّف: أكبر عدد من الجانبين (لا تضاعف ولا حذف)', () {
      Map<String, dynamic> n() => {'type': 'income', 'amount': 5, 'createdAt': '2026-02-03T08:00:00Z', 'subId': 'p1'};
      final r = FinanceMerge.mergeLists([n(), n()], [n(), n(), n()], {});
      expect(r.merged.length, 3);
    });
    test('الأرشيف القديم بلا معرف يحتفظ بالدورات المختلفة عند الدمج', () {
      final nov = <String, dynamic>{
        'from': '2026-11-01', 'to': '2026-11-18',
        'debts': [{'customerId': 'a', 'name': 'أحمد', 'debt': 100}],
      };
      final dec = <String, dynamic>{
        'from': '2026-12-01', 'to': '2026-12-18',
        'debts': [{'customerId': 'b', 'name': 'علي', 'debt': 200}],
      };
      expect(FinanceMerge.mergeClosed([nov], [nov, dec]).periods, [nov, dec]);
    });
    test('الأشهر المقفلة: اختلاف الأرقام لا يُطبَّق بصمت ويُسجَّل', () {
      final r = FinanceMerge.mergeClosed(
          [{'id': 'month-2026-01', 'month': '2026-01', 'collected': 100}],
          [{'id': 'month-2026-01', 'month': '2026-01', 'collected': 250}, {'id': 'month-2026-02', 'month': '2026-02', 'collected': 5}]);
      expect(r.periods.firstWhere((p) => p['month'] == '2026-01')['collected'], 100);
      expect(r.periods.length, 2);
      expect(r.conflicts.single['fields'], ['collected']);
    });
  });

  group('نسخة احتياطية واسترجاع', () {
    Map<String, dynamic> state() => {
          'customers': [
            {'id': 'c1', 'name': 'علي', 'phone': '0770', 'openingDebt': 100, 'ledgerAdjust': 5, 'ledgerV': 1, 'cardNumber': '4111111111111111', 'password': 'x'}
          ],
          'transactions': [
            tx('1', 'income', 10, '2026-02-03T08:00:00Z'),
            {...tx('2', 'expense', 3, '2026-02-04T08:00:00Z', cid: ''), 'cardToken': 'zzz'}
          ],
          'closedPeriods': [{'id': 'month-2026-01', 'month': '2026-01', 'collected': 9}],
          'settings': {
            'ftthHistory': [hist('9', 'income', 7, '2026-02-05T08:00:00Z')],
            'deletedOps': [{'id': '44'}],
            'ftthDebtBase': {'p1': {'b': 5, 'c': 1}},
            'cloudBackupGoogleEmail': 'a@b.c',
            'someApiToken': 'SECRET',
          }
        };
    test('لا تتضمن بطاقات ولا كلمات مرور ولا هواتف ولا رموز', () {
      final b = FinanceBackup.build(state());
      final s = jsonEncode(b);
      expect(s.contains('4111111111111111'), isFalse);
      expect(s.contains('password'), isFalse);
      expect(s.contains('cardToken'), isFalse);
      expect(s.contains('SECRET'), isFalse);
      expect(s.contains('0770'), isFalse);
      expect(s.contains('a@b.c'), isFalse);
      expect(FinanceBackup.verify(b), isNull);
    });
    test('استرجاع يعيد السجلات المفقودة ويحفظ الافتتاحي الحالي', () {
      final good = state();
      final backup = jsonDecode(jsonEncode(FinanceBackup.build(good))) as Map<String, dynamic>;
      final broken = state();
      (broken['transactions'] as List).clear();
      (broken['settings'] as Map)['ftthHistory'] = [];
      ((broken['customers'] as List).first as Map)['openingDebt'] = 999999;
      final r = FinanceBackup.apply(broken, backup);
      final eGood = eng((good['transactions'] as List).cast<Map>(), ((good['settings'] as Map)['ftthHistory'] as List).cast<Map>());
      final eBack = eng((r.state['transactions'] as List).cast<Map>(), ((r.state['settings'] as Map)['ftthHistory'] as List).cast<Map>());
      final range = FinRange.monthOf('2026-02');
      expect(eBack.summarize(range).collected, eGood.summarize(range).collected);
      expect(((r.state['customers'] as List).first as Map)['openingDebt'], 999999);
      // حقول غير مالية لم تُلمس
      expect(((r.state['customers'] as List).first as Map)['phone'], '0770');
      expect(r.missingCustomers, isEmpty);
    });
    test('نسخة معدَّلة أو تالفة تُرفض، والمدخل لا يتغيّر', () {
      final backup = jsonDecode(jsonEncode(FinanceBackup.build(state()))) as Map<String, dynamic>;
      ((backup['payload'] as Map)['transactions'] as List).removeLast();
      expect(FinanceBackup.verify(backup), isNotNull);
      final st = state();
      expect(() => FinanceBackup.apply(st, backup), throwsFormatException);
      expect((st['transactions'] as List).length, 2);
    });
    test('عميل محذوف بعد النسخة: يُبلَّغ ولا يُنشأ', () {
      final backup = jsonDecode(jsonEncode(FinanceBackup.build(state()))) as Map<String, dynamic>;
      final st = state()..['customers'] = [];
      final r = FinanceBackup.apply(st, backup);
      expect(r.missingCustomers, ['c1']);
      expect(r.state['customers'], isEmpty);
    });
  });

  group('تقرير المطابقة', () {
    test('يعدّ المخزنين والمجاميع والمكرر واليتيم', () {
      final e = eng([
        tx('1', 'income', 100, '2026-02-03T08:00:00Z'),
        tx('2', 'activation_paid', 50, '2026-02-03T08:00:00Z', cid: 'c2'),
        tx('3', 'expense', 10, '2026-02-03T08:00:00Z', cid: ''),
      ], [
        hist('1', 'income', 100, '2026-02-03T08:00:00Z', sub: 'c1'),
        hist('8', 'income', 5, '2026-02-03T08:00:00Z', sub: 'local:x'),
      ]);
      final r = e.reconciliation();
      expect(r['localCount'], 3);
      expect(r['portalCount'], 2);
      expect((r['totals'] as Map)['payments'], 100);
      expect((r['totals'] as Map)['cashActivations'], 50);
      expect((r['totals'] as Map)['expenses'], 10);
      expect((r['duplicates'] as List).length, 1);
      expect((r['orphans'] as List).length, 1);
    });
  });

  group('أداء', () {
    test('50 ألف حركة: بناء + ملخص + استعلام سريعة، والملخص مخزَّن', () {
      final t = <Map<String, dynamic>>[];
      for (var i = 0; i < 50000; i++) {
        t.add(tx('$i', i % 7 == 0 ? 'charge' : 'income', 1000 + i % 50,
            '2026-02-${(1 + i % 27).toString().padLeft(2, '0')}T08:00:00Z',
            cid: 'c${i % 5000}'));
      }
      final sw = Stopwatch()..start();
      final e = eng(t, []);
      final built = sw.elapsedMilliseconds;
      sw.reset();
      final r = FinRange.monthOf('2026-02');
      final s1 = e.summarize(r);
      final first = sw.elapsedMilliseconds;
      sw.reset();
      for (var i = 0; i < 1000; i++) {
        e.summarize(r);
      }
      final cached = sw.elapsedMicroseconds;
      // ignore: avoid_print
      print('FINPERF n=50000 build_ms=$built summary_ms=$first cached_1000_us=$cached');
      expect(s1.payments, greaterThan(0));
      expect(built, lessThan(5000));
      expect(cached, lessThan(50000));
    }, tags: ['perf']);
  });

  group('تسديد دين مؤرشف', () {
    test('خارج المقبوضات، داخل التدفق النقدي، ويُنقص الرصيد السابق', () {
      final arch = hist('h2', 'income', 700, '2026-12-05T09:00:00Z')
        ..['archiveCycleId'] = '2026-11-01T00:00:00.000Z'
        ..['archiveSubject'] = 'p1';
      final e = eng([], [
        hist('h1', 'charge', 1000, '2026-11-10T09:00:00Z'),
        hist('h0', 'income', 200, '2026-12-06T09:00:00Z'),
        arch,
      ]);
      final s = e.summarize(FinRange(DateTime.utc(2026, 12, 1), DateTime.utc(2027, 1, 1)));
      expect(s.collected, 200);
      expect(s.payers, 1);
      expect(s.archivedDebtCollected, 700);
      expect(s.archivedDebtCount, 1);
      expect(s.netCashFlow, 900);
      expect(e.query(kinds: finCollectedKinds).length, 1);
      expect(e.query(kinds: {FinKind.archivedDebt}).single.uid, 'id:h2');
      // الرصيد قبل 2027: 1000 − 700 − 200
      expect(s.priorDebtCollected, 200);
    });
  });
}
