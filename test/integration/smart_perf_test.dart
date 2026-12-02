// قياسات أداء فعلية لمحرك الذكاء وصفحة المشتركين عند 155/500/1000/3000/5000 مشترك.
// الأرقام تُطبع في سجل الفحص (SMARTPERF ...). هذه أزمنة بناء/تخطيط داخل بيئة الاختبار،
// وليست معدل إطارات (FPS) على جهاز حقيقي. الحدود المفروضة واسعة جداً (حماية من التراجع الكبير فقط).
@Tags(['integration'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:wakeel_app/screens/subscribers_screen.dart';
import 'package:wakeel_app/services/app_state.dart';
import 'package:wakeel_app/services/ftth_api.dart';
import 'package:wakeel_app/services/smart/smart_index.dart';
import 'package:wakeel_app/services/smart/smart_query.dart';

int _n = 0;
final List<String> _results = [];

Future<String> _seed() async {
  final name = 'perf_${DateTime.now().microsecondsSinceEpoch}_${_n++}.db';
  final path = '${await getDatabasesPath()}/$name';
  final db = await openDatabase(path, version: 1);
  await db.execute(
      'CREATE TABLE IF NOT EXISTS app_state (id TEXT PRIMARY KEY, json TEXT NOT NULL, updated_at TEXT NOT NULL)');
  await db.insert('app_state', {
    'id': 'app',
    'json': jsonEncode({
      'customers': [],
      'transactions': [],
      'closedPeriods': [],
      'settings': <String, dynamic>{},
    }),
    'updated_at': DateTime.now().toUtc().toIso8601String(),
  });
  await db.close();
  return name;
}

const _first = ['محمد', 'علي', 'أحمد', 'حسين', 'سيف', 'زينب', 'فاطمة', 'كرار'];
const _last = ['الحسيني', 'البغدادي', 'الجبوري', 'العبيدي', 'الساعدي', 'التميمي'];

List<Map<String, dynamic>> _rows(int n) => [
      for (var i = 0; i < n; i++)
        {
          'self': {'id': 'p$i'},
          'customer': {
            'id': 'c$i',
            'displayValue':
                '${_first[i % _first.length]} ${_last[(i ~/ 7) % _last.length]} $i'
          },
          'username': 'user$i',
          'expires': DateTime.now()
              .add(Duration(days: (i % 60) - 8))
              .toIso8601String(),
          'hasActiveSession': i % 3 != 0,
          'status': (i % 60) - 8 < 0 ? 'Expired' : 'Active',
          'bundle': {'displayValue': 'Fiber 35'},
        }
    ];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await initializeDateFormatting('en');
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  // ملخص موحّد لكل الأحجام (155..5000) في آخر السجل + ملف ضمن quality_reports.
  tearDownAll(() {
    final body = _results.join('\n');
    // ignore: avoid_print
    print('SMARTPERF-SUMMARY BEGIN\n$body\nSMARTPERF-SUMMARY END');
    try {
      final base = Platform.environment['REPORT_DIR'] ??
          '${Platform.environment['CM_BUILD_DIR'] ?? Directory.current.path}/quality_reports';
      Directory(base).createSync(recursive: true);
      File('$base/smartperf.txt').writeAsStringSync('$body\n');
    } catch (_) {}
  });

  Future<AppState> open(WidgetTester tester, int n) async {
    late AppState s;
    await tester.runAsync(() async {
      s = AppState.forTest(
          api: FtthApi(
              client: MockClient((r) async => http.Response('{}', 404))),
          dbName: await _seed());
      s.notifier = (id, t, b, {String payload = ''}) async {};
      await s.loadLocal();
    });
    s.subs = _rows(n);
    return s;
  }

  for (final n in const [155, 500, 1000, 3000, 5000]) {
    testWidgets('أداء المحرك والقائمة عند $n مشترك', (tester) async {
      final s = await open(tester, n);

      final sw = Stopwatch()..start();
      final idx = SmartIndex.of(s);
      final buildMs = sw.elapsedMicroseconds / 1000;
      expect(idx.rows, hasLength(n));

      sw.reset();
      for (var i = 0; i < 100; i++) {
        SmartIndex.of(s);
      }
      final cachedUs = sw.elapsedMicroseconds / 100;

      // إعادة بناء بعد تغيّر الحالة (نفس الصفوف): تستفيد من كاش التطبيع
      await tester.runAsync(() => s.setSetting('perfTick', n));
      sw.reset();
      SmartIndex.of(s);
      final rebuildMs = sw.elapsedMicroseconds / 1000;

      sw.reset();
      final counts = idx.counts();
      final countsMs = sw.elapsedMicroseconds / 1000;
      expect(counts.total, n);

      sw.reset();
      final q = SmartQuery.parse('المنتهين المتصلين');
      var hits = 0;
      for (final r in idx.rows) {
        if (r.haystack.contains('محمد')) hits++;
      }
      final searchMs = sw.elapsedMicroseconds / 1000;
      expect(q, isNotNull);
      expect(hits, greaterThan(0));

      tester.view.devicePixelRatio = 3;
      tester.view.physicalSize = const Size(430, 932) * 3;
      addTearDown(tester.view.reset);
      sw.reset();
      await tester.pumpWidget(MaterialApp(
        builder: (c, child) =>
            Directionality(textDirection: TextDirection.rtl, child: child!),
        home: Scaffold(body: SubscribersScreen(state: s)),
      ));
      await tester.pump();
      final firstFrameMs = sw.elapsedMicroseconds / 1000;
      final built = find.byType(Dismissible).evaluate().length;

      // تمرير فعلي: 6 سحبات طويلة، نقيس متوسط زمن الإطار في بيئة الاختبار
      sw.reset();
      var frames = 0;
      for (var i = 0; i < 6; i++) {
        await tester.drag(find.byType(Scrollable).first, const Offset(0, -900));
        await tester.pump(const Duration(milliseconds: 16));
        frames++;
      }
      final scrollMsPerStep = sw.elapsedMicroseconds / 1000 / frames;
      final builtAfter = find.byType(Dismissible).evaluate().length;
      expect(tester.takeException(), isNull);

      final line = 'SMARTPERF n=$n index_build_ms=${buildMs.toStringAsFixed(1)} '
          'index_rebuild_warm_ms=${rebuildMs.toStringAsFixed(1)} '
          'index_cached_us=${cachedUs.toStringAsFixed(1)} '
          'counts_ms=${countsMs.toStringAsFixed(2)} '
          'search_ms=${searchMs.toStringAsFixed(2)} '
          'first_frame_ms=${firstFrameMs.toStringAsFixed(1)} '
          'cards_built=$built/$builtAfter '
          'scroll_ms_per_step=${scrollMsPerStep.toStringAsFixed(1)}';
      _results.add(line);
      // ignore: avoid_print
      print(line);

      // القائمة كسولة: لا تبني كل المشتركين
      expect(built, lessThan(60));
      expect(builtAfter, lessThan(60));
      // الفهرس المخزّن لا يُعاد بناؤه (الاستدعاء المتكرر أرخص بكثير من البناء)
      expect(cachedUs / 1000, lessThan(buildMs + 1));
      // حدود واسعة جداً ضد التراجع الكبير
      expect(buildMs, lessThan(8000));
      expect(scrollMsPerStep, lessThan(2000));
    }, timeout: const Timeout(Duration(minutes: 3)));
  }
}
