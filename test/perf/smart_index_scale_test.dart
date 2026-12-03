// قياس فعلي (بيانات وهمية) لبناء الفهرس الذكي وتحديث قراءة واحدة عند 155/500/1000/5000 مشترك.
// الأرقام تُطبع للتقرير؛ الاختبار يتحقق فقط من الصحة ومن أن تحديث صف واحد أرخص من البناء الكامل.
// لا يقيس FPS ولا يدّعيه: ذلك يحتاج جهازاً حقيقياً.
@Tags(['perf'])
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/services/app_state.dart';
import 'package:wakeel_app/services/smart/rx_sync.dart';
import 'package:wakeel_app/services/smart/signal_cache.dart';
import 'package:wakeel_app/services/smart/smart_index.dart';

Map<String, dynamic> _row(int i) => {
      'self': {'id': 'p$i'},
      'customer': {'id': 'c$i', 'displayValue': 'مشترك رقم $i'},
      'username': 'user$i',
      'expires': DateTime.now().add(Duration(days: i % 40 - 5)).toIso8601String(),
      'hasActiveSession': i % 3 != 0,
      'status': 'Active',
      'bundle': {'displayValue': 'Fiber 35'},
    };

void main() {
  for (final n in [155, 500, 1000, 5000]) {
    test('حجم $n: بناء الفهرس، تحديث صف، وتخطيط المزامنة', () {
      SignalCache.clearForTest();
      final s = AppState.i;
      s.localState = {
        'customers': [],
        'transactions': [],
        'closedPeriods': [],
        'settings': <String, dynamic>{},
      };
      s.subs = [for (var i = 0; i < n; i++) _row(i)];
      s.markDataChanged(); // يزيد revision فلا يُعاد فهرس الحجم السابق

      final sw = Stopwatch()..start();
      final idx = SmartIndex.of(s);
      final build = sw.elapsedMicroseconds;
      expect(idx.rows.length, n);

      SignalCache.record('user1', 'Up', -30, at: DateTime.now());
      sw
        ..reset()
        ..start();
      final patched = SmartIndex.applySignals(s, {'user1'});
      final patch = sw.elapsedMicroseconds;
      expect(patched, 1);

      sw
        ..reset()
        ..start();
      final plan = RxSyncPlanner.plan(
          [for (var i = 0; i < n; i++) RxCandidate('user$i')],
          visible: {for (var i = 0; i < 30; i++) 'user$i'});
      final planUs = sw.elapsedMicroseconds;
      expect(plan.length, n - 1 + (SignalCache.of('user1') == null ? 1 : 0));

      // ignore: avoid_print
      print('PERF n=$n build=${build / 1000}ms patchOneRow=${patch / 1000}ms '
          'plan=${planUs / 1000}ms');
      if (n >= 1000) {
        expect(patch, lessThan(build), reason: 'تحديث صف أرخص من بناء كل الصفوف');
      }
    });
  }
}
