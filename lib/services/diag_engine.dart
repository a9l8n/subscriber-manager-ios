import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:http/http.dart' as http;

import 'net_probe.dart';

/// Smart FTTH Diagnostics Engine — محرك القياس والتشخيص.
/// كل ما يُرجعه هذا الملف قياس فعلي أو null (لم يُقَس). لا توجد قيم تقديرية تُعرض كنتائج.

class CancelToken {
  bool _cancelled = false;
  final List<void Function()> _hooks = [];
  bool get cancelled => _cancelled;
  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    for (final h in List.of(_hooks)) {
      try {
        h();
      } catch (_) {}
    }
  }

  void onCancel(void Function() f) {
    if (_cancelled) {
      f();
    } else {
      _hooks.add(f);
    }
  }
}

enum DiagMode { quick, full }

class ModeSpec {
  final DiagMode mode;
  final String name;
  final int pingSamples;
  final int dlSecs;
  final int ulSecs;
  final int startStreams;
  final int maxStreams;
  final bool deep; // DNS + IPv4/IPv6 + مواقع إقليمية + تأخير تحت الحمل
  const ModeSpec(this.mode, this.name, this.pingSamples, this.dlSecs,
      this.ulSecs, this.startStreams, this.maxStreams, this.deep);

  static const quick = ModeSpec(DiagMode.quick, 'سريع', 10, 7, 6, 3, 8, false);
  static const full = ModeSpec(DiagMode.full, 'شامل', 20, 14, 12, 4, 16, true);
  static ModeSpec of(DiagMode m) => m == DiagMode.quick ? quick : full;

  /// حد أعلى لاستهلاك البيانات بالميغابايت (تقدير مسبق للمستخدم قبل البدء،
  /// وليس نتيجة قياس). يعتمد على آخر سرعة مقاسة إن وُجدت وإلا افتراض 200 Mbps.
  int estimateMb({double? lastDown, double? lastUp}) {
    final d = (lastDown ?? 200).clamp(5, 1000).toDouble();
    final u = (lastUp ?? math.min(d, 100)).clamp(5, 1000).toDouble();
    final dl = d * (dlSecs - 1) / 8 * 1.15;
    final ul = u * (ulSecs - 1) / 8 * 1.15;
    final extra = deep ? 12 : 2;
    return (dl + ul + extra).round();
  }
}

// ───────────────────────── الخوادم ─────────────────────────

class DiagServer {
  final String name;
  final String Function(int bytes) downUrl;
  final String? upUrl;
  final bool rangeBased; // ملف ثابت يُطلب بـRange بدل ?bytes=
  const DiagServer(this.name, this.downUrl, this.upUrl,
      {this.rangeBased = false});

  Map<String, String> downHeaders(int bytes) =>
      rangeBased ? {'Range': 'bytes=0-${bytes - 1}'} : const {};
}

class ServerPick {
  final DiagServer down;
  final DiagServer up;
  final Map<String, int?> medians; // اسم الخادم → زمن وسيط ms (null = فشل)
  const ServerPick(this.down, this.up, this.medians);
}

class DiagEngine {
  static final cloudflare = DiagServer(
    'Cloudflare',
    (b) => 'https://speed.cloudflare.com/__down?bytes=$b',
    'https://speed.cloudflare.com/__up',
  );
  static final candidates = <DiagServer>[
    cloudflare,
    DiagServer(
      'Hetzner',
      (_) => 'https://speed.hetzner.de/100MB.bin',
      null,
      rangeBased: true,
    ),
    DiagServer(
      'OVH',
      (_) => 'https://proof.ovh.net/files/100Mb.dat',
      null,
      rangeBased: true,
    ),
  ];

