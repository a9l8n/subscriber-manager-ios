import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/widgets/smart_amount_field.dart';

void main() {
  test(
      'validates whole IQD across all supported scripts and rejects fractional IQD',
      () {
    const thousands = AmountUnit.thousands;
    for (final entry in {
      '35': 35000,
      '1360': 1360000,
      '2.5': 2500,
      '0.5': 500,
      '٣٥': 35000,
      '۳۵': 35000,
      '۲٫۵': 2500,
      '٠': 0,
      '1,360': 1360000,
    }.entries) {
      expect(SmartAmountController.parse(entry.key, thousands), entry.value);
    }
    for (final raw in ['', 'Infinity', 'NaN', '-2', '23,0', '0.0001', '2e3']) {
      expect(SmartAmountController.parse(raw, thousands), isNull, reason: raw);
    }
    expect(SmartAmountController.parse('2.5', AmountUnit.dinars), isNull);
  });

  test(
      'changing input unit preserves exact IQD and distinguishes blank from zero',
      () {
    final c = SmartAmountController(dinars: 35000);
    addTearDown(c.dispose);
    expect(c.text, '35');
    c.changeUnit(AmountUnit.dinars);
    expect(c.text, '35000');
    c.changeUnit(AmountUnit.thousands);
    expect(c.dinars, 35000);
    c.setDinars(0);
    expect(c.dinars, 0);
    c.clear();
    expect(c.dinars, isNull);
  });

  testWidgets(
      'paste asks which amount to use, and preview reflects the chosen IQD',
      (tester) async {
    final c = SmartAmountController();
    addTearDown(c.dispose);
    final messages = tester.binding.defaultBinaryMessenger;
    messages.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async =>
            call.method == 'Clipboard.getData' ? {'text': '35,000'} : null);
    addTearDown(
        () => messages.setMockMethodCallHandler(SystemChannels.platform, null));
    await tester.pumpWidget(
        MaterialApp(home: Scaffold(body: SmartAmountField(controller: c))));
    await tester.enterText(find.byType(TextField), '2.5');
    expect(c.dinars, 2500);
    await tester.pump();
    expect(find.text('2,500 د.ع'), findsOneWidget);
    await tester.tap(find.text('لصق'));
    await tester.pumpAndSettle();
    expect(c.dinars, 2500);
    await tester.tap(find.text('دينار كامل · 35,000 د.ع'));
    await tester.pumpAndSettle();
    expect(c.dinars, 35000);
    expect(c.text, '35');
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
