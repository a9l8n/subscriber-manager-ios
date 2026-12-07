import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/services/finance/finance_values.dart';

void main() {
  testWidgets('shared PageStorage key reproduces the legacy double/bool cast',
      (tester) async {
    final bucket = PageStorageBucket();
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: PageStorage(
      bucket: bucket,
      child: KeyedSubtree(
        key: const PageStorageKey('legacy-finance'),
        child: Builder(builder: (context) {
          bucket.writeState(context, 220.0);
          return const ExpansionTile(title: Text('legacy'));
        }),
      ),
    ))));
    expect(tester.takeException().toString(), contains("type 'double'"));
    await tester.pumpWidget(const SizedBox());
  });

  test('legacy numeric flags preserve false and reject unknown values', () {
    expect([true, 1, 1.0].map(readFinanceFlag), everyElement(true));
    expect([false, 0, 0.0].map(readFinanceFlag), everyElement(false));
    expect([null, 2.0, .5, 'false'].map(readFinanceFlag), everyElement(isNull));
  });
  test('measurements require finite whole dinars without rounding', () {
    expect(readWholeDinars('1250'), 1250);
    expect(readWholeDinars(0.0), 0);
    expect(readWholeDinars(12.5), isNull);
    expect(readWholeDinars(true), isNull);
    expect(readWholeDinars(double.nan), isNull);
  });
}
