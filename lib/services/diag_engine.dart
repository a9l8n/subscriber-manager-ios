import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:http/http.dart' as http;

import 'net_health.dart';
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
  final int intlSecs; // مدة قياس الخادم الدولي الثابت (0 = لا يُقاس)
  const ModeSpec(this.mode, this.name, this.pingSamples, this.dlSecs,
      this.ulSecs, this.startStreams, this.maxStreams, this.deep,
      {this.intlSecs = 0});

  static const quick = ModeSpec(DiagMode.quick, 'سريع', 10, 7, 6, 3, 8, false);
  static const full = ModeSpec(DiagMode.full, 'شامل', 20, 14, 12, 4, 16, true,
      intlSecs: 7);
  static ModeSpec of(DiagMode m) => m == DiagMode.quick ? quick : full;

  /// حد أعلى لاستهلاك البيانات بالميغابايت (تقدير مسبق للمستخدم قبل البدء،
  /// وليس نتيجة قياس). يعتمد على آخر سرعة مقاسة إن وُجدت وإلا افتراض 200 Mbps.
  int estimateMb({double? lastDown, double? lastUp}) {
    final d = (lastDown ?? 200).clamp(5, 1000).toDouble();
    final u = (lastUp ?? math.min(d, 100)).clamp(5, 1000).toDouble();
    final dl = d * (dlSecs - 1) / 8 * 1.15;
    final ul = u * (ulSecs - 1) / 8 * 1.15;
    final intl = intlSecs == 0 ? 0.0 : math.min(d, 200) * (intlSecs - 1) / 8 * 1.15;
    final extra = deep ? 12 : 2;
    return (dl + ul + intl + extra).round();
  }
}

// ───────────────────────── منع الكاش والضغط ─────────────────────────

final _rnd = math.Random();

/// يضيف معاملاً عشوائياً حتى لا يعيد وسيط أو CDN رداً مخزناً.
String _bust(String url) =>
    '$url${url.contains('?') ? '&' : '?'}r=${_rnd.nextInt(1 << 30)}${DateTime.now().microsecondsSinceEpoch}';

/// ترويسات تمنع التخزين المؤقت وتمنع ضغط الرد (الضغط يضخّم البايتات المحسوبة).
const _noCache = {
  'Cache-Control': 'no-cache, no-store',
  'Pragma': 'no-cache',
  'Accept-Encoding': 'identity',
};

Uint8List? _payloadCache;

/// حمولة رفع عشوائية غير قابلة للضغط (تُولَّد مرة واحدة).
Uint8List _payload() {
  final c = _payloadCache;
  if (c != null) return c;
  final r = math.Random(7);
  final b = Uint8List(4000000);
  for (var i = 0; i < b.length; i++) {
    b[i] = r.nextInt(256);
  }
  return _payloadCache = b;
}

/// طلب رفع يُسلَّم للسوكيت قطعاً صغيرة بنفس Content-Length. تسليم دفعة من
/// ميغابايتات كقطعة واحدة يشغل حلقة الأحداث فتتوقف الاتصالات كلها معاً ويبقى
/// الخط خاملاً (كان الرفع يُقاس ~650 على خط 1000).
class _ChunkedUpload extends http.BaseRequest {
  _ChunkedUpload(Uri url, this.body) : super('POST', url) {
    contentLength = body.length;
  }

  static const int chunkBytes = 64 * 1024;
  final Uint8List body;

  @override
  http.ByteStream finalize() {
    super.finalize();
    return http.ByteStream(Stream.fromIterable([
      for (var o = 0; o < body.length; o += chunkBytes)
        Uint8List.sublistView(body, o, math.min(o + chunkBytes, body.length)),
    ]));
  }
}

// ───────────────────────── الخوادم ─────────────────────────

class DiagServer {
  final String name;
  final String Function(int bytes) downUrl;
  final String? upUrl;
  final bool rangeBased; // ملف ثابت يُطلب بـRange بدل ?bytes=
  final String scope; // edge = شبكة CDN (أقرب نقطة) · intl = موقع ثابت دولي
  final int fileBytes; // حجم الملف الثابت (للإزاحة العشوائية)
  final String region;
  const DiagServer(this.name, this.downUrl, this.upUrl,
      {this.rangeBased = false,
      this.scope = 'intl',
      this.fileBytes = 0,
      this.region = ''});

  int get chunk => rangeBased && fileBytes > 0
      ? math.min(25000000, fileBytes)
      : 25000000;

  Uri downUri(int bytes) => Uri.parse(_bust(downUrl(bytes)));

  Map<String, String> downHeaders(int bytes) {
    final h = Map<String, String>.of(_noCache);
    if (rangeBased) {
      final maxOff = fileBytes > bytes ? fileBytes - bytes : 0;
      final off = maxOff == 0 ? 0 : _rnd.nextInt(maxOff);
      h['Range'] = 'bytes=$off-${off + bytes - 1}';
    }
    return h;
  }
}

/// مواقع Cloudflare داخل العراق (رمز IATA في ترويسة cf-ray).
const iraqColos = {'BGW', 'BSR', 'EBL', 'ISU', 'NJF'};

class ServerStat {
  final DiagServer server;
  final int? medianMs;
  final double sdMs;
  final int ok;
  final int tried;
  final String? colo;
  final bool canUpload;
  const ServerStat(this.server, this.medianMs, this.sdMs, this.ok, this.tried,
      this.colo, this.canUpload);

  double get score => medianMs == null ? double.infinity : medianMs! + 2 * sdMs;
  double get cv => (medianMs == null || medianMs == 0) ? 1 : sdMs / medianMs!;

  /// local = موقع عراقي مؤكد · nearby = CDN قريب (غير مؤكد الموقع) · international.
  String get locality {
    if (server.scope != 'edge') return 'international';
    if (colo != null && iraqColos.contains(colo)) return 'local';
    if (colo == null && medianMs != null && medianMs! <= 30) return 'nearby';
    return 'international';
  }
}

class ServerPick {
  final ServerStat down;
  final DiagServer? up; // null = لا يوجد خادم رفع صالح
  final ServerStat? intl; // أفضل خادم دولي ثابت (إن اختلف عن down)
  final List<ServerStat> stats;
  const ServerPick(this.down, this.up, this.intl, this.stats);
}

class DiagEngine {
  static final cloudflare = DiagServer(
    'Cloudflare',
    (b) => 'https://speed.cloudflare.com/__down?bytes=$b',
    'https://speed.cloudflare.com/__up',
    scope: 'edge',
    region: 'CDN',
  );

