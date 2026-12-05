import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/screens/desktop/workspace_frame.dart';

void main() {
  testWidgets('desktop shortcuts preserve a visited section across resize',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(480, 560));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var selected = 0;
    var searchCount = 0;
    final builds = <int>{};
    await tester.pumpWidget(MaterialApp(
      home: Directionality(
        textDirection: TextDirection.rtl,
        child: StatefulBuilder(builder: (context, setState) {
          return WorkspaceFrame(
            sections: const ['مساحة العمل', 'المشتركون'],
            selected: selected,
            onSelect: (index) => setState(() => selected = index),
            sectionBuilder: (_, index) {
              builds.add(index);
              return index == 0
                  ? const TextField(key: ValueKey('draft'))
                  : const Text('Subscriber list');
            },
            office: 'المكتب',
            onSearch: () => searchCount++,
            onNotifications: () {},
            onToggleTheme: () {},
            onAdd: () {},
            status: const Text('الحالة'),
          );
        }),
      ),
    ));
    expect(builds, {0});
    await tester.enterText(find.byKey(const ValueKey('draft')), 'draft');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
    await tester.sendKeyEvent(LogicalKeyboardKey.digit2);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();

    expect(searchCount, 1);
    expect(find.text('Subscriber list'), findsOneWidget);
    await tester.binding.setSurfaceSize(const Size(1440, 900));
    await tester.tap(find.text('مساحة العمل'));
    await tester.pumpAndSettle();
    expect(find.text('draft'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
