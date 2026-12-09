// تطبيق عرض يعمل على المحاكي/الجهاز الحقيقي بالشاشات الجديدة وبيانات ثابتة.
//   flutter run -t tool/preview/device_demo.dart --profile -d <device>
//     --dart-define=DEMO_SCREEN=products --dart-define=DEMO_MODE=big
//     --dart-define=DEMO_THEME=emerald --dart-define=DEMO_DARK=true
//     --dart-define=DEMO_LANG=ar --dart-define=DEMO_BENCH=true
// DEMO_BENCH يشغّل تمريراً آلياً ويطبع BENCH_RESULT {json} بأزمنة UI/Raster.
import 'dart:async';
import 'dart:convert';
import 'dart:io' show ProcessInfo;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:wakeel_app/core/i18n.dart';
import 'package:wakeel_app/core/theme.dart';
import 'package:wakeel_app/screens/inventory/inventory_screen.dart';
import 'package:wakeel_app/screens/inventory/scan_capture_screen.dart';
import 'package:wakeel_app/screens/messaging/central_messaging_screen.dart';
import 'package:wakeel_app/services/central/central_workspace.dart';
import 'package:wakeel_app/services/label_parser.dart';

import 'fixture.dart';

const _screen = String.fromEnvironment('DEMO_SCREEN', defaultValue: 'products');
const _modeName = String.fromEnvironment('DEMO_MODE', defaultValue: 'normal');
const _themeId = String.fromEnvironment('DEMO_THEME', defaultValue: 'midnight');
const _dark = bool.fromEnvironment('DEMO_DARK', defaultValue: true);
const _lang = String.fromEnvironment('DEMO_LANG', defaultValue: 'ar');
const _bench = bool.fromEnvironment('DEMO_BENCH');
const _churn = bool.fromEnvironment('DEMO_CHURN');
final GlobalKey<NavigatorState> _nav = GlobalKey<NavigatorState>();

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const _DemoApp());
  if (_bench) _runBench();
  if (_churn) _runChurn();
}

/// تطبيق عرض بلوحة تحكم صغيرة (زر ⚙ أسفل الشاشة) لتبديل الشاشة/الحالة/الثيم/اللغة.
class _DemoApp extends StatefulWidget {
  const _DemoApp();
  @override
  State<_DemoApp> createState() => _DemoAppState();
}

class _DemoAppState extends State<_DemoApp> {
  String screen = _screen;
  String modeName = _modeName;
  String themeId = _themeId;
  bool dark = _dark;
  String lang = _lang;
  GlobalKey<NavigatorState> get nav => _nav;

  Widget _home() {
    final mode = DemoMode.values.firstWhere((m) => m.name == modeName, orElse: () => DemoMode.normal);
    final ws = DemoWorkspace(mode);
    final inv = CentralInventory(ws);
    return switch (screen) {
      'sales' => InventoryScreen(key: UniqueKey(), workspace: ws, initialTab: 1),
      'purchases' => InventoryScreen(key: UniqueKey(), workspace: ws, initialTab: 2),
      'warranty' => InventoryScreen(key: UniqueKey(), workspace: ws, initialTab: 3),
      'editor' => InvoiceEditorScreen(key: UniqueKey(), inv: inv, kind: 'sale'),
      'detail' => InvoiceDetailScreen(key: UniqueKey(), inv: inv, id: 'i1'),
      'messaging' => CentralMessagingScreen(key: UniqueKey(), workspace: ws),
      'scan' => ScanCaptureScreen(key: UniqueKey(), expected: 3, initial: const [
          LabelReading(serial: 'ZTEGC1234567', mac: '00:1A:2B:3C:4D:5E', raw: ''),
          LabelReading(serial: 'ZTEGC1234568', mac: '00:1A:2B:3C:4D:5F', raw: ''),
          LabelReading(serial: 'ZTEGC1234568', mac: '', raw: ''),
        ]),
      _ => InventoryScreen(key: UniqueKey(), workspace: ws),
    };
  }