  /// يختار خادم التحميل الأفضل: أقل (وسيط + 2×انحراف) بين المرشحين الذين استجابوا.
  /// الرفع يستخدم أول خادم يدعمه (Cloudflare).
  static Future<ServerPick> pickServer(CancelToken t) async {
    final medians = <String, int?>{};
    final scores = <DiagServer, double>{};
    final client = http.Client();
    t.onCancel(client.close);
    try {
      await Future.wait(candidates.map((s) async {
        final samples = <int>[];
        for (var i = 0; i < 5 && !t.cancelled; i++) {
          final w = Stopwatch()..start();
          try {
            final req = http.Request('GET', Uri.parse(s.downUrl(1000)));
            req.headers.addAll(s.downHeaders(1000));
            final resp =
                await client.send(req).timeout(const Duration(seconds: 3));
            // نكتفي بأول بايتات الرد ثم نقطع (لا نحمّل ملفاً كاملاً)
            await resp.stream.first.timeout(const Duration(seconds: 3));
            w.stop();
            if (resp.statusCode == 200 || resp.statusCode == 206) {
              if (i >= 1) samples.add(w.elapsedMilliseconds);
            }
          } catch (_) {}
        }
        if (samples.length >= 2) {
          samples.sort();
          final med = samples[samples.length ~/ 2];
          final mean = samples.reduce((a, b) => a + b) / samples.length;
          final sd = math.sqrt(samples
                  .map((x) => (x - mean) * (x - mean))
                  .reduce((a, b) => a + b) /
              samples.length);
          medians[s.name] = med;
          scores[s] = med + 2 * sd;
        } else {
          medians[s.name] = null;
        }
      }));
    } finally {
      client.close();
    }
    DiagServer best = cloudflare;
    var bestScore = double.infinity;
    scores.forEach((s, v) {
      if (v < bestScore) {
        bestScore = v;
        best = s;
      }
    });
    return ServerPick(best, cloudflare, medians);
  }

  // ───────────────────────── زمن الاستجابة ─────────────────────────

  /// زمن استجابة (RTT تقريبي عبر HTTPS) مع تذبذب وفقدان. أول عينتين للإحماء (TLS).
  static Future<LatencyResult?> latency(
      int n, CancelToken t, void Function(int ms)? onSample) async {
    final client = http.Client();
    t.onCancel(client.close);
    final ok = <int>[];
    var lost = 0;
    try {
      for (var i = 0; i < n + 2; i++) {
        if (t.cancelled) return null;
        final w = Stopwatch()..start();
        try {
          final r = await client
              .get(Uri.parse(cloudflare.downUrl(1000)))
              .timeout(const Duration(seconds: 3));
          w.stop();
          if (r.statusCode != 200) throw const FormatException();
          if (i >= 2) {
            ok.add(w.elapsedMilliseconds);
            onSample?.call(w.elapsedMilliseconds);
          }
        } catch (_) {
          if (t.cancelled) return null;
          if (i >= 2) lost++;
        }
      }
    } finally {
      client.close();
    }
    if (ok.length < 3) return null;
    return LatencyResult.from(ok, lost);
  }

  // ───────────────────────── نقل البيانات المتكيّف ─────────────────────────

  /// تحميل بعدة اتصالات متوازية تزداد تلقائياً ما دامت السرعة ترتفع.
  /// فترة الإحماء تُستبعد من الحساب النهائي.
  static Future<TransferResult?> download(DiagServer s, ModeSpec m,
      CancelToken t, void Function(double mbps, int streams) onTick) async {
    final client = http.Client();
    t.onCancel(client.close);
    final total = m.dlSecs * 1000;
    final warm = math.min(2000, total ~/ 3);
    final sw = Stopwatch()..start();
    var bytes = 0;
    var bytesAtWarm = 0;
    var warmed = false;
    var streams = 0;
    var failures = 0;
    var ended = false;
    final series = <double>[];
    var lastBytes = 0;
    var lastMs = 0;
    var winMs = 0;
    var winBytes = 0;
    double prevWin = 0;

    Future<void> worker() async {
      streams++;
      const chunk = 25000000;
      while (!ended && !t.cancelled) {
        try {
          final req = http.Request('GET', Uri.parse(s.downUrl(chunk)));
          req.headers.addAll(s.downHeaders(chunk));
          final resp =
              await client.send(req).timeout(const Duration(seconds: 10));
          if (resp.statusCode != 200 && resp.statusCode != 206) {
            throw const FormatException();
          }
          await for (final c in resp.stream) {
            if (ended || t.cancelled) break;
            bytes += c.length;
            if (!warmed && sw.elapsedMilliseconds >= warm) {
              warmed = true;
              bytesAtWarm = bytes;
            }
          }
        } catch (_) {
          if (ended || t.cancelled) return;
          failures++;
          if (failures > 8 && bytes == 0) return;
          await Future<void>.delayed(const Duration(milliseconds: 200));
        }
      }
    }

    for (var i = 0; i < m.startStreams; i++) {
      unawaited(worker());
    }
    final done = Completer<void>();
    final timer = Timer.periodic(const Duration(milliseconds: 250), (tm) {
      final ms = sw.elapsedMilliseconds;
      final dt = ms - lastMs;
      if (dt <= 0) return;
      final inst = (bytes - lastBytes) * 8 / dt / 1000;
      lastBytes = bytes;
      lastMs = ms;
      if (warmed) series.add(inst);
      onTick(inst, streams);
      // تكيّف: كل ~1.5 ثانية نقارن نافذة السرعة؛ إن ارتفعت نضيف اتصالين
      if (ms - winMs >= 1500) {
        final cur = (bytes - winBytes) * 8 / (ms - winMs) / 1000;
        if (prevWin > 0 && cur > prevWin * 1.12 && streams < m.maxStreams) {
          final add = math.min(2, m.maxStreams - streams);
          for (var i = 0; i < add; i++) {
            unawaited(worker());
          }
        }
        prevWin = cur;
        winMs = ms;
        winBytes = bytes;
      }
      if (ms >= total || t.cancelled) {
        tm.cancel();
        if (!done.isCompleted) done.complete();
      }
    });
    t.onCancel(() {
      timer.cancel();
      if (!done.isCompleted) done.complete();
    });
    await done.future;
    ended = true;
    final endMs = sw.elapsedMilliseconds;
    client.close();
    if (t.cancelled) return null;
    final span = endMs - warm;
    if (!warmed || span < 1000 || bytes <= bytesAtWarm) return null;
    final mbps = (bytes - bytesAtWarm) * 8 / span / 1000;
    return TransferResult(
      mbps: mbps,
      series: series,
      streams: streams,
      bytes: bytes,
      measuredMs: span,
      failures: failures,
    );
  }

