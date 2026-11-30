import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart' hide TextDirection;
import 'package:share_plus/share_plus.dart';

import '../services/app_state.dart';
import '../services/net_probe.dart';

enum _Phase { idle, ping, sites, download, upload, done }

const _bg = Color(0xFFF4F6FB);
const _ink = Color(0xFF0F172A);
const _muted = Color(0xFF94A3B8);
const _blue = Color(0xFF2F6BFF);
const _violet = Color(0xFF8B5CF6);
const _teal = Color(0xFF14B8A6);
const _amber = Color(0xFFF59E0B);
const _red = Color(0xFFEF4444);
const _green = Color(0xFF16A34A);

class SpeedTestScreen extends StatefulWidget {
  const SpeedTestScreen({super.key});
  @override
  State<SpeedTestScreen> createState() => _SpeedTestScreenState();
}

class _SpeedTestScreenState extends State<SpeedTestScreen>
    with SingleTickerProviderStateMixin {
  _Phase _phase = _Phase.idle;
  double? _download;
  double? _upload;
  int? _latency;
  int? _jitter;
  double? _loss;
  double _dataMb = 0;
  double _liveSpeed = 0;
  final List<double> _samples = [];
  final List<double> _pings = [];
  List<SiteResult> _sites = const [];
  List<RegionResult> _regions = const [];
  int? _loadedDown;
  int? _loadedUp;
  LoadProbe? _probe;
  List<double> _dlSeries = const [];
  List<double> _ulSeries = const [];
  int _lastSampleMs = 0;
  DateTime? _finishedAt;
  String? _error;
  bool _cancel = false;
  http.Client? _client;

  OnuReading? _onu;
  bool _onuLoading = false;
  String? _onuErr;

  late final AnimationController _anim = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1200),
  )..repeat();

  bool get _running =>
      _phase == _Phase.ping ||
      _phase == _Phase.sites ||
      _phase == _Phase.download ||
      _phase == _Phase.upload;

  @override
  void dispose() {
    _cancel = true;
    _client?.close();
    _anim.dispose();
    super.dispose();
  }

  void _set(VoidCallback f) {
    if (mounted) setState(f);
  }

  Future<void> _run() async {
    if (_running) return;
    _cancel = false;
    _set(() {
      _phase = _Phase.ping;
      _download = null;
      _upload = null;
      _latency = null;
      _jitter = null;
      _loss = null;
      _pings.clear();
      _sites = const [];
      _regions = const [];
      _loadedDown = null;
      _loadedUp = null;
      _dlSeries = const [];
      _ulSeries = const [];
      _dataMb = 0;
      _liveSpeed = 0;
      _samples.clear();
      _lastSampleMs = 0;
      _error = null;
    });
    final client = http.Client();
    _client = client;
    try {
      // 1) الاتصال: 14 قياس (أول اثنين للإحماء)، مع حساب فقدان الحزم
      final all = <int>[];
      var lost = 0;
      for (var i = 0; i < 14; i++) {
        if (_cancel) return;
        final w = Stopwatch()..start();
        try {
          final r = await client
              .get(Uri.parse('https://speed.cloudflare.com/__down?bytes=1000'))
              .timeout(const Duration(seconds: 3));
          w.stop();
          if (r.statusCode != 200) throw const FormatException();
          if (i >= 2) {
            all.add(w.elapsedMilliseconds);
            _set(() => _pings.add(w.elapsedMilliseconds.toDouble()));
          }
        } catch (_) {
          if (_cancel) return;
          if (i >= 2) lost++;
        }
        _dataMb += 0.001;
      }
      if (all.length < 3) throw const FormatException();
      final seq = List<int>.from(all);
      final sorted = List<int>.from(all)..sort();
      final median = sorted[sorted.length ~/ 2];
      var jit = 0.0;
      for (var i = 1; i < seq.length; i++) {
        jit += (seq[i] - seq[i - 1]).abs();
      }
      _set(() {
        _latency = median;
        _jitter = (jit / (seq.length - 1)).round();
        _loss = lost * 100 / (lost + all.length);
        _phase = _Phase.sites;
      });

      // 2) المواقع: فحص توافر وزمن 10 مواقع بالتوازي
      final res = await Future.wait(
          [for (final s in NetProbe.sites) NetProbe.probe(s.$1, s.$2)]);
      if (_cancel) return;
      final regs = await Future.wait([
        for (final r in NetProbe.regions) NetProbe.region(r.$1, r.$2)
      ]);
      if (_cancel) return;
      _set(() {
        _sites = res;
        _regions = regs;
        _phase = _Phase.download;
      });

      // 3) التحميل: 4 اتصالات متوازية، 10 ثوانٍ، وتُهمل أول ثانيتين (بداية الاتصال)
      const streams = 4;
      const warmMs = 2000;
      const totalMs = 10000;
      const downloadBytes = 25000000;
      _probe = LoadProbe()..start();
      final dw = Stopwatch()..start();
      var got = 0;
      var gotAtWarm = 0;
      int? warmAt;
      var lastUi = 0;
      var endMs = 0;
      Future<void> dWorker() async {
        while (dw.elapsedMilliseconds < totalMs && !_cancel) {
          final streamed = await client
              .send(http.Request(
                  'GET',
                  Uri.parse(
                      'https://speed.cloudflare.com/__down?bytes=$downloadBytes')))
              .timeout(const Duration(seconds: 30));
          if (streamed.statusCode != 200) throw const FormatException();
          await for (final chunk in streamed.stream) {
            if (_cancel) return;
            got += chunk.length;
            final ms = dw.elapsedMilliseconds;
            if (warmAt == null && ms >= warmMs) {
              warmAt = ms;
              gotAtWarm = got;
            }
            endMs = ms;
            if (ms - lastUi >= 60) {
              lastUi = ms;
              final w = warmAt;
              final v = (w != null && ms > w)
                  ? (got - gotAtWarm) * 8 / (ms - w) / 1000
                  : got * 8 / (ms == 0 ? 1 : ms) / 1000;
              _set(() {
                _download = v;
                _liveSpeed = v;
                if (ms - _lastSampleMs >= 120) {
                  _lastSampleMs = ms;
                  _samples.add(v);
                }
              });
            }
            if (ms >= totalMs) break;
          }
        }
      }

      await Future.wait(List.generate(streams, (_) => dWorker()));
      _loadedDown = _probe?.stop();
      dw.stop();
      if (_cancel) return;
      _dataMb += got / 1e6;
      final dWarm = warmAt;
      final dFinal = (dWarm != null && endMs > dWarm)
          ? (got - gotAtWarm) * 8 / (endMs - dWarm) / 1000
          : got * 8 / (endMs == 0 ? 1 : endMs) / 1000;
      _set(() {
        _dlSeries = List.of(_samples);
        _download = dFinal;
        _liveSpeed = 0;
        _samples.clear();
        _phase = _Phase.upload;
      });

      // 4) الرفع: 4 اتصالات متوازية بدفعات 1MB، وتُهمل أول ثانيتين
      var payload = Uint8List(1000000);
      var upFails = 0;
      _probe = LoadProbe()..start();
      final uw = Stopwatch()..start();
      var sent = 0;
      var sentAtWarm = 0;
      int? uWarmAt;
      var lastDone = 0;
      Future<void> uWorker() async {
        while (uw.elapsedMilliseconds < totalMs && !_cancel) {
          final size = payload.length;
          try {
            final up = await client
                .post(Uri.parse('https://speed.cloudflare.com/__up'),
                    body: payload)
                .timeout(const Duration(seconds: 15));
            if (up.statusCode < 200 || up.statusCode >= 300) {
              throw const FormatException();
            }
          } catch (_) {
            // فشل طلب واحد لا يُفشل الفحص: نصغّر الدفعة ونعيد المحاولة
            upFails++;
            if (_cancel) return;
            if (sent == 0 && upFails >= 6) rethrow;
            if (size > 250000) payload = Uint8List(250000);
            await Future.delayed(const Duration(milliseconds: 150));
            continue;
          }
          sent += size;
          final ms = uw.elapsedMilliseconds;
          lastDone = ms;
          if (uWarmAt == null && ms >= warmMs) {
            uWarmAt = ms;
            sentAtWarm = sent;
          }
          final w = uWarmAt;
          final v = (w != null && ms > w)
              ? (sent - sentAtWarm) * 8 / (ms - w) / 1000
              : sent * 8 / (ms == 0 ? 1 : ms) / 1000;
          _set(() {
            _upload = v;
            _liveSpeed = v;
            _samples.add(v);
          });
        }
      }

      await Future.wait(List.generate(streams, (_) => uWorker()));
      _loadedUp = _probe?.stop();
      uw.stop();
      if (_cancel) return;
      _dataMb += sent / 1e6;
      final uWarm = uWarmAt;
      final uFinal = (uWarm != null && lastDone > uWarm)
          ? (sent - sentAtWarm) * 8 / (lastDone - uWarm) / 1000
          : sent * 8 / (lastDone == 0 ? 1 : lastDone) / 1000;
      _set(() {
        _ulSeries = List.of(_samples);
        _upload = uFinal;
        _liveSpeed = 0;
        _finishedAt = DateTime.now();
        _phase = _Phase.done;
      });
    } catch (_) {
      if (!_cancel) {
        _set(() {
          _error =
              'تعذر إكمال الفحص؛ قد يحجب مزود الخدمة خادم القياس. جرّب مجدداً.';
          _phase = _Phase.idle;
        });
      }
    } finally {
      _probe?.stop();
      client.close();
      if (identical(_client, client)) _client = null;
      if (_cancel) _set(() => _phase = _Phase.idle);
    }
  }

  void _stop() {
    _cancel = true;
    _client?.close();
    _set(() => _phase = _Phase.idle);
  }


  // ───────── ONU ─────────
  String get _onuIp {
    final v = '${AppState.i.settings['onuIp'] ?? ''}'.trim();
    return v.isEmpty ? OnuReader.host : v;
  }

  Future<void> _editOnuIp() async {
    final ctl = TextEditingController(text: _onuIp);
    final v = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('عنوان جهاز الألياف'),
        content: TextField(
          controller: ctl,
          keyboardType: TextInputType.number,
          textDirection: TextDirection.ltr,
          decoration: const InputDecoration(hintText: '192.168.100.1'),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(d), child: const Text('إلغاء')),
          FilledButton(
              onPressed: () => Navigator.pop(d, ctl.text.trim()),
              child: const Text('حفظ')),
        ],
      ),
    );
    if (v == null) return;
    await AppState.i.setSetting('onuIp', v == OnuReader.host ? '' : v);
    if (mounted) setState(() {});
  }

  Future<void> _readOnu() async {
    if (_onuLoading) return;
    _set(() {
      _onuLoading = true;
      _onuErr = null;
    });
    try {
      final r = await OnuReader.read(ip: _onuIp);
      _set(() => _onu = r);
    } catch (_) {
      _set(() => _onuErr =
          'تعذّر قراءة الجهاز. تأكد أنك متصل بواي فاي المشترك (وليس بيانات الموبايل)، وقد لا يدعم هذا الموديل القراءة.');
    } finally {
      _set(() => _onuLoading = false);
    }
  }

  // ───────── التقييم ─────────
  (String, Color) _fit(bool good, bool ok) =>
      good ? ('يناسب', _green) : (ok ? ('مقبول', _amber) : ('لا يناسب', _red));

  List<(String, IconData, (String, Color))> _suits() {
    final d = _download ?? 0, u = _upload ?? 0;
    final p = _latency ?? 999, j = _jitter ?? 999, l = _loss ?? 100;
    return [
      ('فيديو 4K', Icons.live_tv_rounded, _fit(d >= 25 && l < 2, d >= 15)),
      (
        'مكالمات فيديو',
        Icons.videocam_rounded,
        _fit(u >= 3 && p <= 100 && j <= 30 && l < 1.5, u >= 1.5 && p <= 200)
      ),
      (
        'تصفح وتواصل',
        Icons.public_rounded,
        _fit(d >= 5 && p <= 150, d >= 2)
      ),
      (
        'ألعاب أونلاين',
        Icons.sports_esports_rounded,
        _fit(p <= 60 && j <= 20 && l < 1, p <= 100 && l < 3)
      ),
    ];
  }

  (String, Color) _rateSpeed(double? v) {
    if (v == null) return ('—', _muted);
    if (v >= 50) return ('ممتاز', _green);
    if (v >= 20) return ('جيد جداً', _green);
    if (v >= 8) return ('مقبول', _amber);
    return ('ضعيف', _red);
  }

  (String, Color) _ratePing(int? v) {
    if (v == null) return ('—', _muted);
    if (v <= 50) return ('جيد جداً', _green);
    if (v <= 100) return ('جيد', _green);
    if (v <= 200) return ('مقبول', _amber);
    return ('ضعيف', _red);
  }

  (String, Color) _rateJitter(int? v) {
    if (v == null) return ('—', _muted);
    if (v <= 15) return ('مستقر', _green);
    if (v <= 40) return ('مقبول', _amber);
    return ('متذبذب', _red);
  }

  (String, Color) _rateLoss(double? v) {
    if (v == null) return ('—', _muted);
    if (v == 0) return ('لا يوجد', _green);
    if (v < 2) return ('قليل', _amber);
    return ('مرتفع', _red);
  }

  String _report() {
    final t = DateFormat('yyyy/MM/dd HH:mm', 'en')
        .format(_finishedAt ?? DateTime.now());
    final blocked = _sites.where((s) => s.blocked).map((s) => s.name).toList();
    final suits = _suits();
    return [
      'تقرير فحص الإنترنت',
      t,
      '',
      'التحميل: ${_fmt(_download)} Mbps',
      'الرفع: ${_fmt(_upload)} Mbps',
      'التأخير: ${_latency ?? '--'} ms',
      'التذبذب: ${_jitter ?? '--'} ms',
      'فقدان الحزم: ${_loss == null ? '--' : _loss!.toStringAsFixed(0)}%',
      '',
      if (_sites.isNotEmpty)
        blocked.isEmpty
            ? 'المواقع: كلها تعمل'
            : 'مواقع لا تعمل: ${blocked.join('، ')}',
      'مناسب لـ: ${suits.where((s) => s.$3.$1 == 'يناسب').map((s) => s.$1).join('، ')}',
      if (_onu?.rxDbm != null)
        'إشارة الألياف RX: ${_onu!.rxDbm} dBm (${_onu!.rxRating.$1})',
    ].join('\n');
  }

  String _fmt(double? v) => v == null ? '--' : v.toStringAsFixed(1);

  // ───────── الواجهة ─────────
  @override
  Widget build(BuildContext context) {
    return Container(
      color: _bg,
      child: SafeArea(
        top: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(14, 8, 14, 128),
          children: [
            _gauge(),
            _stages(),
            const SizedBox(height: 12),
            _mainButton(),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(_error!,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: _red, fontSize: 12)),
              ),
            if (_phase == _Phase.done) ..._results(),
            const SizedBox(height: 16),
            _onuCard(),
          ],
        ),
      ),
    );
  }

  Widget _card({required Widget child, EdgeInsets? pad, Color? color}) =>
      Container(
        padding: pad ?? const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: color ?? Colors.white,
          borderRadius: BorderRadius.circular(20),
          boxShadow: const [
            BoxShadow(
                color: Color(0x0F0F172A), blurRadius: 14, offset: Offset(0, 4))
          ],
        ),
        child: child,
      );

  Color get _phaseColor => switch (_phase) {
        _Phase.ping => _amber,
        _Phase.sites => _teal,
        _Phase.upload => _violet,
        _ => _blue,
      };

  Widget _gauge() {
    final isPing = _phase == _Phase.ping;
    final value = switch (_phase) {
      _Phase.ping => _pings.isEmpty ? 0.0 : _pings.last,
      _Phase.download || _Phase.upload => _liveSpeed,
      _Phase.done => _download ?? 0,
      _ => 0.0,
    };
    final bp = isPing ? _pingTicks : _speedTicks;
    final frac = _mapTick(value, bp);
    final label = switch (_phase) {
      _Phase.ping => 'اختبار الاتصال',
      _Phase.sites => 'فحص المواقع',
      _Phase.download => 'جاري التحميل',
      _Phase.upload => 'جاري الرفع',
      _Phase.done => 'اكتمل الفحص · التحميل',
      _ => 'جاهز للفحص',
    };
    final text = _phase == _Phase.sites
        ? '…'
        : (_phase == _Phase.idle ? '0' : value.toStringAsFixed(value >= 100 ? 0 : 1));
    return SizedBox(
      height: 270,
      child: Stack(alignment: Alignment.center, children: [
        Positioned.fill(
          child: TweenAnimationBuilder<double>(
            tween: Tween(end: frac),
            duration: const Duration(milliseconds: 250),
            builder: (_, f, __) => CustomPaint(
                painter: _ArcPainter(f, _phaseColor, bp)),
          ),
        ),
        Column(mainAxisSize: MainAxisSize.min, children: [
          Text(label,
              style: TextStyle(
                  color: _phaseColor,
                  fontSize: 13,
                  fontWeight: FontWeight.w800)),
          const SizedBox(height: 4),
          Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Text(text,
                    style: const TextStyle(
                        color: _ink,
                        fontSize: 58,
                        fontWeight: FontWeight.w900,
                        height: 1.1)),
                const SizedBox(width: 4),
                Text(isPing ? 'ms' : 'Mbps',
                    style: const TextStyle(color: _muted, fontSize: 14)),
              ]),
          const SizedBox(height: 6),
          SizedBox(
            width: 150,
            height: 34,
            child: _samples.length > 2 &&
                    (_phase == _Phase.download || _phase == _Phase.upload)
                ? CustomPaint(painter: _SparkPainter(_samples, _phaseColor))
                : null,
          ),
        ]),
      ]),
    );
  }

  Widget _stage(String title, IconData icon, _Phase p, String? value) {
    final order = [_Phase.ping, _Phase.sites, _Phase.download, _Phase.upload];
    final cur = _phase == _Phase.done ? 99 : order.indexOf(_phase);
    final me = order.indexOf(p);
    final done = value != null && (cur > me);
    final active = _phase == p;
    final c = done ? _green : (active ? _phaseColor : _muted);
    return Expanded(
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 3),
        padding: const EdgeInsets.symmetric(vertical: 10),
        decoration: BoxDecoration(
          color: active ? c.withOpacity(.1) : Colors.white,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
              color: active || done ? c.withOpacity(.7) : const Color(0xFFE2E8F0)),
        ),
        child: Column(children: [
          Icon(done ? Icons.check_circle_rounded : icon, color: c, size: 22),
          const SizedBox(height: 4),
          Text(title,
              style: const TextStyle(
                  color: _ink, fontSize: 11, fontWeight: FontWeight.w700)),
          Text(value ?? '—',
              style: TextStyle(color: c, fontSize: 10.5)),
        ]),
      ),
    );
  }

  Widget _stages() => Row(children: [
        _stage('التحميل', Icons.arrow_downward_rounded, _Phase.download,
            _download == null ? null : '${_fmt(_download)} Mbps'),
        _stage('الرفع', Icons.arrow_upward_rounded, _Phase.upload,
            _upload == null ? null : '${_fmt(_upload)} Mbps'),
        _stage('المواقع', Icons.public_rounded, _Phase.sites,
            _sites.isEmpty
                ? null
                : '${_sites.where((s) => !s.blocked).length}/${_sites.length}'),
        _stage('الاتصال', Icons.cloud_outlined, _Phase.ping,
            _latency == null ? null : '$_latency ms'),
      ]);

  Widget _mainButton() => _running
      ? SizedBox(
          height: 52,
          child: OutlinedButton.icon(
            onPressed: _stop,
            icon: const Icon(Icons.stop_rounded),
            label: const Text('إيقاف الفحص'),
            style: OutlinedButton.styleFrom(
              foregroundColor: _red,
              backgroundColor: const Color(0xFFFEE2E2),
              side: const BorderSide(color: Color(0xFFFCA5A5)),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16)),
            ),
          ),
        )
      : SizedBox(
          height: 52,
          child: FilledButton.icon(
            onPressed: _run,
            icon: Icon(_phase == _Phase.done
                ? Icons.refresh_rounded
                : Icons.speed_rounded),
            label: Text(_phase == _Phase.done ? 'إعادة الفحص' : 'ابدأ الفحص'),
            style: FilledButton.styleFrom(
              backgroundColor: _blue,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16)),
            ),
          ),
        );

  Widget _chip(String t, Color c) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
            color: c.withOpacity(.12),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: c.withOpacity(.5))),
        child: Text(t,
            style: TextStyle(
                color: c, fontSize: 11.5, fontWeight: FontWeight.w800)),
      );

  Widget _title(String t) => Padding(
        padding: const EdgeInsets.only(top: 18, bottom: 8),
        child: Text(t,
            textAlign: TextAlign.right,
            style: const TextStyle(
                color: _ink, fontSize: 16, fontWeight: FontWeight.w900)),
      );

  Widget _badge((String, Color) r) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(
            color: r.$2.withOpacity(.14),
            borderRadius: BorderRadius.circular(8)),
        child: Text(r.$1,
            style: TextStyle(
                color: r.$2, fontSize: 10.5, fontWeight: FontWeight.w800)),
      );

  Widget _metricCard(String label, String value, String unit,
          (String, Color) rate, List<double> spark, Color color) =>
      Expanded(
        child: _card(
          child: Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Text(label, style: const TextStyle(color: _muted, fontSize: 12)),
            const SizedBox(height: 2),
            Row(
                mainAxisAlignment: MainAxisAlignment.end,
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  Text(unit, style: const TextStyle(color: _muted, fontSize: 11)),
                  const SizedBox(width: 3),
                  Text(value,
                      style: const TextStyle(
                          color: _ink,
                          fontSize: 26,
                          fontWeight: FontWeight.w900)),
                ]),
            const SizedBox(height: 4),
            _badge(rate),
            const SizedBox(height: 6),
            SizedBox(
                height: 30,
                width: double.infinity,
                child: spark.length > 2
                    ? CustomPaint(painter: _SparkPainter(spark, color))
                    : null),
          ]),
        ),
      );

  List<Widget> _results() {
    final timeText = _finishedAt == null
        ? '—'
        : DateFormat('HH:mm', 'en').format(_finishedAt!);
    final suits = _suits();
    return [
      _title('نتيجة الفحص'),
      Row(children: [
        Expanded(
          child: _card(
            color: _blue,
            child: _speedBig('Download', _download, Icons.arrow_downward_rounded,
                _dlSeries, true),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: _card(
            child: _speedBig(
                'Upload', _upload, Icons.arrow_upward_rounded, _ulSeries, false),
          ),
        ),
      ]),
      const SizedBox(height: 10),
      Row(children: [
        _metricCard('التأخير', '${_latency ?? '--'}', 'ms', _ratePing(_latency),
            _pings, _blue),
        const SizedBox(width: 10),
        _metricCard(
            'التذبذب',
            '${_jitter ?? '--'}',
            'ms',
            _rateJitter(_jitter),
            [for (var i = 1; i < _pings.length; i++) (_pings[i] - _pings[i - 1]).abs()],
            _teal),
      ]),
      const SizedBox(height: 10),
      _card(
        child: Row(children: [
          _badge(_rateLoss(_loss)),
          const Spacer(),
          Text(
              'فقدان الحزم ${_loss == null ? '--' : _loss!.toStringAsFixed(0)}%',
              style: const TextStyle(
                  color: _ink, fontSize: 13, fontWeight: FontWeight.w800)),
          const SizedBox(width: 8),
          Text('· ${_dataMb.toStringAsFixed(1)}MB · $timeText',
              style: const TextStyle(color: _muted, fontSize: 11)),
        ]),
      ),
      if (_loadedDown != null || _loadedUp != null) ..._loadedCard(),
      _title('ماذا يناسب خطك؟'),
      GridView.count(
        crossAxisCount: 2,
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        mainAxisSpacing: 8,
        crossAxisSpacing: 8,
        childAspectRatio: 2.6,
        children: [
          for (final s in suits)
            _card(
              pad: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(children: [
                Icon(s.$2, color: s.$3.$2, size: 22),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(s.$1,
                            style: const TextStyle(
                                color: _ink,
                                fontSize: 12,
                                fontWeight: FontWeight.w800)),
                        Text(s.$3.$1,
                            style: TextStyle(color: s.$3.$2, fontSize: 11)),
                      ]),
                ),
              ]),
            ),
        ],
      ),
      if (_sites.isNotEmpty) ...[
        _title('المواقع والألعاب'),
        _card(
          child: Column(children: [
            Wrap(spacing: 6, runSpacing: 6, children: [
              _chip('تفتح ${_sites.where((x) => !x.blocked).length} من ${_sites.length}',
                  _sites.every((x) => !x.blocked) ? _green : _amber),
              for (final x in _sites.where((x) => x.blocked))
                _chip('${x.name}: لا يصل', _red),
            ]),
            const SizedBox(height: 10),
            GridView.count(
              crossAxisCount: 2,
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              mainAxisSpacing: 8,
              crossAxisSpacing: 8,
              childAspectRatio: 2.7,
              children: [
                for (final x in _sites)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF8FAFC),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(children: [
                      Container(
                        width: 30,
                        height: 30,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(
                              color: x.blocked ? _red : _teal, width: 1.5),
                        ),
                        child: Text(x.name[0],
                            style: TextStyle(
                                color: x.blocked ? _red : _teal,
                                fontSize: 12,
                                fontWeight: FontWeight.w800)),
                      ),
                      const Spacer(),
                      Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Text(x.name,
                                style: const TextStyle(
                                    color: _ink,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w800)),
                            Text(x.blocked ? 'لا يفتح' : '${x.ms} ms',
                                style: TextStyle(
                                    color: x.blocked
                                        ? _red
                                        : (x.ms! > 800 ? _amber : _teal),
                                    fontSize: 11)),
                          ]),
                    ]),
                  ),
              ],
            ),
          ]),
        ),
      ],
      if (_regions.isNotEmpty) ..._regionCards(),
      _title('إرسال التقرير'),
      Row(children: [
        Expanded(
          child: OutlinedButton.icon(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: _report()));
              if (mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: const Text('نُسخ التقرير: الصقه حيث تريد'),
                      backgroundColor: _ink,
                      behavior: SnackBarBehavior.floating,
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14)),
                    ));
              }
            },
            icon: const Icon(Icons.copy_rounded, size: 18),
            label: const Text('نسخ'),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: FilledButton.icon(
            onPressed: () => Share.share(_report()),
            icon: const Icon(Icons.share_rounded, size: 18),
            label: const Text('مشاركة للمشترك'),
            style: FilledButton.styleFrom(backgroundColor: _green),
          ),
        ),
      ]),
    ];
  }

  List<Widget> _loadedCard() {
    final idle = _latency ?? 0;
    final worst = math.max(_loadedDown ?? 0, _loadedUp ?? 0);
    final delta = worst - idle;
    final (g, c, note) = delta <= 20
        ? ('A', _green, 'ممتاز، التأخير ثابت حتى مع الضغط')
        : delta <= 60
            ? ('B', _green, 'جيد، وقد يتأخر قليلاً عند التحميل الكثيف')
            : delta <= 150
                ? ('C', _amber, 'يتأخر عند الضغط، قد تتقطع المكالمات والألعاب')
                : ('D', _red, 'تأخير كبير عند الضغط (Bufferbloat)');
    Widget bar(String l, int? v) {
      final x = v ?? 0;
      return Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Row(children: [
          SizedBox(
              width: 58,
              child: Text('$x ms',
                  style: const TextStyle(color: _ink, fontSize: 12))),
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: LinearProgressIndicator(
                value: (x / 300).clamp(0.02, 1.0),
                minHeight: 7,
                backgroundColor: const Color(0xFFE2E8F0),
                color: x - idle > 60 ? _amber : _blue,
              ),
            ),
          ),
          const SizedBox(width: 8),
          SizedBox(
              width: 58,
              child: Text(l,
                  textAlign: TextAlign.right,
                  style: const TextStyle(color: _muted, fontSize: 12))),
        ]),
      );
    }

    return [
      _title('جودة الخط تحت الضغط'),
      _card(
        child: Column(children: [
          Row(children: [
            Container(
              width: 54,
              height: 54,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(color: c, width: 3)),
              child: Text(g,
                  style: TextStyle(
                      color: c, fontSize: 24, fontWeight: FontWeight.w900)),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(children: [
                bar('بدون حمل', idle),
                bar('أثناء التحميل', _loadedDown),
                bar('أثناء الرفع', _loadedUp),
              ]),
            ),
          ]),
          Text(note,
              textAlign: TextAlign.center,
              style: TextStyle(color: c, fontSize: 12)),
        ]),
      ),
    ];
  }

  List<Widget> _regionCards() => [
        _title('خوادم المنطقة'),
        _card(
          child: Column(children: [
            for (final r in _regions)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Column(children: [
                  Row(children: [
                    Text(r.ms == null ? 'لا يصل' : '${r.ms} ms',
                        style: TextStyle(
                            color: r.ms == null ? _red : _ink,
                            fontWeight: FontWeight.w800)),
                    const Spacer(),
                    Text(r.name,
                        style: const TextStyle(
                            color: _ink,
                            fontSize: 13,
                            fontWeight: FontWeight.w800)),
                  ]),
                  const SizedBox(height: 4),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(5),
                    child: LinearProgressIndicator(
                      value: ((r.ms ?? 400) / 400).clamp(0.03, 1.0),
                      minHeight: 6,
                      backgroundColor: const Color(0xFFE2E8F0),
                      color: r.loss > 5 ? _red : (r.loss > 0 ? _amber : _blue),
                    ),
                  ),
                  const SizedBox(height: 3),
                  Align(
                    alignment: Alignment.centerRight,
                    child: Text(
                        'Jitter ${r.jitter} ms · Loss ${r.loss.toStringAsFixed(0)}%',
                        style: TextStyle(
                            color: r.loss > 5 ? _red : _muted, fontSize: 11)),
                  ),
                ]),
              ),
          ]),
        ),
      ];

  Widget _speedBig(
      String label, double? v, IconData icon, List<double> series, bool dark) {
    final r = _rateSpeed(v);
    final fg = dark ? Colors.white : _ink;
    final sub = dark ? Colors.white70 : _muted;
    final peak = series.isEmpty ? null : series.reduce(math.max);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Container(
          padding: const EdgeInsets.all(5),
          decoration: BoxDecoration(
              color: dark ? Colors.white24 : const Color(0xFFEDE9FE),
              shape: BoxShape.circle),
          child: Icon(icon, color: dark ? Colors.white : _violet, size: 15),
        ),
        const Spacer(),
        Text(label, style: TextStyle(color: sub, fontSize: 12)),
      ]),
      const SizedBox(height: 8),
      Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Text(_fmt(v),
                style: TextStyle(
                    color: fg, fontSize: 30, fontWeight: FontWeight.w900)),
            const SizedBox(width: 4),
            Text('Mbps', style: TextStyle(color: sub, fontSize: 11)),
          ]),
      const SizedBox(height: 4),
      Row(children: [
        Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(color: r.$2, shape: BoxShape.circle)),
        const SizedBox(width: 5),
        Text(r.$1,
            style: TextStyle(
                color: dark ? Colors.white : r.$2,
                fontSize: 12,
                fontWeight: FontWeight.w700)),
      ]),
      if (peak != null)
        Text('Peak ${peak.toStringAsFixed(2)} Mbps',
            style: TextStyle(color: sub, fontSize: 10.5)),
      const SizedBox(height: 6),
      SizedBox(
          height: 36,
          width: double.infinity,
          child: series.length > 2
              ? CustomPaint(
                  painter: _SparkPainter(
                      series, dark ? Colors.white : _violet))
              : null),
    ]);
  }

  // ───────── بطاقة الأونيو ─────────
  Widget _onuCard() {
    final o = _onu;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _title('جهاز الألياف (ONU)'),
      if (o == null)
        _card(
          child: Column(children: [
            const Text(
                'اقرأ قدرة الإشارة والحرارة والجهد مباشرة من جهاز الألياف عند المشترك. اتصل بواي فاي المشترك أولاً.',
                textAlign: TextAlign.right,
                style: TextStyle(color: _muted, fontSize: 12)),
            if (_onuErr != null) ...[
              const SizedBox(height: 8),
              Text(_onuErr!,
                  textAlign: TextAlign.right,
                  style: const TextStyle(color: _red, fontSize: 12)),
            ],
            const SizedBox(height: 10),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: _editOnuIp,
                icon: const Icon(Icons.edit_rounded, size: 14),
                label: Text('العنوان: $_onuIp',
                    textDirection: TextDirection.ltr,
                    style: const TextStyle(fontSize: 12)),
              ),
            ),
            SizedBox(
              width: double.infinity,
              height: 46,
              child: FilledButton.icon(
                onPressed: _onuLoading ? null : _readOnu,
                icon: _onuLoading
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.white))
                    : const Icon(Icons.sensors_rounded, size: 18),
                label: Text(_onuLoading ? 'جاري القراءة…' : 'قراءة الجهاز'),
                style: FilledButton.styleFrom(backgroundColor: _blue),
              ),
            ),
          ]),
        )
      else ...[
        _card(
          color: _blue,
          child: Column(children: [
            Row(children: [
              if (o.model != null)
                Text(o.model!,
                    style: const TextStyle(
                        color: Colors.white70, fontSize: 12)),
              const Spacer(),
              const Text('RX Power',
                  style: TextStyle(color: Colors.white70, fontSize: 12)),
            ]),
            const SizedBox(height: 4),
            Row(
                mainAxisAlignment: MainAxisAlignment.end,
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  const Text('dBm',
                      style: TextStyle(color: Colors.white70, fontSize: 12)),
                  const SizedBox(width: 4),
                  Text(o.rxDbm?.toStringAsFixed(2) ?? '--',
                      style: const TextStyle(
                          color: Colors.white,
                          fontSize: 38,
                          fontWeight: FontWeight.w900)),
                ]),
            const SizedBox(height: 8),
            Row(children: [
              _onuMini('الحالة', o.rxRating.$1),
              _onuMini('TX', '${o.txDbm?.toStringAsFixed(2) ?? '--'} dBm'),
              _onuMini('الهامش',
                  '${o.marginDb?.toStringAsFixed(1) ?? '--'} dB'),
            ]),
          ]),
        ),
        const SizedBox(height: 10),
        Row(children: [
          _onuTile('الحرارة', '${o.tempC ?? '--'}°C',
              (o.tempC ?? 0) > 70 ? _red : _green),
          const SizedBox(width: 8),
          _onuTile(
              'الجهد',
              o.voltageMv == null
                  ? '--'
                  : '${(o.voltageMv! / 1000).toStringAsFixed(2)} V',
              _green),
          const SizedBox(width: 8),
          _onuTile('Bias', '${o.biasMa ?? '--'} mA', _green),
        ]),
        const SizedBox(height: 8),
        Row(children: [
          _onuTile(
              'PON',
              o.ponState == null
                  ? '--'
                  : (o.ponOnline ? 'متصل' : o.ponState!),
              o.ponOnline ? _green : _amber),
          const SizedBox(width: 8),
          _onuTile('الذاكرة', o.mem ?? '--', _blue),
          const SizedBox(width: 8),
          _onuTile('المعالج', o.cpu ?? '--', _blue),
        ]),
        if (o.uptimeSec != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
                'مدة التشغيل: ${o.uptimeSec! ~/ 86400} يوم و${(o.uptimeSec! % 86400) ~/ 3600} ساعة',
                textAlign: TextAlign.center,
                style: const TextStyle(color: _muted, fontSize: 11)),
          ),
        TextButton.icon(
          onPressed: _onuLoading ? null : _readOnu,
          icon: const Icon(Icons.refresh_rounded, size: 16),
          label: const Text('تحديث القراءة'),
        ),
      ],
    ]);
  }

  Widget _onuMini(String l, String v) => Expanded(
        child: Column(children: [
          Text(l, style: const TextStyle(color: Colors.white60, fontSize: 10.5)),
          const SizedBox(height: 2),
          Text(v,
              style: const TextStyle(
                  color: Colors.white,
                  fontSize: 13,
                  fontWeight: FontWeight.w800)),
        ]),
      );

  Widget _onuTile(String l, String v, Color c) => Expanded(
        child: _card(
          pad: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
          child: Column(children: [
            Text(l, style: const TextStyle(color: _muted, fontSize: 11)),
            const SizedBox(height: 2),
            Text(v,
                style: const TextStyle(
                    color: _ink, fontSize: 15, fontWeight: FontWeight.w900)),
            const SizedBox(height: 3),
            Container(
                width: 18,
                height: 3,
                decoration: BoxDecoration(
                    color: c, borderRadius: BorderRadius.circular(2))),
          ]),
        ),
      );
}