  void _panel() {
    showModalBottomSheet<void>(
      context: nav.currentContext!,
      builder: (c) => StatefulBuilder(
        builder: (c, set) {
          Widget group(String title, List<String> opts, String cur, void Function(String) on) => Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Wrap(spacing: 6, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                  Text('$title:'),
                  for (final o in opts)
                    ChoiceChip(label: Text(o), selected: o == cur, onSelected: (_) {
                      on(o);
                      set(() {});
                    }),
                ]),
              );
          return SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(12),
              child: Directionality(
                textDirection: TextDirection.ltr,
                child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                  group('screen', const ['products', 'sales', 'purchases', 'warranty', 'editor', 'detail', 'scan', 'messaging'], screen, (v) => setState(() => screen = v)),
                  group('mode', [for (final m in DemoMode.values) m.name], modeName, (v) => setState(() => modeName = v)),
                  group('theme', AppTheme.lightPalettes.keys.toList(), themeId, (v) => setState(() => themeId = v)),
                  group('dark', const ['true', 'false'], '$dark', (v) => setState(() => dark = v == 'true')),
                  group('lang', const ['ar', 'en'], lang, (v) => setState(() {
                        lang = v;
                        Tr.lang = v;
                      })),
                ]),
              ),
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    Tr.lang = lang;
    return MaterialApp(
      navigatorKey: nav,
      debugShowCheckedModeBanner: false,
      theme: dark ? AppTheme.darkFor(themeId, null) : AppTheme.lightFor(null, id: themeId),
      locale: Locale(lang),
      supportedLocales: const [Locale('ar'), Locale('en')],
      localizationsDelegates: const [GlobalMaterialLocalizations.delegate, GlobalWidgetsLocalizations.delegate, GlobalCupertinoLocalizations.delegate],
      builder: (c, child) => Stack(children: [
        child!,
        if (!_bench)
          Positioned(
            bottom: 6,
            left: 6,
            child: Opacity(opacity: .5, child: FloatingActionButton.small(heroTag: 'demo', onPressed: _panel, child: const Icon(Icons.tune_rounded))),
          ),
      ]),
      home: _home(),
    );
  }
}

ScrollableState? _findScrollable() {
  ScrollableState? best;
  void visit(Element e) {
    if (e is StatefulElement && e.state is ScrollableState) {
      final s = e.state as ScrollableState;
      if (s.position.maxScrollExtent > 1000) best = s;
    }
    e.visitChildren(visit);
  }
  WidgetsBinding.instance.rootElement?.visitChildren(visit);
  return best;
}

/// جاهزية محدودة بزمن: تنتظر ظهور قائمة قابلة للتمرير بامتداد كافٍ (أكثر من 1000px) ثم ثبات
/// الامتداد لثلاث قراءات متتالية (انتهاء التحميل والتخطيط). لا نوم ثابتاً ولا إعادة محاولة عمياء:
/// عند انتهاء المهلة يُرجع null مع سبب مقروء.
Future<({ScrollableState? scroll, int ms, String why})> _awaitReady({Duration timeout = const Duration(seconds: 90)}) async {
  final sw = Stopwatch()..start();
  double? last;
  var stable = 0;
  ScrollableState? found;
  while (sw.elapsed < timeout) {
    final s = _findScrollable();
    if (s != null) {
      final ext = s.position.maxScrollExtent;
      if (last != null && (ext - last).abs() < 1) {
        stable++;
      } else {
        stable = 0;
      }
      last = ext;
      found = s;
      if (stable >= 3) return (scroll: s, ms: sw.elapsedMilliseconds, why: 'ready');
    }
    await Future<void>.delayed(const Duration(milliseconds: 250));
  }
  return (scroll: null, ms: sw.elapsedMilliseconds, why: found == null ? 'no scrollable list appeared within ${timeout.inSeconds}s' : 'list extent never stabilised within ${timeout.inSeconds}s');
}