  /// رفع بعدة اتصالات؛ حجم الدفعة يكبر إذا كانت سريعة. السرعة تُحسب من الدفعات المكتملة فقط.
  static Future<TransferResult?> upload(DiagServer s, ModeSpec m,
      CancelToken t, void Function(double mbps, int streams) onTick) async {
    final url = s.upUrl;
    if (url == null) return null;
    final client = http.Client();
    t.onCancel(client.close);
    final total = m.ulSecs * 1000;
    final warm = math.min(2000, total ~/ 3);
    final sw = Stopwatch()..start();
    var sent = 0;
    var sentAtWarm = 0;
    var warmed = false;
    var lastDone = 0;
    var streams = 0;
    var failures = 0;
    var ended = false;
    var size = 500000;
    final series = <double>[];
    var lastSent = 0;
    var lastMs = 0;
    double prevWin = 0;
    var winMs = 0;
    var winSent = 0;

    Future<void> worker() async {
      streams++;
      while (!ended && !t.cancelled) {
        final mySize = size;
        final w = Stopwatch()..start();
        try {
          final r = await client
              .post(Uri.parse(url), body: List<int>.filled(mySize, 0))
              .timeout(const Duration(seconds: 15));
          if (r.statusCode < 200 || r.statusCode >= 300) {
            throw const FormatException();
          }
          if (ended || t.cancelled) return;
          sent += mySize;
          lastDone = sw.elapsedMilliseconds;
          if (!warmed && lastDone >= warm) {
            warmed = true;
            sentAtWarm = sent;
          }
          if (w.elapsedMilliseconds < 400 && size < 4000000) size *= 2;
        } catch (_) {
          if (ended || t.cancelled) return;
          failures++;
          if (size > 250000) size = 250000;
          if (failures > 8 && sent == 0) return;
          await Future<void>.delayed(const Duration(milliseconds: 200));
        }
      }
    }

    for (var i = 0; i < m.startStreams; i++) {
      unawaited(worker());
    }
    final done = Completer<void>();
    final timer = Timer.periodic(const Duration(milliseconds: 250), (tm) {
      final ms = sw.elapsedMilliseconds;
      final dt = ms - lastMs;
      if (dt <= 0) return;
      final inst = (sent - lastSent) * 8 / dt / 1000;
      lastSent = sent;
      lastMs = ms;
      if (warmed) series.add(inst);
      onTick(inst, streams);
      if (ms - winMs >= 1500) {
        final cur = (sent - winSent) * 8 / (ms - winMs) / 1000;
        if (prevWin > 0 && cur > prevWin * 1.12 && streams < m.maxStreams) {
          final add = math.min(2, m.maxStreams - streams);
          for (var i = 0; i < add; i++) {
            unawaited(worker());
          }
        }
        prevWin = cur;
        winMs = ms;
        winSent = sent;
      }
      if (ms >= total || t.cancelled) {
        tm.cancel();
        if (!done.isCompleted) done.complete();
      }
    });
    t.onCancel(() {
      timer.cancel();
      if (!done.isCompleted) done.complete();
    });
    await done.future;
    ended = true;
    client.close();
    if (t.cancelled) return null;
    final span = lastDone - warm;
    if (!warmed || span < 1000 || sent <= sentAtWarm) return null;
    return TransferResult(
      mbps: (sent - sentAtWarm) * 8 / span / 1000,
      series: series,
      streams: streams,
      bytes: sent,
      measuredMs: span,
      failures: failures,
    );
  }

