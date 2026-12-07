// تحديث قراءة ضوئية لمشترك واحد يغيّر صفه فقط داخل الفهرس الحالي، بلا إعادة بناء كل المشتركين.
@Tags(['integration'])
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/services/app_state.dart';
import 'package:wakeel_app/services/smart/signal_cache.dart';
import 'package:wakeel_app/services/smart/smart_index.dart';

String _day(int offset) =>
    DateTime.now().add(Duration(days: offset)).toIso8601String();

Map<String, dynamic> _row(int i) => {
      'self': {'id': 'p$i'},
      'customer': {'id': 'c$i', 'displayValue': 'مشترك $i'},
      'username': 'user$i',
      'expires': _day(20),
      'hasActiveSession': true,
      'status': 'Active',
      'bundle': {'displayValue': 'Fiber 35'},
    };

void main() {
  setUp(SignalCache.clearForTest);

  test('applySignals يحدّث الصف المتأثر فقط ويبقي بقية الصفوف نفس الكائنات', () {
    final s = AppState.i;
    s.localState = {
      'customers': [],
      'transactions': [],
      'closedPeriods': [],
      'settings': <String, dynamic>{},
    };
    s.subs = [for (var i = 0; i < 200; i++) _row(i)];

    final before = SmartIndex.of(s);
    expect(before.rows.length, 200);
    expect(before.rows[5].rxDbm, isNull);

    SignalCache.record('user5', 'Up', -30, at: DateTime.now());
    final n = SmartIndex.applySignals(s, {'user5'});
    expect(n, 1);

    final after = SmartIndex.of(s);
    expect(identical(after, before), isFalse, reason: 'فهرس جديد بصفوف مصحَّحة');
    expect(after.key, before.key, reason: 'نفس المفتاح: لم يُعد البناء الكامل');
    expect(after.rows[5].rxDbm, -30);
    expect(after.rows[5].verdict.weakSignal, isTrue);
    for (var i = 0; i < 200; i++) {
      if (i == 5) continue;
      expect(identical(after.rows[i], before.rows[i]), isTrue,
          reason: 'الصف $i لم يتأثر ولا يُعاد بناؤه');
    }
  });

  test('اسم مستخدم غير موجود: لا تغيير', () {
    final s = AppState.i;
    final idx = SmartIndex.of(s);
    expect(SmartIndex.applySignals(s, {'nobody'}), 0);
    expect(identical(SmartIndex.of(s), idx), isTrue);
  });
}