Future<void> _runBench() async {
  final ready = await _awaitReady();
  final scroll = ready.scroll;
  if (scroll == null) {
    // ignore: avoid_print
    print('BENCH_RESULT ${jsonEncode({'error': 'readiness_timeout', 'why': ready.why, 'waited_ms': ready.ms})}');
    return;
  }
  // ignore: avoid_print
  print('BENCH_READY ${ready.ms}ms');
  final timings = <FrameTiming>[];
  void cb(List<FrameTiming> t) => timings.addAll(t);
  SchedulerBinding.instance.addTimingsCallback(cb);
  final pos = scroll.position;
  var dir = 1.0;
  var frames = 0;
  final done = Completer<void>();
  void tick(Duration _) {
    if (frames >= 900) {
      done.complete();
      return;
    }
    final next = pos.pixels + dir * 18; // ~1000px/s عند 60Hz
    if (next >= pos.maxScrollExtent || next <= 0) dir = -dir;
    pos.jumpTo((pos.pixels + dir * 18).clamp(0.0, pos.maxScrollExtent));
    frames++;
    SchedulerBinding.instance.scheduleFrameCallback(tick);
  }
  SchedulerBinding.instance.scheduleFrameCallback(tick);
  await done.future;
  await Future<void>.delayed(const Duration(seconds: 1));
  SchedulerBinding.instance.removeTimingsCallback(cb);
  List<double> ms(Duration Function(FrameTiming) f) => [for (final t in timings) f(t).inMicroseconds / 1000]..sort();
  double pct(List<double> v, double p) => v.isEmpty ? 0 : v[((v.length - 1) * p).round()];
  Map<String, Object> stats(List<double> v) => {'p50': pct(v, .5), 'p95': pct(v, .95), 'p99': pct(v, .99), 'max': v.isEmpty ? 0 : v.last, 'avg': v.isEmpty ? 0 : v.reduce((a, b) => a + b) / v.length};
  final build = ms((t) => t.buildDuration);
  final raster = ms((t) => t.rasterDuration);
  final total = ms((t) => t.totalSpan);
  final janky = total.where((x) => x > 16.7).length;
  // ignore: avoid_print
  print('BENCH_RESULT ${jsonEncode({'ready_ms': ready.ms, 'screen': _screen, 'mode': _modeName, 'frames': timings.length, 'ui_build_ms': stats(build), 'raster_ms': stats(raster), 'total_ms': stats(total), 'janky_pct': timings.isEmpty ? 0 : janky * 100 / timings.length})}');
}

/// فتح/إغلاق متكرر للشاشات الثقيلة (3000 صنف) لقياس تسرب الذاكرة (RSS).
Future<void> _runChurn() async {
  final sw = Stopwatch()..start();
  while (_nav.currentState == null && sw.elapsed < const Duration(seconds: 60)) {
    await Future<void>.delayed(const Duration(milliseconds: 250));
  }
  if (_nav.currentState == null) {
    // ignore: avoid_print
    print('CHURN_RESULT ${jsonEncode({'error': 'readiness_timeout', 'why': 'navigator unavailable', 'waited_ms': sw.elapsedMilliseconds})}');
    return;
  }
  final samples = <int>[];
  final ws = DemoWorkspace(DemoMode.big);
  Widget screen(int i) => switch (i % 4) {
        0 => InventoryScreen(workspace: ws),
        1 => InventoryScreen(workspace: ws, initialTab: 1),
        2 => InventoryScreen(workspace: ws, initialTab: 3),
        _ => CentralMessagingScreen(workspace: ws),
      };
  for (var i = 0; i < 80; i++) {
    final nav = _nav.currentState!;
    nav.push(MaterialPageRoute<void>(builder: (_) => screen(i)));
    await Future<void>.delayed(const Duration(milliseconds: 700));
    nav.pop();
    await Future<void>.delayed(const Duration(milliseconds: 400));
    if (i % 10 == 9) samples.add(ProcessInfo.currentRss);
  }
  // ignore: avoid_print
  print('CHURN_RESULT ${jsonEncode({'cycles': 80, 'rss_mb_every_10': [for (final r in samples) (r / 1048576).round()]})}');
}