  // ───────────────────────── DNS و IPv4/IPv6 ─────────────────────────

  static Future<StackReport> stack(CancelToken t) async {
    final hosts = [
      'google.com',
      'cloudflare.com',
      'apple.com',
      'facebook.com',
      'youtube.com'
    ];
    final times = <int>[];
    var fail = 0;
    for (final h in hosts) {
      if (t.cancelled) break;
      final w = Stopwatch()..start();
      try {
        final r = await InternetAddress.lookup(h)
            .timeout(const Duration(seconds: 3));
        w.stop();
        if (r.isEmpty) throw const FormatException();
        times.add(w.elapsedMilliseconds);
      } catch (_) {
        fail++;
      }
    }
    times.sort();
    final dns = times.isEmpty ? null : times[times.length ~/ 2];

    Future<int?> connect(String host) async {
      final w = Stopwatch()..start();
      try {
        final s = await Socket.connect(host, 443,
            timeout: const Duration(seconds: 3));
        w.stop();
        s.destroy();
        return w.elapsedMilliseconds;
      } catch (_) {
        return null;
      }
    }

    final v4 = await connect('1.1.1.1');
    final v6 = await connect('2606:4700:4700::1111');
    return StackReport(
      dnsMs: dns,
      dnsFail: fail,
      dnsTotal: hosts.length,
      v4Ms: v4,
      v6Ms: v6,
    );
  }

  /// نوع الاتصال الحالي: wifi / ethernet / mobile / none / unknown
  static Future<String> linkType() async {
    try {
      final r = await Connectivity().checkConnectivity();
      if (r.contains(ConnectivityResult.wifi)) return 'wifi';
      if (r.contains(ConnectivityResult.ethernet)) return 'ethernet';
      if (r.contains(ConnectivityResult.mobile)) return 'mobile';
      if (r.every((x) => x == ConnectivityResult.none)) return 'none';
    } catch (_) {}
    return 'unknown';
  }
}

// ───────────────────────── النتائج ─────────────────────────

class LatencyResult {
  final List<int> samples;
  final int median;
  final int p95;
  final int jitter; // متوسط الفرق المطلق بين قياسين متتاليين
  final double stdDev;
  final double lossPct;
  const LatencyResult(this.samples, this.median, this.p95, this.jitter,
      this.stdDev, this.lossPct);

  factory LatencyResult.from(List<int> ok, int lost) {
    final sorted = List<int>.from(ok)..sort();
    final med = sorted[sorted.length ~/ 2];
    final p95 = sorted[((sorted.length - 1) * 0.95).round()];
    var j = 0.0;
    for (var i = 1; i < ok.length; i++) {
      j += (ok[i] - ok[i - 1]).abs();
    }
    final mean = ok.reduce((a, b) => a + b) / ok.length;
    final sd = math.sqrt(
        ok.map((x) => (x - mean) * (x - mean)).reduce((a, b) => a + b) /
            ok.length);
    return LatencyResult(ok, med, p95, (j / (ok.length - 1)).round(), sd,
        lost * 100 / (lost + ok.length));
  }
}

class TransferResult {
  final double mbps;
  final List<double> series;
  final int streams;
  final int bytes;
  final int measuredMs;
  final int failures;
  const TransferResult({
    required this.mbps,
    required this.series,
    required this.streams,
    required this.bytes,
    required this.measuredMs,
    required this.failures,
  });

  /// معامل التباين للسرعة بعد الإحماء (أقل = أثبت).
  double get cv {
    if (series.length < 4) return 1;
    final mean = series.reduce((a, b) => a + b) / series.length;
    if (mean <= 0) return 1;
    final v = series
            .map((x) => (x - mean) * (x - mean))
            .reduce((a, b) => a + b) /
        series.length;
    return math.sqrt(v) / mean;
  }
}

