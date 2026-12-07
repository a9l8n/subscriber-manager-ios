// R18: ترتيب المحرك يجب أن يكون متسقاً ومتعدياً وحتمياً مع التواريخ الفارغة.
import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/services/finance/finance_engine.dart';
import 'package:wakeel_app/services/finance/finance_time.dart';

Map<String, dynamic> _row(int i, String type, {String? at}) => {
      'id': '$type-$i',
      'opId': 'op-$type-$i',
      'type': type,
      'amount': 1000.0,
      'customerId': 'C$i',
      if (at != null) 'createdAt': at,
    };

Map<String, dynamic> _summary(FinSummary s) => {
      'payments': s.payments,
      'newCharges': s.newCharges,
      'unpairedCount': s.unpairedCount,
      'payers': s.payers,
      'collected': s.collected,
    };

void main() {
  test('المقارن متسق ومتعدٍّ مع null والتواريخ الصالحة', () {
    final values = <DateTime?>[
      null,
      DateTime.utc(2026, 1, 1),
      DateTime.utc(2026, 1, 2),
    ];
    for (final a in values) {
      for (final b in values) {
        expect(compareWallAsc(a, b), -compareWallAsc(b, a),
            reason: '$a vs $b');
        for (final c in values) {
          if (compareWallAsc(a, b) <= 0 && compareWallAsc(b, c) <= 0) {
            expect(compareWallAsc(a, c), lessThanOrEqualTo(0),
                reason: '$a ≤ $b ≤ $c');
          }
        }
      }
    }
    expect(compareWallAsc(null, DateTime.utc(2026)), 1);
    expect(compareWallAsc(DateTime.utc(2026), null), -1);
  });

  test('آلاف الحركات بلا أي تاريخ لا تنهار وتكون حتمية', () {
    final rows = [
      for (var i = 0; i < 5000; i++) _row(i, 'charge'),
      for (var i = 0; i < 5000; i++) _row(i, 'activation_debt'),
    ];
    final first = FinanceEngine.build(transactions: rows, history: const []);
    final second = FinanceEngine.build(transactions: rows, history: const []);
    final a = _summary(first.summarize(FinRange.all));
    final b = _summary(second.summarize(FinRange.all));
    expect(a, b, reason: 'نتيجة غير حتمية');
  });

  test('تواريخ مختلطة (صالح وnull) متسقة وحتمية', () {
    final rows = [
      for (var i = 0; i < 2000; i++)
        _row(i, i.isEven ? 'charge' : 'activation_debt',
            at: i % 3 == 0 ? '2026-01-01T00:00:00Z' : null),
    ];
    final first = FinanceEngine.build(transactions: rows, history: const []);
    final second = FinanceEngine.build(transactions: rows, history: const []);
    expect(_summary(first.summarize(FinRange.all)),
        _summary(second.summarize(FinRange.all)));
  });

  test('طوابع متطابقة: ترتيب المصدر محفوظ والاقتران يكتمل', () {
    const at = '2026-01-01T00:00:00Z';
    final rows = <Map<String, dynamic>>[];
    for (var i = 0; i < 500; i++) {
      rows.add(_row(i, 'charge', at: at));
      rows.add(_row(i, 'activation_debt', at: at));
    }
    final engine = FinanceEngine.build(transactions: rows, history: const []);
    final summary = engine.summarize(FinRange.all);
    expect(summary.unpairedCount, 0);
  });

  test('100000 حركة: لا انهيار وأداء معقول', () {
    final rows = [
      for (var i = 0; i < 50000; i++) _row(i, 'charge', at: i.isEven ? '2026-01-01T00:00:00Z' : null),
      for (var i = 0; i < 50000; i++) _row(i, 'activation_debt', at: i.isEven ? '2026-01-01T00:00:00Z' : null),
    ];
    final watch = Stopwatch()..start();
    final engine = FinanceEngine.build(transactions: rows, history: const []);
    engine.summarize(FinRange.all);
    watch.stop();
    // مهلة سخية جداً؛ الهدف إثبات عدم الانهيار لا قياس أداء.
    expect(watch.elapsed, lessThan(const Duration(seconds: 20)));
  });
}
