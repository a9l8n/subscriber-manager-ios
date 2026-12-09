// بعد إقفال الحساب: كل الشاشات المالية تفتح على الدورة الحالية بإجماليات صفرية،
// والدورات السابقة والأرشيف خيار صريح، والسجلات التاريخية لا تُحذف.
import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/screens/shell.dart';
import 'package:wakeel_app/services/finance/finance_engine.dart';
import 'package:wakeel_app/services/finance/finance_time.dart';

Map<String, dynamic> _tx(String id, String type, num amount, DateTime wall,
        {String category = ''}) =>
    {
      'id': id,
      'type': type,
      'amount': amount,
      'category': category,
      'customerId': 'c1',
      'createdAt': wall.toIso8601String().replaceAll('Z', ''),
      'date': wall.toIso8601String().substring(0, 10),
      'description': '',
    };

void main() {
  tearDown(() => FinRange.closedCycles = const []);

  final now = BaghdadTime.nowWall();
  final closeAt = now.subtract(const Duration(hours: 2));
  final before = closeAt.subtract(const Duration(hours: 1)); // قبل الإقفال، نفس اليوم غالباً
  final after = now.subtract(const Duration(minutes: 5));

  test('بعد الإقفال: الدورة/اليوم/الأسبوع/الشهر لا تضم عمليات ما قبله، والأرشيف يضمها',
      () {
    final txs = [
      _tx('e-old', 'expense', 7000, before, category: 'نقل'),
      _tx('f-old', 'expense', 22000, before, category: portalFundingCategory),
    ];
    FinRange.closedCycles = [FinRange(DateTime.utc(1970), closeAt)];

    for (final period in const ['الدورة', 'يومي', 'أسبوعي', 'شهري']) {
      for (final t in txs) {
        expect(inLocalPeriodForTest(t, period), isFalse,
            reason: '$period يجب ألا يضم ${t['id']} المقفولة');
      }
      final fin = FinanceEngine.build(transactions: txs, history: const [])
          .summarize(finRangeOfPeriodForTest(period));
      expect(fin.expenses, 0, reason: period);
      expect(fin.portalFunding, 0, reason: period);
    }

    // الأرشيف (الكل) ودورة محددة يعرضان القديم دون حذف.
    final archive = FinanceEngine.build(transactions: txs, history: const [])
        .summarize(finRangeOfPeriodForTest('الكل'));
    expect(archive.expenses, 7000);
    expect(archive.portalFunding, 22000);
    final closedId = FinRange.cycleId(FinRange.allCycles().first);
    final closed = FinanceEngine.build(transactions: txs, history: const [])
        .summarize(finRangeOfPeriodForTest('cycle:$closedId'));
    expect(closed.expenses, 7000);
    expect(closed.portalFunding, 22000);
  });

  test('عمليات الدورة الجديدة وحدها تُحسب، والدورة القديمة ثابتة', () {
    final txs = [
      _tx('e-old', 'expense', 7000, before, category: 'نقل'),
      _tx('e-new', 'expense', 1500, after, category: 'كهرباء'),
      _tx('f-new', 'expense', 5000, after, category: portalFundingCategory),
    ];
    FinRange.closedCycles = [FinRange(DateTime.utc(1970), closeAt)];
    final e = FinanceEngine.build(transactions: txs, history: const []);
    for (final period in const ['الدورة', 'يومي', 'شهري']) {
      final fin = e.summarize(finRangeOfPeriodForTest(period));
      expect(fin.expenses, 1500, reason: period);
      expect(fin.portalFunding, 5000, reason: period);
    }
    final closedId = FinRange.cycleId(FinRange.allCycles().first);
    expect(e.summarize(finRangeOfPeriodForTest('cycle:$closedId')).expenses, 7000);
    expect(e.summarize(finRangeOfPeriodForTest('الكل')).expenses, 8500);
  });

  test('قبل أي إقفال الدورة الحالية تضم كل السجل', () {
    final txs = [_tx('e1', 'expense', 7000, before, category: 'نقل')];
    final e = FinanceEngine.build(transactions: txs, history: const []);
    expect(e.summarize(finRangeOfPeriodForTest('الدورة')).expenses, 7000);
  });

  test('FinRange.inOpenCycle يقطع البداية فقط ولا يقلب الفترة', () {
    FinRange.closedCycles = [FinRange(DateTime.utc(1970), closeAt)];
    final today = FinRange.inOpenCycle(FinRange.today());
    expect(today.from.isBefore(closeAt), isFalse);
    expect(today.to.isBefore(today.from), isFalse);
    // فترة سابقة بالكامل للإقفال تصير فارغة لا سالبة.
    final old = FinRange.inOpenCycle(FinRange(DateTime.utc(2020), DateTime.utc(2020, 2)));
    expect(old.contains(DateTime.utc(2020, 1, 15)), isFalse);
  });
}