class StackReport {
  final int? dnsMs;
  final int dnsFail;
  final int dnsTotal;
  final int? v4Ms;
  final int? v6Ms;
  const StackReport({
    this.dnsMs,
    this.dnsFail = 0,
    this.dnsTotal = 0,
    this.v4Ms,
    this.v6Ms,
  });
  bool get v4 => v4Ms != null;
  bool get v6 => v6Ms != null;
}

// ───────────────────────── درجة الثقة ─────────────────────────

class Confidence {
  final int score; // 0..100
  final String label;
  final List<String> notes;
  const Confidence(this.score, this.label, this.notes);

  static Confidence compute({
    required ModeSpec mode,
    LatencyResult? lat,
    TransferResult? dl,
    TransferResult? ul,
    required String link,
  }) {
    var s = 100;
    final n = <String>[];
    if (dl == null) {
      s -= 40;
      n.add('لم يكتمل قياس التحميل.');
    } else {
      if (dl.cv > 0.35) {
        s -= 18;
        n.add('سرعة التحميل كانت متذبذبة أثناء الفحص.');
      } else if (dl.cv > 0.2) {
        s -= 8;
      }
      if (dl.measuredMs < 4000) {
        s -= 8;
        n.add('مدة القياس قصيرة؛ الفحص الشامل أدق.');
      }
      if (dl.failures > 3) {
        s -= 10;
        n.add('فشلت عدة طلبات أثناء التحميل.');
      }
    }
    if (ul == null) {
      s -= 20;
      n.add('لم يكتمل قياس الرفع.');
    } else if (ul.cv > 0.4) {
      s -= 10;
      n.add('سرعة الرفع متذبذبة.');
    }
    if (lat == null) {
      s -= 20;
      n.add('لم يكتمل قياس زمن الاستجابة.');
    } else if (lat.samples.length < 8) {
      s -= 8;
    }
    if (link == 'mobile') {
      s = math.min(s, 35);
      n.add('الفحص تم عبر بيانات الموبايل ولا يمثل خط الألياف.');
    } else if (link == 'wifi') {
      s -= 5;
      n.add('الفحص عبر الواي فاي: قد يحدّ الواي فاي من السرعة، والأدق عبر كيبل.');
    }
    n.add('القياس مقابل خادم واحد أو أكثر على الإنترنت وليس سيرفر شركتك.');
    s = s.clamp(0, 100).toInt();
    final label = s >= 80 ? 'عالية' : (s >= 55 ? 'متوسطة' : 'منخفضة');
    return Confidence(s, label, n);
  }
}

// ───────────────────────── التشخيص الذكي ─────────────────────────

class Finding {
  final String area; // fiber / router / wifi / dns / congestion / external / plan
  final String title;
  final String cause;
  final String fix;
  final int confidence; // 0..100
  final int severity; // 0 معلومة، 1 تحذير، 2 مشكلة
  const Finding(this.area, this.title, this.cause, this.fix, this.confidence,
      this.severity);
}

class DiagInput {
  final double? dl, ul;
  final int? ping, jitter;
  final double? loss;
  final int? loadedDown, loadedUp; // تأخير تحت الحمل
  final int sitesBlocked, sitesTotal;
  final StackReport? stack;
  final OnuReading? onu;
  final double? planMbps;
  final String link;
  final int? regionBestMs;
  final Confidence confidence;
  const DiagInput({
    this.dl,
    this.ul,
    this.ping,
    this.jitter,
    this.loss,
    this.loadedDown,
    this.loadedUp,
    this.sitesBlocked = 0,
    this.sitesTotal = 0,
    this.stack,
    this.onu,
    this.planMbps,
    this.link = 'unknown',
    this.regionBestMs,
    required this.confidence,
  });

  int? get bloat {
    final l = math.max(loadedDown ?? 0, loadedUp ?? 0);
    if (ping == null || l == 0) return null;
    return l - ping!;
  }
}

class DiagResult {
  final int score;
  final String grade;
  final Map<String, int?> parts; // اسم المكوّن → درجة 0..100 (null = لم يُقَس)
  final List<Finding> findings;
  final double? planRatio;
  const DiagResult(this.score, this.grade, this.parts, this.findings,
      this.planRatio);
}

class DiagAnalyzer {
  // أوزان واضحة؛ المكوّن غير المقاس يُستبعد وتُعاد معايرة الباقي.
  static const _w = {
    'السرعة': 30,
    'الاستجابة': 25,
    'الازدحام': 10,
    'DNS والوصول': 15,
    'الألياف': 20,
  };

