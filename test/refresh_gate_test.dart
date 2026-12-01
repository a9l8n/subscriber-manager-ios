// دمج الطلبات، منع الردود القديمة، انتهاء الجلسة، وتأخير إعادة الجدولة — بلا شبكة ولا ساعة حقيقية.
//   flutter test test/refresh_gate_test.dart
import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/services/refresh_gate.dart';

class Fake {
  final gate = RefreshGate();
  int runs = 0;
  final List<bool> silents = [];
  final List<Completer<void>> pending = [];
  Future<void> impl(bool silent) {
    runs++;
    silents.add(silent);
    final c = Completer<void>();
    pending.add(c);
    return c.future;
  }

  void finish(int i) => pending[i].complete();
}

void main() {
  group('دمج الطلبات (منع التكرار)', () {
    test('عدة طلبات صامتة متزامنة = تنفيذ واحد', () {
      fakeAsync((a) {
        final f = Fake();
        var done = 0;
        for (var i = 0; i < 5; i++) {
          f.gate.run(f.impl, silent: true).then((_) => done++);
        }
        expect(f.runs, 1);
        f.finish(0);
        a.flushMicrotasks();
        expect(done, 5);
        expect(f.gate.inFlight, isFalse);
      });
    });

    test('طلب المستخدم أثناء جارٍ = تحديث واحد إضافي مهما تكرر', () {
      fakeAsync((a) {
        final f = Fake();
        f.gate.run(f.impl, silent: true);
        f.gate.run(f.impl); // بعد تجديد/تسديد
        f.gate.run(f.impl);
        f.gate.run(f.impl);
        expect(f.runs, 1);
        f.finish(0);
        a.flushMicrotasks();
        expect(f.runs, 2, reason: 'تحديث واحد فقط بعد الجاري');
        expect(f.silents[1], isFalse, reason: 'غير صامت: يراه المستخدم');
        f.finish(1);
        a.flushMicrotasks();
        expect(f.runs, 2);
      });
    });

    test('الطلب الصامت أثناء وجود طلب مؤجَّل لا يضيف شيئاً', () {
      fakeAsync((a) {
        final f = Fake();
        f.gate.run(f.impl);
        f.gate.run(f.impl);
        f.gate.run(f.impl, silent: true);
        f.finish(0);
        a.flushMicrotasks();
        f.finish(1);
        a.flushMicrotasks();
        expect(f.runs, 2);
      });
    });

    test('بعد الانتهاء طلب جديد ينفَّذ فوراً', () {
      fakeAsync((a) {
        final f = Fake();
        f.gate.run(f.impl);
        f.finish(0);
        a.flushMicrotasks();
        f.gate.run(f.impl);
        expect(f.runs, 2);
      });
    });
  });

  group('منع الردود القديمة', () {
    test('تسجيل الخروج أثناء الطلب يُبطل الرد القادم', () {
      fakeAsync((a) {
        final gate = RefreshGate();
        final store = <String>['حديث'];
        final reply = Completer<String>();
        gate.run((silent) async {
          final token = gate.epoch;
          final data = await reply.future;
          if (gate.isStale(token)) return; // نفس شرط AppState
          store.add(data);
        });
        gate.invalidate(); // logout / تبديل حساب
        reply.complete('قديم من الحساب السابق');
        a.flushMicrotasks();
        expect(store, ['حديث']);
      });
    });

    test('بدون إبطال الرد يُكتب', () {
      fakeAsync((a) {
        final gate = RefreshGate();
        final store = <String>[];
        final reply = Completer<String>();
        gate.run((silent) async {
          final token = gate.epoch;
          final data = await reply.future;
          if (gate.isStale(token)) return;
          store.add(data);
        });
        reply.complete('ok');
        a.flushMicrotasks();
        expect(store, ['ok']);
      });
    });

    test('جيل جديد لكل إبطال، والطلب اللاحق يأخذ الجيل الجديد', () {
      final gate = RefreshGate();
      final t0 = gate.epoch;
      gate.invalidate();
      expect(gate.isStale(t0), isTrue);
      expect(gate.isStale(gate.epoch), isFalse);
    });
  });

  group('انتهاء الجلسة وأخطاء التحديث', () {
    test('401 يظهر حتى بالتحديث الصامت', () {
      final f = classifyRefreshFailure(isApi: true, status: 401, silent: true);
      expect(f.error, refreshExpiredSessionMsg);
    });
    test('خطأ بوابة آخر صامت: بلا رسالة (لا إزعاج)', () {
      expect(classifyRefreshFailure(isApi: true, status: 500, silent: true).error,
          isNull);
    });
    test('خطأ بوابة غير صامت: رسالة اتصال', () {
      expect(
          classifyRefreshFailure(isApi: true, status: 500, silent: false).error,
          refreshGenericFailMsg);
    });
    test('401 غير صامت: رسالة الجلسة', () {
      expect(classifyRefreshFailure(isApi: true, status: 401, silent: false).error,
          refreshExpiredSessionMsg);
    });
    test('انقطاع شبكة (غير API): صامت بلا رسالة، وغير صامت برسالة', () {
      expect(classifyRefreshFailure(isApi: false, silent: true).error, isNull);
      expect(classifyRefreshFailure(isApi: false, silent: false).error,
          refreshGenericFailMsg);
    });
  });

  group('Debouncer (إعادة جدولة التنبيهات بعد تغيّر الديون)', () {
    test('تغييرات متتالية خلال 3 ثوانٍ = جدولة واحدة', () {
      fakeAsync((a) {
        var n = 0;
        final d = Debouncer(const Duration(seconds: 3));
        d.run(() => n++);
        a.elapse(const Duration(seconds: 2));
        d.run(() => n++);
        a.elapse(const Duration(seconds: 2));
        expect(n, 0, reason: 'التمديد يؤخّر التنفيذ');
        a.elapse(const Duration(seconds: 1));
        expect(n, 1);
      });
    });
    test('بعد التنفيذ تغيير جديد يجدول من جديد', () {
      fakeAsync((a) {
        var n = 0;
        final d = Debouncer(const Duration(seconds: 3));
        d.run(() => n++);
        a.elapse(const Duration(seconds: 3));
        d.run(() => n++);
        a.elapse(const Duration(seconds: 3));
        expect(n, 2);
      });
    });
    test('cancel يمنع التنفيذ', () {
      fakeAsync((a) {
        var n = 0;
        final d = Debouncer(const Duration(seconds: 3));
        d.run(() => n++);
        d.cancel();
        a.elapse(const Duration(seconds: 10));
        expect(n, 0);
        expect(d.pending, isFalse);
      });
    });
  });
}
