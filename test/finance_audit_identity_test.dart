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

  group('دورة الحساب (14 ← 13، إقفال 9)', () {
    test('مفتاح الدورة وحدودها بتوقيت بغداد', () {
      DateTime w(int y, int m, int d, [int h = 12]) => DateTime.utc(y, m, d, h);
      expect(FinRange.cycleKeyOf(w(2026, 12, 2), startDay: 14), '2026-11');
      expect(FinRange.cycleKeyOf(w(2026, 12, 13, 23), startDay: 14), '2026-11');
      expect(FinRange.cycleKeyOf(w(2026, 12, 14, 0), startDay: 14), '2026-12');
      expect(FinRange.cycleKeyOf(w(2027, 1, 5), startDay: 14), '2026-12');
      final c = FinRange.cycleOf('2026-11', startDay: 14);
      expect(c.from, DateTime.utc(2026, 11, 14));
      expect(c.to, DateTime.utc(2026, 12, 14));
      expect(c.contains(DateTime.utc(2026, 12, 1, 20, 46)), isTrue);
      expect(c.contains(DateTime.utc(2026, 12, 14)), isFalse);
      expect(c.contains(DateTime.utc(2026, 11, 13, 23, 59)), isFalse);
    });
    test('مقبوضات الدورة تجمع عبر حد الشهر الميلادي (نوفمبر + أول ديسمبر)', () {
      final tx = [
        for (final d in ['2026-11-18T09:00:00Z', '2026-11-30T16:10:00Z', '2026-12-01T17:46:00Z', '2026-12-13T09:00:00Z'])
          _t(d, 'income', 35000, d, cid: d),
        _t('x', 'income', 35000, '2026-11-13T09:00:00Z', cid: 'prev'), // الدورة السابقة
        _t('y', 'income', 35000, '2026-12-14T09:00:00Z', cid: 'next'), // الدورة التالية
      ];
      final e = FinanceEngine.build(transactions: tx, history: const []);
      final s = e.summarize(FinRange.cycleOf('2026-11', startDay: 14));
      expect(s.collected, 4 * 35000);
      expect(s.payers, 4);
      expect(e.summarize(FinRange.monthOf('2026-12')).collected, 3 * 35000,
          reason: 'الشهر الميلادي يبقى كما هو');
    });
  });

  group('الدورة تنتهي لحظة إقفال الحساب وتبدأ الجديدة منها', () {
    tearDown(() => FinRange.closedCycles = const []);
    test('بلا إقفال: المفتوحة تبدأ بقاعدة 14؛ بعد إقفال: تبدأ من لحظته', () {
      FinRange.closedCycles = const [];
      final first = FinRange.allCycles(DateTime.utc(2026, 12, 2, 9)); // 2/12 بغداد ≈ 12:00
      expect(first.length, 1);
      expect(first.last.from, DateTime.utc(2026, 11, 14));
      final closedAt = DateTime.utc(2026, 12, 9, 10, 30);
      FinRange.closedCycles = [FinRange(DateTime.utc(2026, 11, 14), closedAt)];
      final all = FinRange.allCycles(DateTime.utc(2026, 12, 10));
      expect(all.length, 2);
      expect(all.last.from, closedAt);
      expect(FinRange.isOpenCycle(all.last), isTrue);
      expect(FinRange.isOpenCycle(all.first), isFalse);
    });
    test('عملية قبل لحظة الإقفال بدقيقة بالدورة المقفولة، وبعدها بدقيقة بالجديدة (لا تضيع ولا تتكرر)', () {
      final closedAt = DateTime.utc(2026, 12, 9, 10, 30);
      FinRange.closedCycles = [FinRange(DateTime.utc(2026, 11, 14), closedAt)];
      final tx = [
        _t('a', 'income', 35000, '2026-12-09T06:29:00Z', cid: 'a'), // 09:29 بغداد
        _t('b', 'income', 35000, '2026-12-09T07:31:00Z', cid: 'b'), // 10:31 بغداد
        _t('c', 'income', 35000, '2026-11-20T09:00:00Z', cid: 'c'),
      ];
      final e = FinanceEngine.build(transactions: tx, history: const []);
      final all = FinRange.allCycles(DateTime.utc(2026, 12, 10));
      expect(e.summarize(all.first).collected, 70000);
      expect(e.summarize(all.last).collected, 35000);
      expect(e.summarize(all.first).collected + e.summarize(all.last).collected, 105000);
    });
  });
}
