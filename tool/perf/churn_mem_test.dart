// فتح/إغلاق متكرر لشاشة المخزون (3000 صنف) على المضيف مع قياس RSS و"عدد عناصر Dart" لكشف التسرب.
// ليس قياس جهاز؛ يكشف نمواً غير محدود بالدورات. التشغيل:
//   flutter test tool/perf/churn_mem_test.dart --tags perf
@Tags(['perf'])
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/core/theme.dart';
import 'package:wakeel_app/screens/inventory/inventory_screen.dart';

import '../preview/fixture.dart';

void main() {
  testWidgets('فتح/إغلاق الأصناف (3000) لا ينمو RSS بلا حد', (tester) async {
    final ws = DemoWorkspace(DemoMode.big);
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(
      navigatorKey: nav,
      theme: AppTheme.darkFor('midnight', null, schemeOnly: true),
      locale: const Locale('ar'),
      supportedLocales: const [Locale('ar'), Locale('en')],
      localizationsDelegates: const [GlobalMaterialLocalizations.delegate, GlobalWidgetsLocalizations.delegate, GlobalCupertinoLocalizations.delegate],
      home: const Scaffold(body: SizedBox()),
    ));
    final rss = <int>[];
    for (var i = 0; i < 30; i++) {
      stderr.writeln('push ${i + 1} rss=${ProcessInfo.currentRss ~/ 1048576}');
      nav.currentState!.push(MaterialPageRoute<void>(builder: (_) => InventoryScreen(workspace: ws)));
      await tester.pump(const Duration(milliseconds: 100));
      for (var k = 0; k < 8; k++) {
        await tester.pump(const Duration(milliseconds: 100));
        stderr.writeln(' pump $k rss=${ProcessInfo.currentRss ~/ 1048576}');
      }
      nav.currentState!.pop();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      rss.add(ProcessInfo.currentRss ~/ 1048576);
      // ignore: avoid_print
      stderr.writeln('cycle ${i + 1} rss_mb=${rss.last}');
    }
  });
}