  static int _lin(double v, double bad, double good) {
    if (good == bad) return 100;
    return (((v - bad) / (good - bad)) * 100).clamp(0, 100).round();
  }

  static DiagResult analyze(DiagInput d) {
    final parts = <String, int?>{};

    // السرعة: مقارنة بالباقة إن وُجدت، وإلا مقياس عام (25 Mbps = جيد)
    double? ratio;
    if (d.dl != null) {
      if (d.planMbps != null && d.planMbps! > 0) {
        ratio = d.dl! / d.planMbps!;
        parts['السرعة'] = _lin(ratio, 0.3, 0.9);
      } else {
        parts['السرعة'] = _lin(d.dl!, 3, 25);
      }
    } else {
      parts['السرعة'] = null;
    }

    // الاستجابة: ping + jitter + loss
    if (d.ping != null) {
      final p = _lin(d.ping!.toDouble(), 250, 40);
      final j = d.jitter == null ? 100 : _lin(d.jitter!.toDouble(), 80, 10);
      final l = d.loss == null ? 100 : _lin(d.loss!, 8, 0);
      parts['الاستجابة'] = ((p * 0.4) + (j * 0.3) + (l * 0.3)).round();
    } else {
      parts['الاستجابة'] = null;
    }

    // الازدحام (Bufferbloat)
    final b = d.bloat;
    parts['الازدحام'] = b == null ? null : _lin(b.toDouble(), 400, 30);

    // DNS والوصول
    if (d.stack != null || d.sitesTotal > 0) {
      var sc = 100;
      final st = d.stack;
      if (st != null) {
        if (st.dnsMs != null) {
          sc -= ((100 - _lin(st.dnsMs!.toDouble(), 300, 40)) * 0.4).round();
        }
        sc -= st.dnsFail * 12;
        if (!st.v4) sc -= 30;
      }
      if (d.sitesTotal > 0) sc -= (d.sitesBlocked * 100 / d.sitesTotal * 0.6).round();
      parts['DNS والوصول'] = sc.clamp(0, 100).toInt();
    } else {
      parts['DNS والوصول'] = null;
    }

    // الألياف
    final o = d.onu;
    if (o != null && o.rxDbm != null) {
      var sc = 100;
      final rx = o.rxDbm!;
      if (rx >= -8) {
        sc = 55;
      } else if (rx >= -24) {
        sc = 100;
      } else if (rx >= -27) {
        sc = 55;
      } else {
        sc = 15;
      }
      if (o.ponState != null && !o.ponOnline) sc = math.min(sc, 20);
      if ((o.tempC ?? 0) > 75) sc -= 15;
      parts['الألياف'] = sc.clamp(0, 100).toInt();
    } else {
      parts['الألياف'] = null;
    }

    var num = 0.0, den = 0.0;
    parts.forEach((k, v) {
      if (v == null) return;
      num += v * _w[k]!;
      den += _w[k]!;
    });
    final score = den == 0 ? 0 : (num / den).round();
    final grade = den == 0
        ? 'غير كافٍ'
        : score >= 85
            ? 'ممتاز'
            : score >= 70
                ? 'جيد'
                : score >= 50
                    ? 'مقبول'
                    : 'ضعيف';

    final f = <Finding>[];
    final cConf = d.confidence.score;
    int conf(int base) => math.min(base, (cConf + 15).clamp(0, 100).toInt());

    if (d.link == 'mobile') {
      f.add(Finding(
          'external',
          'الفحص عبر بيانات الموبايل',
          'الجهاز غير متصل بواي فاي المشترك، فالنتائج لا تخص خط الألياف.',
          'اتصل بواي فاي المشترك (أو كيبل) وأعد الفحص.',
          95,
          2));
    }

    // ألياف
    if (o != null) {
      final rx = o.rxDbm;
      if (rx != null && rx < -27) {
        f.add(Finding(
            'fiber',
            'إشارة الألياف سيئة (${rx.toStringAsFixed(1)} dBm)',
            'RX أقل من حد الحساسية: غالباً كيبل منثني أو موصل متّسخ أو توهين زائد/فات ضعيف.',
            'نظّف الموصل وتأكد من عدم انحناء الكيبل، وإن استمرت راجع فني الفات.',
            conf(88),
            2));
      } else if (rx != null && rx < -24) {
        f.add(Finding(
            'fiber',
            'إشارة الألياف ضعيفة (${rx.toStringAsFixed(1)} dBm)',
            'الهامش قليل وقد يسبب انقطاعات متقطعة مع الحرارة أو الاهتزاز.',
            'افحص الموصل والكيبل قبل أن تتدهور أكثر.',
            conf(75),
            1));
      } else if (rx != null && rx >= -8) {
        f.add(Finding(
            'fiber',
            'إشارة الألياف قوية جداً (${rx.toStringAsFixed(1)} dBm)',
            'قريبة من حد التشبع وقد تسبب أخطاء.',
            'يُنصح بموهّن ضوئي (Attenuator) حسب توجيه الفني.',
            conf(70),
            1));
      }
      if (o.ponState != null && !o.ponOnline) {
        f.add(Finding(
            'fiber',
            'الجهاز غير مسجّل على الـPON (${o.ponState})',
            'حالة التشغيل ليست O5؛ إما LOS أو مشكلة تسجيل عند الـOLT.',
            'تأكد من اتصال الكيبل الضوئي وأعد تشغيل الجهاز، ثم راجع الفني.',
            conf(85),
            2));
      }
      if ((o.tempC ?? 0) > 75) {
        f.add(Finding(
            'fiber',
            'حرارة الجهاز مرتفعة (${o.tempC}°C)',
            'قد تسبب بطء أو إعادة تشغيل.',
            'انقل الجهاز لمكان مهوّى وبعيد عن الحرارة.',
            conf(70),
            1));
      }
    }

    final fiberOk = o?.rxDbm == null || (o!.rxDbm! >= -27 && o.rxDbm! <= -8);

    // فقدان حزم
    if (d.loss != null && d.loss! >= 2) {
      if (!fiberOk) {
        f.add(Finding(
            'fiber',
            'فقدان حزم ${d.loss!.toStringAsFixed(0)}%',
            'يتزامن مع ضعف إشارة الألياف.',
            'عالج مشكلة الإشارة أولاً.',
            conf(80),
            2));
      } else if (d.link == 'wifi') {
        f.add(Finding(
            'wifi',
            'فقدان حزم ${d.loss!.toStringAsFixed(0)}% عبر الواي فاي',
            'الألياف سليمة، والأرجح تداخل أو بُعد عن الراوتر.',
            'قرّب الجهاز من الراوتر أو استخدم 5GHz أو كيبل وأعد الفحص.',
            conf(68),
            2));
      } else {
        f.add(Finding(
            'router',
            'فقدان حزم ${d.loss!.toStringAsFixed(0)}%',
            'الألياف سليمة؛ الاحتمال الراوتر أو الكيبل الداخلي أو ازدحام عند المزود.',
            'أعد تشغيل الراوتر وبدّل الكيبل، وإن استمر فالمشكلة من المزود.',
            conf(55),
            2));
      }
    }

    // السرعة مقابل الباقة
    if (ratio != null && d.dl != null) {
      final pct = (ratio * 100).round();
      if (ratio < 0.6) {
        if (!fiberOk) {
          f.add(Finding(
              'plan',
              'السرعة $pct% من الباقة',
              'سبب محتمل: ضعف الإشارة الضوئية.',
              'عالج الإشارة ثم أعد القياس.',
              conf(70),
              2));
        } else if (d.link == 'wifi') {
          f.add(Finding(
              'wifi',
              'السرعة $pct% من الباقة عبر الواي فاي',
              'الواي فاي غالباً هو العنق: الألياف سليمة ولا يوجد ما يدل على خلل بالخط.',
              'أعد الفحص بكيبل مباشر؛ إن وصلت السرعة للباقة فالمشكلة بالواي فاي.',
              conf(72),
              1));
        } else {
          f.add(Finding(
              'congestion',
              'السرعة $pct% من الباقة',
              'الألياف سليمة وغير واي فاي: احتمال ازدحام عند المزود أو حدّ بالراوتر أو الباقة.',
              'أعد الفحص بوقت آخر؛ إن تكرر راجع الشركة بنتائج الفحص.',
              conf(55),
              2));
        }
      } else if (ratio < 0.85) {
        f.add(Finding(
            'plan',
            'السرعة $pct% من الباقة',
            'ضمن النطاق المقبول لكن أقل قليلاً من المتوقع.',
            'جرّب كيبل مباشر لتأكيد القياس.',
            conf(60),
            0));
      }
    }

    // Bufferbloat
    final bl = d.bloat;
    if (bl != null && bl >= 150) {
      f.add(Finding(
          'router',
          'ازدحام داخلي: التأخير يرتفع $bl ms تحت الحمل',
          'طابور الراوتر يمتلئ عند الاستخدام الكثيف (Bufferbloat).',
          'فعّل QoS/Smart Queue بالراوتر إن توفر، أو حدّد السرعة أقل بـ5–10%.',
          conf(72),
          bl >= 300 ? 2 : 1));
    }

    // DNS
    final st = d.stack;
    if (st != null) {
      if (st.dnsFail >= 2 || (st.dnsMs ?? 0) > 150) {
        f.add(Finding(
            'dns',
            st.dnsFail >= 2
                ? 'فشل تحليل DNS لعدة مواقع'
                : 'DNS بطيء (${st.dnsMs} ms)',
            'خادم DNS الحالي بطيء أو غير مستقر، وهذا يبطّئ فتح المواقع رغم سرعة جيدة.',
            'غيّر DNS بالراوتر إلى 1.1.1.1 أو 8.8.8.8.',
            conf(78),
            st.dnsFail >= 2 ? 2 : 1));
      }
      if (!st.v4) {
        f.add(Finding(
            'external',
            'لا يوجد وصول IPv4 مباشر',
            'تعذّر الاتصال بعنوان خارجي مباشر.',
            'تحقق من اتصال الراوتر بالإنترنت.',
            conf(70),
            2));
      }
    }

    // مواقع محجوبة
    if (d.sitesTotal > 0 && d.sitesBlocked >= 3) {
      final dnsOk = st == null || (st.dnsFail < 2 && (st.dnsMs ?? 0) <= 150);
      f.add(Finding(
          dnsOk ? 'external' : 'dns',
          '${d.sitesBlocked} مواقع لا تصل',
          dnsOk
              ? 'DNS سليم؛ الأرجح حجب أو مسار خارجي معطّل لدى المزود.'
              : 'قد يكون السبب DNS.',
          dnsOk
              ? 'جرّب VPN أو راجع الشركة لتحديد المسار.'
              : 'غيّر DNS وأعد الفحص.',
          conf(60),
          1));
    }

    // مسار خارجي
    if (d.ping != null && d.regionBestMs != null && d.ping! < 60 &&
        d.regionBestMs! > 250) {
      f.add(Finding(
          'external',
          'الخادم القريب سريع والإقليمي بطيء',
          'الاتصال المحلي سليم، والتأخير يظهر عند الوصول لمناطق بعيدة (مسار المزود).',
          'لا حل من جهتك؛ سجّله للمزود إن أثّر على الخدمات.',
          conf(55),
          0));
    }

    if (d.jitter != null && d.jitter! > 40) {
      f.add(Finding(
          d.link == 'wifi' ? 'wifi' : 'router',
          'تذبذب مرتفع (${d.jitter} ms)',
          'يؤثر على المكالمات والألعاب.',
          d.link == 'wifi'
              ? 'جرّب 5GHz أو قرّب الجهاز.'
              : 'أعد تشغيل الراوتر وافحص الكيبل.',
          conf(62),
          1));
    }

    if (st != null && !st.v6) {
      f.add(const Finding('external', 'IPv6 غير متاح',
          'الاتصال يعمل على IPv4 فقط، وهذا طبيعي لدى أغلب المزودين.',
          'لا إجراء مطلوب.', 70, 0));
    }

    f.sort((a, b) {
      final s = b.severity.compareTo(a.severity);
      return s != 0 ? s : b.confidence.compareTo(a.confidence);
    });
    if (f.where((x) => x.severity >= 1).isEmpty && den > 0) {
      f.insert(
          0,
          Finding('plan', 'لا توجد مشكلة واضحة',
              'القياسات ضمن الحدود الطبيعية.', 'لا إجراء مطلوب.',
              conf(75), 0));
    }
    return DiagResult(score, grade, parts, f, ratio);
  }

  /// استخراج سرعة الباقة (Mbps) من اسم الباقة: «35 Mbps» أو «35 ميغا» أو «FTTH 50».
  static double? planSpeed(String plan) {
    final m = RegExp(r'(\d{1,4})\s*(?:mbps|mb|m|ميغا|ميكا)?', caseSensitive: false)
        .firstMatch(plan);
    final v = m == null ? null : double.tryParse(m[1]!);
    if (v == null || v < 2 || v > 2000) return null;
    return v;
  }
}
