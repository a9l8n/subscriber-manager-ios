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
}
