import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/core/optical_signal.dart';
import 'package:wakeel_app/widgets/optical_radar.dart';

void main() {
  test('تصنيف الإشارة الضوئية وفق حدود محرك الذكاء', () {
    expect(OpticalSignal.classify(null), OpticalLevel.unknown);
    expect(OpticalSignal.classify(double.nan), OpticalLevel.unknown);
    expect(OpticalSignal.classify(-5), OpticalLevel.overload);
    expect(OpticalSignal.classify(-15), OpticalLevel.excellent);
    expect(OpticalSignal.classify(-22), OpticalLevel.good);
    expect(OpticalSignal.classify(-25.5), OpticalLevel.weak);
    expect(OpticalSignal.classify(-28), OpticalLevel.bad);
    expect(OpticalSignal.fraction(-100), 0);
    expect(OpticalSignal.fraction(0), 1);
  });

  for (final rx in <double?>[null, -12.4, -25.1, -30]) {
    testWidgets('OPTICAL RADAR يرسم بلا overflow بعرض ضيق (rx=$rx)',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 500);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Directionality(
            textDirection: TextDirection.rtl,
            child: Center(child: OpticalRadar(rxDbm: rx)),
          ),
        ),
      ));
      expect(tester.takeException(), isNull);
      expect(find.text('dBm'), findsOneWidget);
      expect(find.text(rx == null ? '—' : rx.toStringAsFixed(2)), findsOneWidget);
      expect(find.text(OpticalSignal.label(OpticalSignal.classify(rx))),
          findsOneWidget);
    });
  }
  _unifiedTests();
}

// ───────── المقيّم الموحد وفئات الجهاز وعمر القراءة ─────────
void _unifiedTests() {
  group('المقيّم الموحد حسب فئة الجهاز', () {
    test('نفس القراءة تُقيَّم حسب الفئة: −29 سيئة لـB+ وزينة لـC+', () {
      expect(OpticalSignal.classify(-29), OpticalLevel.bad);
      final c = OpticalSpec.forClass('C+', confirmed: true);
      expect(
          OpticalSignal.classify(-29,
              sensitivity: c.sensitivity, overload: c.overload),
          OpticalLevel.good);
    });
    test('جدول واحد: حدود OpticalSpec = حدود OnuSpec', () {
      expect(OpticalSpec.classB.sensitivity, -27);
      expect(OpticalSpec.classB.overload, -8);
      expect(OpticalSpec.classC.sensitivity, -32);
      expect(OpticalSpec.classC.overload, -12);
    });
    test('بلا فئة مؤكدة: التقييم مبدئي', () {
      final a = OpticalSignal.assess(-20);
      expect(a.preliminary, isTrue);
      final b = OpticalSignal.assess(-20,
          spec: OpticalSpec.forClass('B+', confirmed: true));
      expect(b.preliminary, isFalse);
      expect(OpticalSignal.assess(null).preliminary, isFalse,
          reason: 'لا قراءة = لا تقييم أصلاً');
    });
    test('القراءة المفقودة ليست صفراً ولا سيئة: غير معروفة بلون رمادي', () {
      final a = OpticalSignal.assess(null);
      expect(a.level, OpticalLevel.unknown);
      expect(OpticalSignal.label(a.level), 'ماكو قراءة');
      expect(OpticalSignal.colorValue(OpticalLevel.unknown), 0xFF8A8F98);
    });
    test('قراءة قديمة بعد المهلة المعتمدة', () {
      final now = DateTime(2026, 12, 2, 12);
      expect(
          OpticalSignal.assess(-20, at: now.subtract(const Duration(hours: 71)), now: now)
              .stale,
          isFalse);
      expect(
          OpticalSignal.assess(-20, at: now.subtract(const Duration(hours: 73)), now: now)
              .stale,
          isTrue);
    });
    test('ألوان كل مستوى مختلفة ودلالية', () {
      final cols = {
        for (final l in OpticalLevel.values) OpticalSignal.colorValue(l)
      };
      expect(cols.length, OpticalLevel.values.length);
    });
  });

  group('عمر القراءة بعربي سليم', () {
    final now = DateTime(2026, 12, 2, 12);
    String ago(Duration d) => OpticalSignal.ago(now.subtract(d), now: now);
    test('مفرد ومثنى وجمع', () {
      expect(ago(const Duration(seconds: 20)), 'هسه');
      expect(ago(const Duration(hours: 1)), 'قبل ساعة');
      expect(ago(const Duration(hours: 2)), 'قبل ساعتين');
      expect(ago(const Duration(hours: 7)), 'قبل 7 ساعات');
      expect(ago(const Duration(hours: 11)), 'قبل 11 ساعة');
      expect(ago(const Duration(minutes: 2)), 'قبل دقيقتين');
      expect(ago(const Duration(minutes: 5)), 'قبل 5 دقايق');
      expect(ago(const Duration(days: 3)), 'قبل 3 أيام');
      expect(ago(const Duration(days: 12)), 'قبل 12 يوم');
    });
  });

  for (final c in [
    (-12.4, 'normal'),
    (-31.0, 'weak'),
  ]) {
    testWidgets('الرادار: حالات التحديث والفشل والقراءة القديمة (${c.$2})',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 700);
      addTearDown(tester.view.reset);
      var taps = 0;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Directionality(
            textDirection: TextDirection.rtl,
            child: SingleChildScrollView(
              child: OpticalRadar(
                rxDbm: c.$1,
                readingAt: DateTime.now().subtract(const Duration(hours: 100)),
                onRefresh: () => taps++,
                failedRefresh: true,
              ),
            ),
          ),
        ),
      ));
      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('radar-stale')), findsOneWidget);
      expect(find.byKey(const ValueKey('radar-failed')), findsOneWidget);
      expect(find.byKey(const ValueKey('radar-prelim')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('radar-refresh')));
      expect(taps, 1);
    });
  }

  testWidgets('الرادار: بلا قراءة يعرض «ماكو قراءة» وليس صفراً', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
          body: Directionality(
              textDirection: TextDirection.rtl,
              child: Center(child: OpticalRadar(rxDbm: null)))),
    ));
    expect(find.text('ماكو قراءة'), findsOneWidget);
    expect(find.text('—'), findsOneWidget);
    expect(find.text('0.00'), findsNothing);
  });
}