  /// المرشحون؛ يُجرَّب كلٌّ منهم وقت الفحص ويُستبعد من لا يستجيب. (لم أتمكن من
  /// التحقق من توفرهم من بيئة التطوير؛ التحقق الفعلي يجري على جهاز المستخدم.)
  static final candidates = <DiagServer>[
    cloudflare,
    DiagServer(
      'CacheFly',
      (_) => 'https://cachefly.cachefly.net/100mb.test',
      null,
      rangeBased: true,
      scope: 'edge',
      fileBytes: 100000000,
      region: 'CDN',
    ),
    DiagServer(
      'Hetzner',
      (_) => 'https://fsn1-speed.hetzner.com/100MB.bin',
      null,
      rangeBased: true,
      fileBytes: 104857600,
      region: 'ألمانيا',
    ),
    DiagServer(
      'OVH',
      (_) => 'https://proof.ovh.net/files/100Mb.dat',
      null,
      rangeBased: true,
      fileBytes: 12500000,
      region: 'فرنسا',
    ),
    DiagServer(
      'Tele2',
      (_) => 'https://speedtest.tele2.net/100MB.zip',
      'https://speedtest.tele2.net/upload.php',
      rangeBased: true,
      fileBytes: 104857600,
      region: 'السويد',
    ),
  ];

  static String? _coloOf(Map<String, String> h) {
    final ray = h['cf-ray'];
    if (ray == null) return null;
    final i = ray.lastIndexOf('-');
    final c = i < 0 ? null : ray.substring(i + 1).toUpperCase();
    return (c != null && c.length >= 3 && c.length <= 4) ? c : null;
  }

  /// يقيس كل مرشح (5 طلبات، أول واحد إحماء)، ويفحص دعم الرفع بدفعة صغيرة.
  /// الاختيار: أقل (وسيط + 2×انحراف) بين من نجح 3 طلبات على الأقل.
  static Future<ServerPick?> pickServer(CancelToken t,
      {List<DiagServer>? servers}) async {
    final client = http.Client();
    t.onCancel(client.close);
    final stats = <ServerStat>[];
    try {
      await Future.wait((servers ?? candidates).map((s) async {
        final samples = <int>[];
        String? colo;
        for (var i = 0; i < 5 && !t.cancelled; i++) {
          final w = Stopwatch()..start();
          try {
            final req = http.Request('GET', s.downUri(1000));
            req.headers.addAll(s.downHeaders(1000));
            final resp =
                await client.send(req).timeout(const Duration(seconds: 3));
            await resp.stream.first.timeout(const Duration(seconds: 3));
            w.stop();
            if (resp.statusCode == 200 || resp.statusCode == 206) {
              colo ??= _coloOf(resp.headers);
              if (i >= 1) samples.add(w.elapsedMilliseconds);
            }
          } catch (_) {}
        }
        var canUp = false;
        if (s.upUrl != null && samples.length >= 3 && !t.cancelled) {
          try {
            final r = await client
                .post(Uri.parse(_bust(s.upUrl!)),
                    headers: {..._noCache, 'Content-Type': 'application/octet-stream'},
                    body: Uint8List.sublistView(_payload(), 0, 16000))
                .timeout(const Duration(seconds: 4));
            canUp = r.statusCode >= 200 && r.statusCode < 300;
          } catch (_) {}
        }
        if (samples.length >= 3) {
          final sorted = List<int>.of(samples)..sort();
          final med = sorted[sorted.length ~/ 2];
          final mean = samples.reduce((a, b) => a + b) / samples.length;
          final sd = math.sqrt(samples
                  .map((x) => (x - mean) * (x - mean))
                  .reduce((a, b) => a + b) /
              samples.length);
          stats.add(ServerStat(s, med, sd, samples.length, 5, colo, canUp));
        } else {
          stats.add(ServerStat(s, null, 0, samples.length, 5, colo, false));
        }
      }));
    } finally {
      client.close();
    }
    if (t.cancelled) return null;
    final good = stats.where((x) => x.medianMs != null).toList()
      ..sort((a, b) => a.score.compareTo(b.score));
    if (good.isEmpty) return null;
    final ups = good.where((x) => x.canUpload).toList();
    final down = good.first;
    final intl = good
        .where((x) => x.locality == 'international' && x.server != down.server)
        .firstOrNull;
    return ServerPick(
        down, ups.isEmpty ? null : ups.first.server, intl, stats);
  }

  // ───────────────────────── زمن الاستجابة ─────────────────────────

  /// زمن استجابة HTTPS (ليس ICMP): الزمن من إرسال الطلب حتى وصول أول بايت.
  /// أول عينتين للإحماء (TLS). فشل الطلب لا يُحسب «فقدان حزم» بل «طلب فاشل».
  static Future<LatencyResult?> latency(
      int n, CancelToken t, void Function(int ms)? onSample,
      {DiagServer? server}) async {
    final s = server ?? cloudflare;
    final client = http.Client();
    t.onCancel(client.close);
    final ok = <int>[];
    var failed = 0;
    try {
      for (var i = 0; i < n + 2; i++) {
        if (t.cancelled) return null;
        final w = Stopwatch()..start();
        try {
          final req = http.Request('GET', s.downUri(1000));
          req.headers.addAll(s.downHeaders(1000));
          final r = await client.send(req).timeout(const Duration(seconds: 3));
          await r.stream.first.timeout(const Duration(seconds: 3));
          w.stop();
          if (r.statusCode != 200 && r.statusCode != 206) {
            throw const FormatException();
          }
          if (i >= 2) {
            ok.add(w.elapsedMilliseconds);
            onSample?.call(w.elapsedMilliseconds);
          }
        } catch (_) {
          if (t.cancelled) return null;
          if (i >= 2) failed++;
        }
      }
    } finally {
      client.close();
    }
    if (ok.length < 3) return null;
    return LatencyResult.from(ok, failed);
  }

  // ───────────────────────── جلسات القياس: قفل وفحص المتبقي ─────────────────────────

  static Future<void> _tail = Future<void>.value();

  /// عدد اتصالات القياس (workers) الحيّة الآن عبر كل الجلسات. يجب أن يكون 0 بين جلستين.
  static int _live = 0;
  static int get liveConnections => _live;

  /// جلسة قياس واحدة فقط بكل لحظة: طلب ثانٍ ينتظر انتهاء الأولى وإغلاق كل اتصالاتها،
  /// فلا يتقاسمان الخط ولا تتداخل بايتات جلسة بجلسة.
  static Future<T> _exclusive<T>(Future<T> Function() body) {
    final prev = _tail;
    final c = Completer<void>();
    _tail = c.future;
    return prev.then((_) => body()).whenComplete(c.complete);
  }