const _speedTicks = <double>[0, 1, 5, 10, 25, 50, 100, 250, 500, 1000];
const _pingTicks = <double>[0, 10, 25, 50, 100, 200, 400];

/// يحوّل القيمة لموضع على القوس (المقاطع متساوية بين العلامات).
double _mapTick(double v, List<double> bp) {
  if (v <= 0) return 0;
  for (var i = 1; i < bp.length; i++) {
    if (v <= bp[i]) {
      return ((i - 1) + (v - bp[i - 1]) / (bp[i] - bp[i - 1])) /
          (bp.length - 1);
    }
  }
  return 1;
}

class _ArcPainter extends CustomPainter {
  final double f;
  final Color color;
  final List<double> ticks;
  _ArcPainter(this.f, this.color, this.ticks);

  @override
  void paint(Canvas canvas, Size size) {
    final c = Offset(size.width / 2, size.height / 2);
    final r = math.min(size.width, size.height) / 2 - 14;
    final rect = Rect.fromCircle(center: c, radius: r);
    const start = 3 * math.pi / 4;
    const sweep = 3 * math.pi / 2;
    canvas.drawArc(
        rect,
        start,
        sweep,
        false,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 16
          ..strokeCap = StrokeCap.round
          ..color = const Color(0xFFE2E8F0));
    for (var i = 0; i < ticks.length; i++) {
      final a = start + sweep * i / (ticks.length - 1);
      final v = ticks[i];
      final label = v >= 1000 ? '1G' : v.toStringAsFixed(0);
      final tp = TextPainter(
        text: TextSpan(
            text: label,
            style: const TextStyle(color: Color(0xFF64748B), fontSize: 11)),
        textDirection: TextDirection.ltr,
      )..layout();
      final rr = r - 24;
      tp.paint(
          canvas,
          Offset(c.dx + rr * math.cos(a) - tp.width / 2,
              c.dy + rr * math.sin(a) - tp.height / 2));
    }
    if (f > 0.005) {
      canvas.drawArc(
          rect,
          start,
          sweep * f,
          false,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 16
            ..strokeCap = StrokeCap.round
            ..shader = SweepGradient(
              startAngle: start,
              endAngle: start + sweep,
              colors: [color.withOpacity(.35), color],
              transform: const GradientRotation(0),
            ).createShader(rect));
      final a = start + sweep * f;
      final p = Offset(c.dx + r * math.cos(a), c.dy + r * math.sin(a));
      canvas.drawCircle(p, 9, Paint()..color = Colors.white);
      canvas.drawCircle(
          p,
          9,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 4
            ..color = color);
    }
  }

  @override
  bool shouldRepaint(_ArcPainter o) =>
      o.f != f || o.color != color || o.ticks != ticks;
}

class _SparkPainter extends CustomPainter {
  final List<double> data;
  final Color color;
  _SparkPainter(this.data, this.color);

  @override
  void paint(Canvas canvas, Size size) {
    if (data.length < 2) return;
    final maxV = data.reduce(math.max).clamp(1.0, double.infinity);
    final path = Path();
    for (var i = 0; i < data.length; i++) {
      final x = size.width * i / (data.length - 1);
      final y = size.height - (data[i] / maxV) * (size.height - 4) - 2;
      i == 0 ? path.moveTo(x, y) : path.lineTo(x, y);
    }
    final fill = Path.from(path)
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(
      fill,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [color.withOpacity(.35), color.withOpacity(0)],
        ).createShader(Offset.zero & size),
    );
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.2
        ..strokeJoin = StrokeJoin.round
        ..color = color,
    );
  }

  @override
  bool shouldRepaint(_SparkPainter old) =>
      old.data.length != data.length || old.color != color;
}
