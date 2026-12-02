import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/core/optical_signal.dart';
import 'package:wakeel_app/services/smart/rx_sync.dart';
import 'package:wakeel_app/services/smart/signal_cache.dart';
import 'package:wakeel_app/widgets/rx_sync_strip.dart';

final _t0 = DateTime(2026, 12, 2, 8);
DateTime _at(int min) => _t0.add(Duration(minutes: min));

void main() {
  setUp(SignalCache.clearForTest);

  group('تصنيف عمر القراءة (منفصل عن جدول المزامنة)', () {
    final now = _t0;
    ReadingAge age(Duration d) => OpticalSignal.ageOf(now.subtract(d), now: now);
    test('الحدود بالضبط', () {
      expect(age(const Duration(minutes: 59)), ReadingAge.fresh);
      expect(age(const Duration(minutes: 60)), ReadingAge.saved);
      expect(age(const Duration(hours: 23, minutes: 59)), ReadingAge.saved);
      expect(age(const Duration(hours: 24)), ReadingAge.old);
      expect(age(const Duration(hours: 71, minutes: 59)), ReadingAge.old);
      expect(age(const Duration(hours: 72)), ReadingAge.needsRefresh);
      expect(OpticalSignal.ageOf(null, now: now), ReadingAge.none);
    });
    test('التسميات', () {
      expect(OpticalSignal.ageLabel(ReadingAge.fresh), 'قراءة حديثة');
      expect(OpticalSignal.ageLabel(ReadingAge.saved), 'قراءة محفوظة');
      expect(OpticalSignal.ageLabel(ReadingAge.old), 'قراءة قديمة');
      expect(OpticalSignal.ageLabel(ReadingAge.needsRefresh), 'تحتاج تحديث');
      expect(OpticalSignal.ageLabel(ReadingAge.none), 'ماكو قراءة');
    });
    test('وقت القراءة الفعلي هو المعروض لا وقت التحميل من الكاش', () {
      SignalCache.record('u1', 'Up', -20, at: _at(0));
      final reloaded = SignalCache.export();
      SignalCache.load(reloaded);
      expect(SignalCache.of('u1')!.at, _at(0));
    });
  });

  group('سلامة الكاش', () {
    test('فشل/null/صفر لا يستبدل قراءة صالحة', () {
      SignalCache.record('u', 'Up', -20, at: _at(0));
      expect(SignalCache.record('u', '', null, at: _at(5)),
          RecordResult.ignoredInvalid);
      expect(SignalCache.record('u', 'Up', 0, at: _at(6)),
          RecordResult.statusOnly);
      expect(SignalCache.of('u')!.rxDbm, -20);
      expect(SignalCache.of('u')!.at, _at(0));
    });
    test('الـONT غير متصل (Down بلا RX) يحدّث الحالة فقط ويبقي آخر RX', () {
      SignalCache.record('u', 'Up', -20, at: _at(0));
      final r = SignalCache.record('u', 'Down', null, at: _at(10));
      expect(r, RecordResult.statusOnly);
      final c = SignalCache.of('u')!;
      expect(c.status, 'Down');
      expect(c.rxDbm, -20);
      expect(c.at, _at(0), reason: 'وقت RX لا يتجدد بدون قراءة RX');
      expect(c.statusAt, _at(10));
    });
    test('بدون قراءة سابقة: فشل الجلب لا يُنشئ سجلاً', () {
      expect(SignalCache.record('x', '', null, at: _at(0)),
          RecordResult.ignoredInvalid);
      expect(SignalCache.of('x'), isNull);
    });
    test('الردود بترتيب مختلف: الأقدم لا يستبدل الأحدث', () {
      SignalCache.record('u', 'Up', -20, at: _at(30));
      expect(SignalCache.record('u', 'Up', -31, at: _at(10)),
          RecordResult.ignoredOlder);
      expect(SignalCache.of('u')!.rxDbm, -20);
    });
    test('تبديل الجهاز يلغي قراءات الجهاز السابق', () {
      SignalCache.record('u', 'Up', -20, at: _at(0), deviceKey: 's:a');
      SignalCache.record('u', 'Up', -21, at: _at(40), deviceKey: 's:a');
      SignalCache.record('u', 'Up', -29, at: _at(50), deviceKey: 's:b');
      final c = SignalCache.of('u')!;
      expect(c.rxDbm, -29);
      expect(c.history.length, 1);
      expect(c.deviceKey, 's:b');
    });
    test('المصدر والمعرّف يُحفظان ويرجعان بعد التحميل', () {
      SignalCache.record('U', 'Up', -22,
          at: _at(0), source: 'sync', subId: '77', deviceKey: 'm:aa');
      SignalCache.load(SignalCache.export());
      final c = SignalCache.of('u')!;
      expect([c.source, c.subId, c.deviceKey], ['sync', '77', 'm:aa']);
      expect(c.history.single.rx, -22);
    });
    test('صيغة قديمة (بلا تاريخ) تُحمَّل بسلام', () {
      SignalCache.load({
        'old': {'rx': -19.5, 'st': 'Up', 'at': _at(0).toIso8601String()}
      });
      final c = SignalCache.of('old')!;
      expect(c.rxDbm, -19.5);
      expect(c.history.length, 1);
    });
    test('نفس القيمة خلال دقائق لا تملأ التاريخ', () {
      SignalCache.record('u', 'Up', -26, at: _at(0));
      SignalCache.record('u', 'Up', -26, at: _at(5));
      expect(SignalCache.of('u')!.history.length, 1);
      expect(SignalCache.of('u')!.at, _at(5));
    });
    test('التاريخ محدود', () {
      for (var i = 0; i < 20; i++) {
        SignalCache.record('u', 'Up', -20 - (i % 2) * 0.3, at: _at(i * 30));
      }
      expect(SignalCache.of('u')!.history.length, SignalCache.maxHistory);
    });
  });

  group('اكتشاف تدهور وتحسن الإشارة', () {
    late List<TrendEvent> events;
    setUp(() {
      events = [];
      SignalCache.onTrend = events.add;
    });
    void feed(List<double> v, {int start = 0}) {
      for (var i = 0; i < v.length; i++) {
        SignalCache.record('u', 'Up', v[i], at: _at((start + i) * 30));
      }
    }

    test('−21 مستقرة ثم −26: تدهور مؤكد حتى بدون تجاوز الحد الحرج', () {
      feed([-21, -21.2, -20.9, -26, -26.3]);
      expect(events.length, 1);
      expect(events.single.kind, TrendEventKind.degraded);
      expect(events.single.baseline, closeTo(-21, 0.2));
      expect(OpticalSignal.classify(-26.3), isNot(OpticalLevel.bad));
    });
    test('عينة شاذة واحدة لا تكفي', () {
      feed([-21, -21.2, -20.9, -30, -21.1]);
      expect(events, isEmpty);
      expect(SignalCache.of('u')!.trend, TrendState.stable);
    });
    test('أقل من 3 قراءات: لا حكم', () {
      feed([-21, -27]);
      expect(events, isEmpty);
    });
    test('لا تكرار للإشعار لنفس المشكلة', () {
      feed([-21, -21.2, -20.9, -26, -26.3, -26.5, -27, -26.1]);
      expect(events.length, 1);
    });
    test('Hysteresis: منطقة بين الحدّين لا تبدّل الحالة', () {
      feed([-21, -21.2, -20.9, -26, -26.3]);
      feed([-23, -22.9, -22.8, -23.1], start: 5);
      expect(events.length, 1, reason: 'ما زالت متدهورة؛ لا تحسّن مؤكد');
      expect(SignalCache.of('u')!.trend, TrendState.degraded);
    });
    test('تحسن مؤكد بقراءتين قريبتين من خط الأساس', () {
      feed([-21, -21.2, -20.9, -26, -26.3]);
      feed([-21.8, -21.5], start: 5);
      expect(events.map((e) => e.kind),
          [TrendEventKind.degraded, TrendEventKind.recovered]);
      expect(SignalCache.of('u')!.trend, TrendState.stable);
    });
    test('الحالة تُحفظ وتُسترجع (لا إشعار مكرر بعد إعادة التشغيل)', () {
      feed([-21, -21.2, -20.9, -26, -26.3]);
      SignalCache.load(SignalCache.export());
      SignalCache.onTrend = events.add;
      feed([-26.4, -26.6], start: 5);
      expect(events.length, 1);
    });
    test('تبديل الجهاز يصفّر الاتجاه', () {
      final v = [-21.0, -21.2, -20.9, -26.0, -26.3];
      for (var i = 0; i < v.length; i++) {
        SignalCache.record('u', 'Up', v[i], at: _at(i * 30), deviceKey: 's:old');
      }
      expect(SignalCache.of('u')!.trend, TrendState.degraded);
      SignalCache.record('u', 'Up', -22, at: _at(400), deviceKey: 's:new');
      expect(SignalCache.of('u')!.trend, TrendState.stable);
    });
    test('الرسالة لا تدّعي مكان العطل', () {
      // الحدث يحمل أرقاماً فقط؛ نص الإشعار في AppState لا يذكر موقعاً
      feed([-21, -21.2, -20.9, -26, -26.3]);
      expect(events.single.deltaDb, lessThan(-3));
    });
  });

  group('تخطيط الأولوية', () {
    final now = _t0;
    SignalReading rd(double rx, Duration age) =>
        SignalReading(rx, 'Up', now.subtract(age), history: [
          RxPoint(rx, now.subtract(age))
        ]);
    test('الترتيب: ظاهر › ضعيف › بلا قراءة › قديم › بقية', () {
      final map = <String, SignalReading>{
        'weak': rd(-26, const Duration(hours: 2)),
        'old': rd(-20, const Duration(hours: 30)),
        'rest': rd(-20, const Duration(hours: 7)),
        'okfresh': rd(-20, const Duration(hours: 2)),
        'visfresh': rd(-20, const Duration(minutes: 30)),
      };
      final cands = [
        for (final u in ['rest', 'old', 'none', 'weak', 'vis', 'okfresh', 'visfresh'])
          RxCandidate(u)
      ];
      final plan = RxSyncPlanner.plan(cands,
          visible: {'vis', 'visfresh'},
          now: now,
          lookup: (u) => map[u]);
      expect(plan.map((t) => t.username),
          ['vis', 'weak', 'none', 'old', 'rest']);
      expect(plan.map((t) => t.tier), [1, 2, 3, 4, 5]);
    });
    test('الظاهر الضعيف يأخذ أولوية الظاهر', () {
      final plan = RxSyncPlanner.plan([RxCandidate('a'), RxCandidate('b')],
          visible: {'b'},
          now: now,
          lookup: (u) => u == 'b' ? rd(-27, const Duration(hours: 3)) : null);
      expect(plan.first.username, 'b');
      expect(plan.first.tier, 1);
    });
    test('البقية محدودة بجولة واحدة وتبدأ بالأقدم', () {
      final map = {
        for (var i = 0; i < 100; i++)
          'u$i': rd(-20, Duration(hours: 7, minutes: i))
      };
      final plan = RxSyncPlanner.plan(
          [for (var i = 0; i < 100; i++) RxCandidate('u$i')],
          now: now, lookup: (u) => map[u]);
      expect(plan.length, RxSyncPlanner.maxRestPerRun);
      expect(plan.first.username, 'u99');
    });
    for (final n in [155, 500, 1000, 5000]) {
      test('حجم $n مشترك (بيانات وهمية): كلهم بلا قراءة يدخلون بالترتيب', () {
        final plan = RxSyncPlanner.plan(
            [for (var i = 0; i < n; i++) RxCandidate('user$i')],
            visible: {for (var i = 0; i < 20; i++) 'user$i'},
            now: now,
            lookup: (_) => null);
        expect(plan.length, n);
        expect(plan.take(20).every((t) => t.tier == 1), isTrue);
        expect(plan.skip(20).every((t) => t.tier == 3), isTrue);
      });
    }
  });

  group('طابور المزامنة', () {
    List<RxTarget> targets(int n) =>
        [for (var i = 0; i < n; i++) RxTarget('u$i', 3)];

    ({RxSyncQueue q, List<Duration> sleeps, DateTime Function() now}) make(
      Future<bool> Function(RxTarget) fetch, {
      int parallel = 3,
      bool Function()? pause,
      int abortAfter = 6,
    }) {
      var t = _t0;
      final sleeps = <Duration>[];
      final q = RxSyncQueue(
        fetch: fetch,
        maxParallel: parallel,
        abortAfterFailures: abortAfter,
        shouldPause: pause,
        sleep: (d) async {
          sleeps.add(d);
          t = t.add(d);
        },
        clock: () => t,
      );
      return (q: q, sleeps: sleeps, now: () => t);
    }

    for (final n in [155, 500, 1000, 5000]) {
      test('$n هدف: ينتهي، والتوازي لا يتجاوز الحد، والتقدم كامل', () async {
        var inflight = 0, maxIn = 0;
        final m = make((t) async {
          inflight++;
          if (inflight > maxIn) maxIn = inflight;
          await Future<void>.delayed(Duration.zero);
          inflight--;
          return true;
        });
        final r = await m.q.run(targets(n));
        expect(r.phase, RxSyncPhase.done);
        expect(r.done, n);
        expect(r.failed, 0);
        expect(maxIn, lessThanOrEqualTo(3));
        expect(maxIn, greaterThan(1));
        expect(r.message, 'اكتمل تحديث الباور');
      });
    }

    test('تحديد المعدل: فاصل بين الطلبات', () async {
      final m = make((t) async => true);
      await m.q.run(targets(10));
      final waited = m.sleeps.fold<Duration>(Duration.zero, (a, b) => a + b);
      expect(waited, greaterThanOrEqualTo(const Duration(milliseconds: 250 * 9)));
    });

    test('تراجع تدريجي عند الفشل ثم عودة للمعدل الطبيعي بعد النجاح', () async {
      var calls = 0;
      final m = make((t) async => ++calls > 3, parallel: 1);
      await m.q.run(targets(8));
      expect(m.sleeps, contains(const Duration(seconds: 2)));
      expect(m.sleeps, contains(const Duration(seconds: 4)));
      expect(m.sleeps.any((d) => d >= const Duration(seconds: 8)), isTrue);
      expect(m.sleeps.last, lessThanOrEqualTo(const Duration(seconds: 30)));
    });

    test('انقطاع الإنترنت: يتوقف بعد إخفاقات متتالية ويعلن التحديث جزئياً', () async {
      var calls = 0;
      final m = make((t) async {
        calls++;
        return false;
      }, parallel: 1);
      final r = await m.q.run(targets(50));
      expect(calls, 6);
      expect(r.phase, RxSyncPhase.partial);
      expect(r.aborted, isTrue);
      expect(r.message, contains('جزئي'));
      expect(r.message, isNot(contains('اكتمل')));
    });

    test('فشل بعض الطلبات: جزئي وليس مكتملاً', () async {
      final m = make((t) async => t.username != 'u3');
      final r = await m.q.run(targets(10));
      expect(r.phase, RxSyncPhase.partial);
      expect(r.failed, 1);
      expect(r.message, 'تحديث جزئي للباور — 9 من 10، فشل 1');
    });

    test('استثناء من الجلب يُعدّ فشلاً ولا يكسر الجولة', () async {
      final m = make((t) async {
        if (t.username == 'u1') throw StateError('x');
        return true;
      });
      final r = await m.q.run(targets(4));
      expect(r.done, 4);
      expect(r.failed, 1);
    });

    test('الإلغاء يوقف الجولة ولا يدّعي اكتمالاً', () async {
      final gate = Completer<void>();
      var calls = 0;
      late RxSyncQueue q;
      final m = make((t) async {
        calls++;
        if (calls == 2) q.cancel();
        await gate.future;
        return true;
      }, parallel: 2);
      q = m.q;
      final f = q.run(targets(100));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      gate.complete();
      final r = await f;
      expect(r.phase, RxSyncPhase.cancelled);
      expect(calls, lessThan(100));
      expect(r.message, isNull);
    });

    test('استئناف جولة جديدة بعد الإلغاء', () async {
      final m = make((t) async => true);
      m.q.cancel();
      final r = await m.q.run(targets(5));
      expect(r.phase, RxSyncPhase.done);
    });

    test('منع تداخل الجولات: استدعاء ثانٍ يعيد نفس الجولة', () async {
      var calls = 0;
      final m = make((t) async {
        calls++;
        return true;
      });
      final a = m.q.run(targets(5));
      final b = m.q.run(targets(5));
      expect(identical(a, b), isTrue);
      await a;
      expect(calls, 5);
    });

    test('توقف المزامنة أثناء فحص السرعة ثم استئنافها', () async {
      var speedTest = true;
      var violations = 0;
      final fetched = <int>[];
      var polls = 0;
      var t = _t0;
      final q = RxSyncQueue(
        fetch: (x) async {
          if (speedTest) violations++;
          fetched.add(1);
          return true;
        },
        shouldPause: () => speedTest,
        sleep: (d) async {
          t = t.add(d);
          if (++polls == 5) speedTest = false;
        },
        clock: () => t,
      );
      final states = <RxSyncPhase>[];
      q.progress.addListener(() => states.add(q.progress.value.phase));
      final r = await q.run(targets(6));
      expect(violations, 0, reason: 'ممنوع أي طلب أثناء فحص السرعة');
      expect(states, contains(RxSyncPhase.paused));
      expect(r.phase, RxSyncPhase.done);
      expect(fetched.length, 6);
    });

    test('الردود بترتيب مختلف: الأحدث يبقى بالكاش', () async {
      final c = <String, Completer<double>>{
        'a': Completer<double>(),
        'b': Completer<double>(),
      };
      final started = <String, DateTime>{};
      var clock = _t0;
      final m = make((t) async {
        started[t.username] = clock;
        clock = clock.add(const Duration(minutes: 1));
        final rx = await c[t.username]!.future;
        SignalCache.record('same', 'Up', rx, at: started[t.username]);
        return true;
      }, parallel: 2);
      final f = m.q.run([const RxTarget('a', 3), const RxTarget('b', 3)]);
      await Future<void>.delayed(const Duration(milliseconds: 5));
      c['b']!.complete(-20); // الأحدث يصل أولاً
      await Future<void>.delayed(const Duration(milliseconds: 5));
      c['a']!.complete(-31); // الأقدم يصل متأخراً
      await f;
      expect(SignalCache.of('same')!.rxDbm, -20);
    });
  });

  group('مؤشر التقدم', () {
    Future<void> pump(WidgetTester tester, RxSyncQueue q) =>
        tester.pumpWidget(MaterialApp(
          home: Directionality(
              textDirection: TextDirection.rtl,
              child: Scaffold(
                  body: RxSyncStrip(
                      queue: q, hideAfter: const Duration(milliseconds: 100)))),
        ));
    RxSyncQueue q0() => RxSyncQueue(fetch: (_) async => true);

    testWidgets('يعرض التقدم ثم يختفي بعد الاكتمال', (tester) async {
      final q = q0();
      await pump(tester, q);
      expect(find.byKey(const ValueKey('rx-sync-strip')), findsNothing);
      q.progress.value = const RxSyncProgress(RxSyncPhase.running, 154, 85, 0);
      await tester.pump();
      expect(find.text('دا نحدّث الباور — 85 من 154'), findsOneWidget);
      q.progress.value = const RxSyncProgress(RxSyncPhase.done, 154, 154, 0);
      await tester.pump();
      expect(find.text('اكتمل تحديث الباور'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byKey(const ValueKey('rx-sync-strip')), findsNothing);
    });

    testWidgets('الجزئي يبقى ولا يقول اكتمل', (tester) async {
      final q = q0();
      await pump(tester, q);
      q.progress.value = const RxSyncProgress(RxSyncPhase.partial, 154, 100, 3);
      await tester.pump(const Duration(seconds: 2));
      expect(find.textContaining('تحديث جزئي'), findsOneWidget);
      expect(find.textContaining('اكتمل'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('rx-sync-strip')));
      await tester.pump();
      expect(find.byKey(const ValueKey('rx-sync-strip')), findsNothing);
    });
  });

  test('مفتاح الجهاز: serial ثم MAC، وفارغ عند عدم التوفر', () {
    expect(rxDeviceKey({'ontSerial': 'ABC', 'macAddress': 'aa'}), 's:abc');
    expect(rxDeviceKey({'macAddress': 'AA:BB'}), 'm:aa:bb');
    expect(rxDeviceKey({'ontSerial': {'displayValue': 'X1'}}), 's:x1');
    expect(rxDeviceKey({'ontSerial': '-'}), '');
    expect(rxDeviceKey(null), '');
  });
}
