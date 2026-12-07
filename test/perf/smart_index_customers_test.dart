// بناء الفهرس الذكي مع عملاء محليين فعليين (واحد لكل مشترك) عند 1000/5000.
// كان الربط بالعميل مسحاً كاملاً مع نسخ عميق لكل استدعاء (تكلفة N×C)؛ الآن بحث بمفتاح.
// الاختبار يتحقق من صواب الديون بعد الربط ويطبع الزمن للتقرير؛ الحد واسع جداً (يكشف الانهيار فقط).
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

Map<String, dynamic> _cust(int i) => {
      'id': 'cust$i',
      'portalSubscriptionId': 'p$i',
      'username': 'user$i',
      'name': 'مشترك رقم $i',
      'openingDebt': 0,
      'debt': (i % 5) * 1000,
      'renewalDate': DateTime.now().add(const Duration(days: 10)).toIso8601String(),
    };

void main() {
  for (final n in [1000, 5000]) {
    test('حجم $n مع $n عميل محلي: ديون صحيحة وبناء بلا انهيار', () {
      SignalCache.clearForTest();
      final s = AppState.i;
      s.localState = {
        'customers': [for (var i = 0; i < n; i++) _cust(i)],
        'transactions': [],
        'closedPeriods': [],
        'settings': <String, dynamic>{
          'suspendedSubscriptionIds': ['p1', 'p2'],
        },
      };
      s.subs = [for (var i = 0; i < n; i++) _row(i)];
      s.markDataChanged();

      final sw = Stopwatch()..start();
      final idx = SmartIndex.of(s);
      final build = sw.elapsedMilliseconds;
      expect(idx.rows.length, n);
      for (final i in [0, 1, 2, 3, 4, n - 1]) {
        final d = (i % 5) * 1000;
        expect(idx.rows[i].sub.debt, d, reason: 'دين المشترك $i');
      }
      expect(idx.rows[1].sub.suspended, isTrue);
      expect(idx.rows[3].sub.suspended, isFalse);

      // ignore: avoid_print
      print('PERF-CUST n=$n customers=$n build=${build}ms');
      expect(build, lessThan(15000), reason: 'الربط بالعملاء لا يجوز أن يكون تربيعياً');
      expect(RxSyncPlanner.plan([RxCandidate('user0')], visible: {}).length, 1);
    });
  }
}