  /// ينتظر (حتى 1.5 ث) توقف اتصالات الجلسة السابقة؛ يرجع عدد ما بقي حيّاً (0 = نظيف).
  static Future<int> _drain() async {
    final sw = Stopwatch()..start();
    while (_live > 0 && sw.elapsedMilliseconds < 1500) {
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
    return _live;
  }

  /// تحميل مع الانتقال لخادم بديل إن فشل الخادم المختار (لم يُنتج قياساً صالحاً).
  /// الترتيب: الخادم المختار ثم الأفضل التالي من نتائج الاختيار (حتى [maxTries]).
  static Future<TransferResult?> downloadWithFailover(ServerPick pick,
      ModeSpec m, CancelToken t, void Function(double mbps, int streams) onTick,
      {int maxTries = 3}) async {
    final order = <DiagServer>[
      pick.down.server,
      for (final x in (pick.stats.where((x) => x.medianMs != null).toList()
        ..sort((a, b) => a.score.compareTo(b.score))))
        if (x.server != pick.down.server) x.server,
    ];
    TransferResult? r;
    for (final s in order.take(maxTries)) {
      r = await download(s, m, t, onTick);
      if (t.cancelled || r != null) return r;
    }
    return r;
  }

  /// رفع مع خادم بديل (الخوادم التي ثبت دعمها للرفع فقط).
  static Future<TransferResult?> uploadWithFailover(ServerPick pick, ModeSpec m,
      CancelToken t, void Function(double mbps, int streams) onTick,
      {int maxTries = 2}) async {
    final first = pick.up;
    if (first == null) return null;
    final order = <DiagServer>[
      first,
      for (final x in (pick.stats.where((x) => x.canUpload).toList()
        ..sort((a, b) => a.score.compareTo(b.score))))
        if (x.server != first) x.server,
    ];
    TransferResult? r;
    for (final s in order.take(maxTries)) {
      r = await upload(s, m, t, onTick);
      if (t.cancelled || r != null) return r;
    }
    return r;
  }

  // ───────────────────────── نقل البيانات المتكيّف ─────────────────────────

  /// تحميل بعدة اتصالات متوازية تزداد تلقائياً ما دامت السرعة ترتفع.
  /// السرعة = (البايتات المستلمة فعلاً بعد الإحماء) ÷ (الزمن الفعلي بين أول وآخر بايت بعد الإحماء).
  static Future<TransferResult?> download(DiagServer s, ModeSpec m,
          CancelToken t, void Function(double mbps, int streams) onTick,
          {int? secs}) =>
      _exclusive(() => _downloadImpl(s, m, t, onTick, secs: secs));

  static Future<TransferResult?> _downloadImpl(DiagServer s, ModeSpec m,
      CancelToken t, void Function(double mbps, int streams) onTick,
      {int? secs}) async {
    if (t.cancelled) return null;
    final stale = await _drain();
    if (t.cancelled) return null;
    final client = http.Client();
    t.onCancel(client.close);
    final total = (secs ?? m.dlSecs) * 1000;
    final warm = math.min(2000, total ~/ 3);
    final sw = Stopwatch()..start();
    var bytes = 0;
    var bytesAtWarm = 0;
    var warmAtUs = -1;
    var lastByteUs = 0;
    var streams = 0;
    var failures = 0;
    var ended = false;
    var compressed = false;
    var truncated = 0;
    final live = <Future<void>>[];
    final series = <double>[];
    var lastBytes = 0;
    var lastMs = 0;
    var winMs = 0;
    var winBytes = 0;
    double prevWin = 0;

    Future<void> workerBody() async {
      streams++;
      final chunk = s.chunk;
      while (!ended && !t.cancelled) {
        try {
          final req = http.Request('GET', s.downUri(chunk));
          req.headers.addAll(s.downHeaders(chunk));
          final resp =
              await client.send(req).timeout(const Duration(seconds: 10));
          if (resp.statusCode != 200 && resp.statusCode != 206) {
            throw const FormatException();
          }
          final ce = (resp.headers['content-encoding'] ?? '').toLowerCase();
          if (ce.isNotEmpty && ce != 'identity') compressed = true;
          var got = 0;
          var broke = false;
          await for (final c in resp.stream) {
            if (ended || t.cancelled) {
              broke = true;
              break;
            }
            got += c.length;
            bytes += c.length;
            final us = sw.elapsedMicroseconds;
            lastByteUs = us;
            if (warmAtUs < 0 && us >= warm * 1000) {
              warmAtUs = us;
              bytesAtWarm = bytes;
            }
          }
          // الخادم أغلق الرد قبل اكتمال الطول المعلن: لا نعدّه قياساً سليماً.
          final cl = resp.contentLength;
          if (!broke && cl != null && cl > 0 && got < cl) truncated++;
        } catch (_) {
          if (ended || t.cancelled) return;
          failures++;
          if (failures > 8 && bytes == 0) return;
          await Future<void>.delayed(const Duration(milliseconds: 200));
        }
      }
    }

    Future<void> worker() async {
      _live++;
      try {
        await workerBody();
      } finally {
        _live--;
      }
    }

    for (var i = 0; i < m.startStreams; i++) {
      live.add(worker());
    }
    final done = Completer<void>();
    final timer = Timer.periodic(const Duration(milliseconds: 250), (tm) {
      final ms = sw.elapsedMilliseconds;
      final dt = ms - lastMs;
      if (dt <= 0) return;
      final inst = (bytes - lastBytes) * 8 / dt / 1000;
      lastBytes = bytes;
      lastMs = ms;
      if (warmAtUs >= 0) series.add(inst);
      onTick(inst, streams);
      // تكيّف: كل ~1.5 ثانية نقارن نافذة السرعة؛ إن ارتفعت نضيف اتصالين
      if (ms - winMs >= 1500) {
        final cur = (bytes - winBytes) * 8 / (ms - winMs) / 1000;
        if (prevWin > 0 && cur > prevWin * 1.12 && streams < m.maxStreams) {
          final add = math.min(2, m.maxStreams - streams);
          for (var i = 0; i < add; i++) {
            live.add(worker());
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
    client.close();
    // الجلسة لا تنتهي قبل توقف كل اتصالاتها: لا تتداخل مع القياس التالي.
    await Future.wait(live).timeout(const Duration(milliseconds: 1500),
        onTimeout: () => const <void>[]);
    if (t.cancelled) return null;
    final spanUs = lastByteUs - warmAtUs;
    if (warmAtUs < 0 || spanUs < 1000000 || bytes <= bytesAtWarm) return null;
    return TransferResult(
      mbps: (bytes - bytesAtWarm) * 8 / spanUs, // بت ÷ ميكروثانية = Mbps
      series: series,
      streams: streams,
      bytes: bytes,
      measuredMs: spanUs ~/ 1000,
      failures: failures,
      server: s.name,
      warnings: [
        if (compressed) 'compressed',
        if (truncated > 0) 'truncated',
        if (stale > 0) 'stale_connections',
      ],
    );
  }

  /// رفع بعدة اتصالات بحمولة عشوائية غير قابلة للضغط؛ حجم الدفعة يكبر إذا كانت سريعة.
  /// السرعة تُحسب من الدفعات المكتملة فقط وبين أول وآخر اكتمال بعد الإحماء.
  static Future<TransferResult?> upload(DiagServer s, ModeSpec m,
          CancelToken t, void Function(double mbps, int streams) onTick) =>
      _exclusive(() => _uploadImpl(s, m, t, onTick));

  static Future<TransferResult?> _uploadImpl(DiagServer s, ModeSpec m,
      CancelToken t, void Function(double mbps, int streams) onTick) async {
    final url = s.upUrl;
    if (url == null) return null;
    if (t.cancelled) return null;
    final stale = await _drain();
    if (t.cancelled) return null;
    final client = http.Client();
    t.onCancel(client.close);
    final total = m.ulSecs * 1000;
    final warm = math.min(2000, total ~/ 3);
    final sw = Stopwatch()..start();
    var sent = 0;
    var sentAtWarm = 0;
    var warmAtUs = -1;
    var lastDoneUs = 0;
    var streams = 0;
    var failures = 0;
    var ended = false;
    final live = <Future<void>>[];
    final marks = <List<num>>[]; // [زمن µs، مجموع البايتات المكتملة] بعد الإحماء
    var size = 128000;
    final series = <double>[];
    var lastSent = 0;
    var lastMs = 0;
    double prevWin = 0;
    var winMs = 0;
    var winSent = 0;
    final data = _payload();

    Future<void> workerBody() async {
      streams++;
      while (!ended && !t.cancelled) {
        final mySize = size;
        final w = Stopwatch()..start();
        try {
          final request = _ChunkedUpload(
              Uri.parse(_bust(url)), Uint8List.sublistView(data, 0, mySize))
            ..headers.addAll(
                {..._noCache, 'Content-Type': 'application/octet-stream'});
          final r = await client
              .send(request)
              .then(http.Response.fromStream)
              .timeout(const Duration(seconds: 15));
          if (r.statusCode < 200 || r.statusCode >= 300) {
            throw const FormatException();
          }
          if (t.cancelled) return;
          // تُحتسب الدفعة المكتملة حتى لو انتهت النافذة أثناءها: البايتات
          // «في الطريق» عند القطع كانت تُسقط فتخفض الرفع. لا نبدأ دفعة جديدة بعد القطع.
          sent += mySize;
          lastDoneUs = sw.elapsedMicroseconds;
          if (warmAtUs < 0 && lastDoneUs >= warm * 1000) {
            warmAtUs = lastDoneUs;
            sentAtWarm = sent;
          }
          if (warmAtUs >= 0) marks.add([lastDoneUs, sent]);
          if (ended) return;
          // حجم الدفعة التالية يتبع سرعة هذا الاتصال الفعلية (≈0.4 ث لكل دفعة):
          // دفعة أكبر من ذلك على خط بطيء تُدخل بايتات «في الطريق» بنافذة القياس فتضخّم الرفع.
          final secs = w.elapsedMicroseconds / 1e6;
          if (secs > 0) {
            final perStream = mySize / secs; // بايت/ث لهذا الاتصال
            size = (perStream * 0.4).round().clamp(64000, 4000000);
          }
        } catch (_) {
          if (ended || t.cancelled) return;
          failures++;
          if (size > 250000) size = 250000;
          if (failures > 8 && sent == 0) return;
          await Future<void>.delayed(const Duration(milliseconds: 200));
        }
      }
    }

    Future<void> worker() async {
      _live++;
      try {
        await workerBody();
      } finally {
        _live--;
      }
    }

    for (var i = 0; i < m.startStreams; i++) {
      live.add(worker());
    }
    final done = Completer<void>();
    final timer = Timer.periodic(const Duration(milliseconds: 250), (tm) {
      final ms = sw.elapsedMilliseconds;
      final dt = ms - lastMs;
      if (dt <= 0) return;
      final inst = (sent - lastSent) * 8 / dt / 1000;
      lastSent = sent;
      lastMs = ms;
      if (warmAtUs >= 0) series.add(inst);
      onTick(inst, streams);
      if (ms - winMs >= 1500) {
        final cur = (sent - winSent) * 8 / (ms - winMs) / 1000;
        if (prevWin > 0 && cur > prevWin * 1.12 && streams < m.maxStreams) {
          final add = math.min(2, m.maxStreams - streams);
          for (var i = 0; i < add; i++) {
            live.add(worker());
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
    // ننتظر الدفعات الجارية لتكتمل وتُحتسب قبل الإغلاق (بدل إسقاطها).
    await Future.wait(live).timeout(const Duration(milliseconds: 2500),
        onTimeout: () => const <void>[]);
    client.close();
    if (t.cancelled) return null;
    final spanUs = lastDoneUs - warmAtUs;
    if (warmAtUs < 0 || spanUs < 1000000 || sent <= sentAtWarm) return null;
    // الميل (انحدار خطي) للبايتات المكتملة مقابل زمن الاكتمال: لا يتأثر بالبايتات «في الطريق»
    // عند حدّي النافذة، بخلاف (آخر − أول)/المدة. يُستعمل عند توفر ≥6 نقاط وإلا الطريقة البسيطة.
    var mbps = (sent - sentAtWarm) * 8 / spanUs;
    if (marks.length >= 6) {
      final n = marks.length;
      final mx = marks.fold<double>(0, (a, m) => a + m[0]) / n;
      final my = marks.fold<double>(0, (a, m) => a + m[1]) / n;
      var sxy = 0.0, sxx = 0.0;
      for (final m in marks) {
        sxy += (m[0] - mx) * (m[1] - my);
        sxx += (m[0] - mx) * (m[0] - mx);
      }
      if (sxx > 0 && sxy > 0) mbps = sxy / sxx * 8; // بايت/µs ×8 = Mbps
    }
    return TransferResult(
      mbps: mbps,
      series: series,
      streams: streams,
      bytes: sent,
      measuredMs: spanUs ~/ 1000,
      failures: failures,
      server: s.name,
      // نقاط الاكتمال القليلة (<6) تعني أن الانحدار لم يُستعمل: القياس أقل موثوقية.
      warnings: [
        if (marks.length < 6) 'few_samples',
        if (stale > 0) 'stale_connections',
      ],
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

    // استعلام باسم فرعي عشوائي لا يوجد في أي كاش: يقيس رحلة الـDNS الفعلية (ردّ NXDOMAIN).
    int? cold;
    try {
      final w = Stopwatch()..start();
      try {
        await InternetAddress.lookup('dg${_rnd.nextInt(1 << 30)}.cloudflare.com')
            .timeout(const Duration(seconds: 3));
        cold = w.elapsedMilliseconds;
      } on SocketException {
        // فشل التحليل (NXDOMAIN) قبل انتهاء المهلة = ردّ حقيقي من الخادم
        if (w.elapsedMilliseconds < 2900) cold = w.elapsedMilliseconds;
      }
    } catch (_) {}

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
      dnsColdMs: cold,
      dnsFail: fail,
      dnsTotal: hosts.length,
      v4Ms: v4,
      v6Ms: v6,
    );
  }

  static String mapLink(List<ConnectivityResult> r) {
    if (r.contains(ConnectivityResult.wifi)) return 'wifi';
    if (r.contains(ConnectivityResult.ethernet)) return 'ethernet';
    if (r.contains(ConnectivityResult.mobile)) return 'mobile';
    if (r.isEmpty || r.every((x) => x == ConnectivityResult.none)) return 'none';
    return 'unknown';
  }

  /// نوع الاتصال الحالي: wifi / ethernet / mobile / none / unknown
  static Future<String> linkType() async {
    try {
      return mapLink(await Connectivity().checkConnectivity());
    } catch (_) {
      return 'unknown';
    }
  }
}

/// يراقب نوع الاتصال قبل الفحص وأثناءه وينبّه عند تغيّره.
class LinkWatch {
  final void Function(String from, String to) onChange;
  String start = 'unknown';
  String current = 'unknown';
  bool changed = false;
  StreamSubscription<List<ConnectivityResult>>? _sub;
  LinkWatch(this.onChange);

  Future<void> begin() async {
    start = current = await DiagEngine.linkType();
    try {
      _sub = Connectivity().onConnectivityChanged.listen((r) {
        final n = DiagEngine.mapLink(r);
        if (n != current) {
          final old = current;
          current = n;
          changed = true;
          onChange(old, n);
        }
      });
    } catch (_) {}
  }

  void end() {
    _sub?.cancel();
    _sub = null;
  }

  static String label(String l) => switch (l) {
        'wifi' => 'واي فاي',
        'ethernet' => 'كيبل',
        'mobile' => 'بيانات موبايل',
        'none' => 'بلا اتصال',
        _ => 'غير معروف',
      };
}

// ───────────────────────── سرعة الباقة من الـAPI ─────────────────────────

class PlanSpeedInfo {
  final double mbps;
  final String source; // اسم الحقل الرسمي أو «manual»
  const PlanSpeedInfo(this.mbps, this.source);
}

/// سرعة الباقة من حقول بيانات الاشتراك الرسمية فقط، ولا تُستنتج من اسم الباقة.
/// يُقبل الحقل فقط إذا كانت وحدته صريحة في اسمه (…Mbps / …Kbps / …Gbps)
/// أو كان كائناً فيه value و unit. غير ذلك يُرجع null (غير متاح).
class PlanSpeed {
  static final _name = RegExp(
      r'(speed|bandwidth|rate|download)', caseSensitive: false);

  static double? _num(dynamic v) {
    if (v is num) return v.toDouble();
    if (v is String) return double.tryParse(v.trim());
    return null;
  }

  static double? _toMbps(double v, String unit) {
    final u = unit.toLowerCase();
    double? m;
    if (u.contains('gbps') || u == 'gb/s') {
      m = v * 1000;
    } else if (u.contains('mbps') || u == 'mb/s') {
      m = v;
    } else if (u.contains('kbps') || u == 'kb/s') {
      m = v / 1000;
    }
    if (m == null || m < 1 || m > 20000) return null;
    return m;
  }

  static PlanSpeedInfo? fromPortal(Map<String, dynamic> row) {
    final maps = <String, Map>{
      'row': row,
      for (final k in const ['bundle', 'self', 'plan', 'service', 'profile'])
        if (row[k] is Map) k: row[k] as Map,
    };
    for (final e in maps.entries) {
      for (final f in e.value.entries) {
        final key = '${f.key}';
        if (!_name.hasMatch(key)) continue;
        final v = f.value;
        if (v is Map) {
          final n = _num(v['value']);
          final unit = '${v['unit'] ?? v['units'] ?? ''}';
          final m = n == null ? null : _toMbps(n, unit);
          if (m != null) return PlanSpeedInfo(m, '${e.key}.$key');
          continue;
        }
        final n = _num(v);
        if (n == null) continue;
        final m = _toMbps(n, key); // الوحدة يجب أن تكون ضمن اسم الحقل
        if (m != null) return PlanSpeedInfo(m, '${e.key}.$key');
      }
    }
    return null;
  }

  /// أسماء الحقول الرقمية المشابهة للسرعة في بيانات الاشتراك (للتشخيص فقط، بلا قيم حساسة).
  static List<String> candidates(Map<String, dynamic> row) {
    final out = <String>[];
    void scan(String p, Map m) {
      for (final f in m.entries) {
        final key = '${f.key}';
        if (_name.hasMatch(key)) {
          out.add('$p.$key=${f.value is Map ? 'object' : f.value}');
        }
      }
    }

    scan('row', row);
    for (final k in const ['bundle', 'self', 'plan', 'service', 'profile']) {
      if (row[k] is Map) scan(k, row[k] as Map);
    }
    return out;
  }
}

// ───────────────────────── النتائج ─────────────────────────

class LatencyResult {
  final List<int> samples;
  final int median;
  final int p95;
  final int jitter; // متوسط الفرق المطلق بين قياسين متتاليين
  final double stdDev;
  final int failed; // طلبات HTTPS فاشلة (ليست فقدان حزم)
  final int total;
  const LatencyResult(this.samples, this.median, this.p95, this.jitter,
      this.stdDev, this.failed, this.total);

  /// نسبة الطلبات الفاشلة. ليست فقدان حزم: فشل طلب HTTPS قد يكون من الخادم أو المهلة أو TLS.
  double get failPct => total == 0 ? 0 : failed * 100 / total;
  double get cv => median == 0 ? 1 : stdDev / median;

  factory LatencyResult.from(List<int> ok, int failed) {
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
    return LatencyResult(
        ok, med, p95, (j / (ok.length - 1)).round(), sd, failed, failed + ok.length);
  }
}

class TransferResult {
  final double mbps;
  final List<double> series;
  final int streams;
  final int bytes;
  final int measuredMs;
  final int failures;
  final String server;
  final List<String> warnings;
  const TransferResult({
    required this.mbps,
    required this.series,
    required this.streams,
    required this.bytes,
    required this.measuredMs,
    required this.failures,
    this.server = '',
    this.warnings = const [],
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
  final int? dnsMs; // مواقع شائعة (قد تكون مخزنة)
  final int? dnsColdMs; // اسم عشوائي غير مخزن
  final int dnsFail;
  final int dnsTotal;
  final int? v4Ms;
  final int? v6Ms;
  const StackReport({
    this.dnsMs,
    this.dnsColdMs,
    this.dnsFail = 0,
    this.dnsTotal = 0,
    this.v4Ms,
    this.v6Ms,
  });
  bool get v4 => v4Ms != null;
  bool get v6 => v6Ms != null;
}

// ───────────────────────── موثوقية القياس ─────────────────────────

/// موثوقية القياس من 5 عوامل، لكل منها 20 درجة، وكلها محسوبة من القياس نفسه:
/// عدد العينات · استقرار زمن الاستجابة · استقرار السرعة · استقرار الخادم · سلامة القياس.
class Confidence {
  final int score; // 0..100
  final String label;
  final List<String> notes;
  final Map<String, int> parts; // كل عامل من 20
  const Confidence(this.score, this.label, this.notes, this.parts);

  static int _scale(double ratio) => (ratio.clamp(0, 1) * 20).round();

  static Confidence compute({
    required ModeSpec mode,
    LatencyResult? lat,
    TransferResult? dl,
    TransferResult? ul,
    ServerStat? server,
    required String link,
    bool linkChanged = false,
  }) {
    final n = <String>[];
    final p = <String, int>{};

    // 1) عدد العينات والمدة
    final latR = lat == null ? 0.0 : lat.samples.length / mode.pingSamples;
    final needDl = math.max(1, mode.dlSecs - 2) * 1000;
    final needUl = math.max(1, mode.ulSecs - 2) * 1000;
    final dlR = dl == null ? 0.0 : dl.measuredMs / needDl;
    final ulR = ul == null ? 0.0 : ul.measuredMs / needUl;
    p['العينات'] = _scale(latR * 0.4 + dlR.clamp(0, 1) * 0.35 + ulR.clamp(0, 1) * 0.25);
    if (dl == null) n.add('لم يكتمل قياس التحميل.');
    if (ul == null) n.add('لم يكتمل قياس الرفع (أو ماكو خادم رفع شغّال).');
    if (lat == null) n.add('لم يكتمل قياس زمن الاستجابة.');
    if (dl != null && dlR < 0.8) n.add('مدة قياس التحميل قصيرة؛ الفحص الشامل أدق.');

    // 2) استقرار زمن الاستجابة
    if (lat == null) {
      p['استقرار الاستجابة'] = 0;
    } else {
      final cv = lat.cv;
      p['استقرار الاستجابة'] = cv < 0.25 ? 20 : (cv < 0.5 ? 13 : (cv < 1 ? 7 : 3));
      if (cv >= 0.5) n.add('زمن الاستجابة متذبذب بين العينات.');
    }

    // 3) استقرار السرعة
    int sp(TransferResult? r, double good, double ok) =>
        r == null ? 0 : (r.cv < good ? 10 : (r.cv < ok ? 6 : 2));
    p['استقرار السرعة'] = sp(dl, 0.2, 0.35) + sp(ul, 0.25, 0.45);
    if (dl != null && dl.cv >= 0.35) n.add('سرعة التحميل كانت متذبذبة أثناء الفحص.');
    if (ul != null && ul.cv >= 0.45) n.add('سرعة الرفع متذبذبة.');

    // 4) استقرار الخادم
    if (server == null || server.medianMs == null) {
      p['استقرار الخادم'] = 0;
      n.add('ماكو خادم قياس مستقر.');
    } else {
      var v = server.cv < 0.3 ? 20 : (server.cv < 0.6 ? 12 : 5);
      if ((dl?.failures ?? 0) > 3) {
        v = math.max(0, v - 8);
        n.add('فشلت عدة طلبات أثناء التحميل.');
      }
      p['استقرار الخادم'] = v;
    }

    // 5) سلامة القياس
    var integ = 20;
    if (dl?.warnings.contains('compressed') == true) {
      integ -= 12;
      n.add('الخادم ضغط الرد رغم طلب عدمه؛ قد تكون السرعة مبالغاً فيها.');
    }
    if (dl?.warnings.contains('truncated') == true) {
      integ -= 6;
      n.add('الخادم قطع بعض ردود التحميل قبل اكتمالها؛ دقة التحميل أقل.');
    }
    if ((dl?.warnings.contains('stale_connections') ?? false) ||
        (ul?.warnings.contains('stale_connections') ?? false)) {
      integ -= 6;
      n.add('بقيت اتصالات من قياس سابق وقت البدء؛ قد تتأثر النتيجة.');
    }
    if (ul?.warnings.contains('few_samples') == true) {
      integ -= 4;
      n.add('عدد دفعات الرفع المكتملة قليل؛ قياس الرفع تقريبي.');
    }
    if (lat != null && lat.failPct > 20) {
      integ -= 6;
      n.add('نسبة طلبات HTTPS الفاشلة مرتفعة (${lat.failPct.round()}%): ليست فقدان حزم لكنها تقلل الثقة.');
    }
    if (linkChanged) {
      integ = 0;
      n.add('تغيّر نوع الاتصال أثناء الفحص.');
    }
    p['سلامة القياس'] = integ.clamp(0, 20).toInt();

    var s = p.values.fold<int>(0, (a, b) => a + b);
    // بدون قياس التحميل (القياس الأساسي) لا تتجاوز الموثوقية 40 مهما كانت بقية العوامل
    if (dl == null) s = math.min(s, 40);
    if (link == 'mobile') {
      s = math.min(s, 35);
      n.add('الفحص تم عبر بيانات الموبايل ولا يمثل خط الألياف.');
    } else if (link == 'wifi') {
      n.add('الفحص عبر الواي فاي: قد يحدّ الواي فاي من السرعة، والأدق عبر كيبل.');
    }
    n.add('القياس مقابل خوادم على الإنترنت وليس سيرفر شركتك، وزمن الاستجابة HTTPS وليس ICMP.');
    s = s.clamp(0, 100).toInt();
    final label = s >= 80 ? 'عالية' : (s >= 55 ? 'متوسطة' : 'منخفضة');
    return Confidence(s, label, n, p);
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
  final double? httpFail; // نسبة طلبات HTTPS الفاشلة (ليست فقدان حزم)
  final double? localMbps, intlMbps; // سرعة الخادم المحلي المؤكد/القريب والدولي
  final int? loadedDown, loadedUp; // تأخير تحت الحمل
  final int sitesBlocked, sitesTotal;
  final StackReport? stack;
  final OnuReading? onu;
  final double? planMbps;
  final String link;
  final int? regionBestMs;
  final bool linkChanged;
  final Confidence confidence;
  const DiagInput({
    this.dl,
    this.ul,
    this.ping,
    this.jitter,
    this.httpFail,
    this.localMbps,
    this.intlMbps,
    this.linkChanged = false,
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
  final int? score; // null = قياسات غير كافية لإصدار درجة
  final String grade;
  final bool conclusive; // false = تشخيص أولي غير قطعي
  final List<String> limits; // أسباب عدم القطعية
  final Map<String, int?> parts; // اسم المكوّن → درجة 0..100 (null = لم يُقَس)
  final List<Finding> findings;
  final double? planRatio;

  /// الدرجة قبل تطبيق السقوف (المتوسط الموزون للمكوّنات المقاسة).
  final int? rawScore;

  /// سقوف سببتها مشاكل مؤكدة أو قياسات ناقصة؛ الدرجة النهائية = min(الخام، أصغر سقف).
  final List<ScoreCap> caps;

  /// أسباب مختصرة للدرجة النهائية بالترتيب (أهمها أولاً).
  final List<String> reasons;
  const DiagResult(this.score, this.grade, this.conclusive, this.limits,
      this.parts, this.findings, this.planRatio,
      {this.rawScore, this.caps = const [], this.reasons = const []});
}

class DiagAnalyzer {
  // أوزان واضحة؛ المكوّن غير المقاس يُستبعد وتُعاد معايرة الباقي.
  static const _w = {
    'السرعة': 30,
    'الاستجابة': 25,
    'الازدحام': 15,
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
        // بلا باقة مؤكدة لا مرجع للسرعة: لا نمنحها 100/100 (سقف 85).
        parts['السرعة'] = math.min(85, _lin(d.dl!, 3, 25));
      }
    } else {
      parts['السرعة'] = null;
    }

    // الاستجابة: ping + jitter + loss
    if (d.ping != null) {
      final p = _lin(d.ping!.toDouble(), 250, 40);
      final j = d.jitter == null ? 100 : _lin(d.jitter!.toDouble(), 80, 10);
      final l = d.httpFail == null ? 100 : _lin(d.httpFail!, 30, 0);
      parts['الاستجابة'] = ((p * 0.45) + (j * 0.35) + (l * 0.2)).round();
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
        final dnsRef = st.dnsColdMs ?? st.dnsMs;
        if (dnsRef != null) {
          sc -= ((100 - _lin(dnsRef.toDouble(), 400, 60)) * 0.4).round();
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
      final lvl = o.rxRating.$2;
      sc = lvl == 0 ? 100 : (lvl == 1 ? 55 : 15);
      // فئة غير مؤكدة أو حالة PON غير معروفة: معلومات ناقصة فلا 100/100 للألياف.
      if (!o.spec.confirmed || o.ponState == null) sc = math.min(sc, 85);
      if (o.ponState != null && !o.ponOnline) sc = math.min(sc, 20);
      if ((o.tempC ?? 0) > 75) sc -= 15;
      parts['الألياف'] = sc.clamp(0, 100).toInt();
    } else {
      parts['الألياف'] = null;
    }

    var acc = 0.0, den = 0.0;
    parts.forEach((k, v) {
      if (v == null) return;
      acc += v * _w[k]!;
      den += _w[k]!;
    });
    final rawScore = den == 0 ? 0 : (acc / den).round();
    final caps = _caps(d, parts, ratio);
    var capped = rawScore;
    for (final c in caps) {
      capped = math.min(capped, c.max);
    }
    // لا قطعية بدون قياسات كافية: السرعة + الاستجابة على الأقل وثقة معقولة ولا تغيّر في الاتصال.
    final limits = <String>[];
    if (d.dl == null) limits.add('لم يُقَس التحميل.');
    if (parts['الاستجابة'] == null) limits.add('لم يُقَس زمن الاستجابة.');
    if (d.confidence.score < 55) {
      limits.add('موثوقية القياس ${d.confidence.score}% (أقل من 55%).');
    }
    if (d.link == 'mobile') limits.add('الفحص تم عبر بيانات الموبايل.');
    if (d.linkChanged) limits.add('تغيّر نوع الاتصال أثناء الفحص.');
    final conclusive = limits.isEmpty && den >= 55;
    final int? score = den < 40 ? null : capped;
    final grade = score == null
        ? 'غير كافٍ'
        : !conclusive
            ? 'أولي'
            : score >= 85
            ? 'ممتاز'
            : score >= 70
                ? 'جيد'
                : score >= 50
                    ? 'مقبول'
                    : 'ضعيف';

    final f = <Finding>[];
    final cConf = d.confidence.score;
    final cap = conclusive ? 100 : 60;
    int conf(int base) =>
        math.min(math.min(base, cap), (cConf + 15).clamp(0, 100).toInt());

    if (d.link == 'mobile') {
      f.add(Finding(
          'external',
          'الفحص عبر بيانات الموبايل',
          'الجهاز غير متصل بواي فاي المشترك، فالنتائج لا تخص خط الألياف.',
          'اتصل بواي فاي المشترك (أو كيبل) وأعد الفحص.',
          95,
          2));
    }

    // ألياف: الحدود حسب فئة/موديل الجهاز المقروء، لا أرقام ثابتة لكل الأجهزة
    if (o != null) {
      final rx = o.rxDbm;
      final sp = o.spec;
      final tag = sp.confirmed ? '' : ' (على فئة ${sp.cls} المفترضة)';
      final fc = sp.confirmed ? 88 : 70;
      if (rx != null && rx < sp.sensitivity) {
        f.add(Finding(
            'fiber',
            'إشارة الألياف سيئة (${rx.toStringAsFixed(1)} dBm)$tag',
            'RX أقل من حد حساسية فئة ${sp.cls} (${sp.sensitivity.toStringAsFixed(0)} dBm): غالباً كيبل منثني أو موصل متّسخ أو توهين زائد/فات ضعيف.',
            'نظّف الموصل وتأكد من عدم انحناء الكيبل، وإن استمرت راجع فني الفات.',
            conf(fc),
            2));
      } else if (rx != null && rx < sp.sensitivity + 3) {
        f.add(Finding(
            'fiber',
            'إشارة الألياف ضعيفة (${rx.toStringAsFixed(1)} dBm)$tag',
            'الهامش أقل من 3 dB فوق حساسية الفئة وقد يسبب انقطاعات متقطعة مع الحرارة أو الاهتزاز.',
            'افحص الموصل والكيبل قبل أن تتدهور أكثر.',
            conf(fc - 13),
            1));
      } else if (rx != null && rx >= sp.overload) {
        f.add(Finding(
            'fiber',
            'إشارة الألياف قوية جداً (${rx.toStringAsFixed(1)} dBm)$tag',
            'تجاوزت حد التشبع لفئة ${sp.cls} (${sp.overload.toStringAsFixed(0)} dBm) وقد تسبب أخطاء.',
            'يُنصح بموهّن ضوئي (Attenuator) حسب توجيه الفني.',
            conf(fc - 18),
            1));
      }
      if (!sp.confirmed && rx != null) {
        f.add(Finding(
            'fiber',
            'فئة الجهاز غير مؤكدة',
            'لم أستطع تأكيد الفئة الضوئية للموديل ${o.model ?? 'غير معروف'}؛ التقييم مبني على ${sp.cls}.',
            'اختر الفئة الصحيحة من بطاقة الألياف إن كنت تعرفها.',
            90,
            0));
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

    final fiberOk = o?.rxDbm == null || o!.rxRating.$2 == 0;

    // طلبات HTTPS الفاشلة: ليست فقدان حزم، ولا تُنسب لسبب محدد بدون أدلة إضافية
    if (d.httpFail != null && d.httpFail! >= 20) {
      f.add(Finding(
          'external',
          'طلبات الفحص الفاشلة ${d.httpFail!.toStringAsFixed(0)}%',
          'فشل طلبات HTTPS (مهلة/اتصال) لا يعني فقدان حزم بالضرورة؛ قد يكون من الخادم أو الشبكة أو الواي فاي.',
          d.link == 'wifi'
              ? 'كرر الفحص بكيبل مباشر لعزل الواي فاي.'
              : 'كرر الفحص في وقت آخر؛ إن تكرر راجع المزود.',
          conf(50),
          1));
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
              'الواي فاي غالباً هو العنق: الألياف سليمة وماكو شي يدل على خلل بالخط.',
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

    // محلي مقابل دولي
    if (d.localMbps != null && d.intlMbps != null && d.localMbps! > 0) {
      final r = d.intlMbps! / d.localMbps!;
      if (r < 0.5) {
        f.add(Finding(
            'external',
            'الاتصال الدولي أبطأ من المحلي (${d.intlMbps!.toStringAsFixed(0)} مقابل ${d.localMbps!.toStringAsFixed(0)} Mbps)',
            'الخط نفسه قادر على سرعة أعلى، والبطء عند المسارات الدولية (سعة خارجية أو مسار المزود).',
            'لا حل من جهتك؛ سجّل الأرقام للمزود إن أثّر على الخدمات الخارجية.',
            conf(55),
            1));
      }
    }

    // Bufferbloat
    final bl = d.bloat;
    if (bl != null && bl >= 150) {
      f.add(Finding(
          'congestion',
          'ازدحام: التأخير يرتفع $bl ms تحت الحمل',
          'التأخير يزيد كثير لما الخط ينضغط (Bufferbloat). السبب قد يكون بالراوتر أو الواي فاي أو مسار الشبكة أو جهة أخرى، وما نگدر نجزم بواحد منها من هذا الفحص.',
          'أعد الفحص بكيبل مباشر إن أمكن. وإذا الراوتر يدعم SQM/QoS جرّب تفعيله، أو حدّد السرعة تجريبياً أقل بـ5–10% ثم أعد القياس. ما ننفّذ أي تغيير على الراوتر تلقائياً.',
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
            'ماكو وصول IPv4 مباشر',
            'ما نجح الاتصال بعنوان خارجي مباشر.',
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

    // عند عدم كفاية القياسات: لا ننسب السبب لراوتر/واي فاي/ازدحام/باقة
    var out = f;
    if (!conclusive) {
      out = f
          .where((x) => const {'external', 'dns', 'fiber'}.contains(x.area))
          .toList();
      out.insert(
          0,
          Finding(
              'external',
              'لا يمكن إصدار تشخيص قطعي',
              limits.isEmpty
                  ? 'القياسات المتاحة لا تغطي مكونات كافية.'
                  : limits.join(' '),
              'أعد الفحص (يُفضّل الشامل) على واي فاي مستقر أو كيبل.',
              90,
              1));
    }
    out.sort((a, b) {
      final s = b.severity.compareTo(a.severity);
      return s != 0 ? s : b.confidence.compareTo(a.confidence);
    });
    if (conclusive && out.where((x) => x.severity >= 1).isEmpty && den > 0) {
      out.insert(
          0,
          Finding('plan', 'ماكو مشكلة واضحة',
              'القياسات ضمن الحدود الطبيعية.', 'لا إجراء مطلوب.',
              conf(75), 0));
    }
    final reasons = <String>[
      for (final c in caps)
        if (score != null && c.max < rawScore) c.reason,
    ];
    return DiagResult(score, grade, conclusive, limits, parts, out, ratio,
        rawScore: den < 40 ? null : rawScore, caps: caps, reasons: reasons);
  }

  /// سقوف الدرجة العامة: قواعد صريحة قابلة للاختبار. السرعة العالية لا تُخفي مشكلة استقرار،
  /// والقياس المفقود لا يُعتبر ممتازاً (ممتاز يتطلب قياس السرعة والاستجابة والازدحام معاً).
  static List<ScoreCap> _caps(DiagInput d, Map<String, int?> parts, double? ratio) {
    final c = <ScoreCap>[];
    final bloat = BloatReport(
        baseline: d.ping, loadedDown: d.loadedDown, loadedUp: d.loadedUp);
    final wd = bloat.worstDelta;
    if (wd != null) {
      if (bloat.critical) {
        c.add(ScoreCap(60, 'ازدحام شديد تحت الحمل: التأخير يرتفع +${wd}ms.'));
      } else if (bloat.grade == BloatGrade.d) {
        c.add(ScoreCap(70, 'ازدحام واضح تحت الحمل: التأخير يرتفع +${wd}ms.'));
      } else if (bloat.grade == BloatGrade.c) {
        c.add(ScoreCap(85, 'ازدحام متوسط تحت الحمل: +${wd}ms.'));
      }
    } else if (d.dl != null) {
      c.add(const ScoreCap(84, 'التأخير تحت الحمل ما اتقاس، فما يصير التقييم ممتاز.'));
    }
    if ((d.jitter ?? 0) > 40) c.add(ScoreCap(75, 'تذبذب مرتفع (${d.jitter}ms).'));
    if ((d.ping ?? 0) > 150) c.add(ScoreCap(70, 'استجابة بطيئة (${d.ping}ms).'));
    final o = d.onu;
    if (o != null && o.rxDbm != null) {
      if (o.rxRating.$2 == 2 || (o.ponState != null && !o.ponOnline)) {
        c.add(const ScoreCap(50, 'مشكلة مؤكدة بالإشارة الضوئية أو تسجيل الـPON.'));
      } else if (o.rxRating.$2 == 1) {
        c.add(const ScoreCap(80, 'الإشارة الضوئية ضعيفة أو قريبة من الحد.'));
      }
    }
    if (ratio != null) {
      if (ratio < 0.6) {
        c.add(const ScoreCap(60, 'السرعة أقل من 60% من الباقة.'));
      } else if (ratio < 0.85) {
        c.add(const ScoreCap(85, 'السرعة أقل من 85% من الباقة.'));
      }
    }
    final st = d.stack;
    if (st != null && (st.dnsFail >= 2 || !st.v4)) {
      c.add(const ScoreCap(75, 'مشكلة DNS أو وصول IPv4.'));
    }
    if (d.confidence.score < 55) {
      c.add(const ScoreCap(70, 'موثوقية القياس منخفضة.'));
    }
    return c;
  }
}
