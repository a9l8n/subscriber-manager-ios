import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/widgets/service_control.dart';

void main() {
  Widget host(bool suspended, bool busy, VoidCallback f) => MaterialApp(
        home: Scaffold(
          body: Directionality(
            textDirection: TextDirection.rtl,
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: ServiceControl(suspended: suspended, busy: busy, onToggle: f),
            ),
          ),
        ),
      );

  testWidgets('شغّالة: زر قطع يعمل، ومقطوعة: زر رجّع يعمل، وأثناء التنفيذ معطّل',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 400);
    addTearDown(tester.view.reset);
    var taps = 0;
    await tester.pumpWidget(host(false, false, () => taps++));
    expect(find.text('الخدمة شغّالة'), findsOneWidget);
    await tester.tap(find.text('اقطع الخدمة'));
    expect(taps, 1);
    await tester.pumpWidget(host(true, false, () => taps++));
    expect(find.text('الخدمة مقطوعة'), findsOneWidget);
    await tester.tap(find.text('رجّع الخدمة'));
    expect(taps, 2);
    await tester.pumpWidget(host(true, true, () => taps++));
    await tester.tap(find.text('رجّع الخدمة'), warnIfMissed: false);
    expect(taps, 2, reason: 'معطّل أثناء التنفيذ');
    expect(tester.takeException(), isNull);
  });
}
