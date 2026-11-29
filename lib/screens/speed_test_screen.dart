import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart' hide TextDirection;

enum _Phase { idle, ping, download, upload, done }

class SpeedTestScreen extends StatefulWidget {
  const SpeedTestScreen({super.key});
  @override
  State<SpeedTestScreen> createState() => _SpeedTestScreenState();
}

class _SpeedTestScreenState extends State<SpeedTestScreen>
    with SingleTickerProviderStateMixin {
  static const _bg = Color(0xFF0A1236);
  static const _cyan = Color(0xFF22D3EE);
  static const _orange = Color(0xFFFFB229);
  static const _pink = Color(0xFFFF477E);
  static const _green = Color(0xFF2FD39A);

  _Phase _phase = _Phase.idle;
  double? _download;
  double? _upload;
  int? _latency;
  int? _jitter;
  double _dataMb = 0;
  double _liveSpeed = 0; // القراءة اللحظية للعدّاد
  final List<double> _samples = [];
  int _lastSampleMs = 0;
  DateTime? _finishedAt;
  String? _error;
  bool _cancel = false;
  http.Client? _client;

  late final AnimationController _anim = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1200),
  )..repeat();

  bool get _running =>
      _phase == _Phase.ping ||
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
      _dataMb = 0;
      _liveSpeed = 0;
      _samples.clear();
      _lastSampleMs = 0;
      _error = null;
    });
    final client = http.Client();
    _client = client;
    try {
      // 1) الاتصال: 12 قياس (أول اثنين للإحماء ويُهملان)، والنتيجة الوسيط
      final all = <int>[];
      for (var i = 0; i < 12; i++) {
        if (_cancel) return;
        final w = Stopwatch()..start();
        final r = await client
            .get(Uri.parse('https://speed.cloudflare.com/__down?bytes=1000'))
            .timeout(const Duration(seconds: 10));
        w.stop();
        if (r.statusCode != 200) throw const FormatException();
        all.add(w.elapsedMilliseconds);
        _dataMb += 0.001;
      }
      final pings = all.sublist(2)..sort();
      final median = pings[pings.length ~/ 2];
      final seq = all.sublist(2);
      var jit = 0.0;
      for (var i = 1; i < seq.length; i++) {
        jit += (seq[i] - seq[i - 1]).abs();
      }
      _set(() {
        _latency = median;
        _jitter = (jit / (seq.length - 1)).round();
        _phase = _Phase.download;
      });

      // 2) التحميل: 4 اتصالات متوازية، 10 ثوانٍ، وتُهمل أول ثانيتين (بداية الاتصال)
      const streams = 4;
      const warmMs = 2000;
      const totalMs = 10000;
      const downloadBytes = 25000000;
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
      dw.stop();
      if (_cancel) return;
      _dataMb += got / 1e6;
      final dWarm = warmAt;
      final dFinal = (dWarm != null && endMs > dWarm)
          ? (got - gotAtWarm) * 8 / (endMs - dWarm) / 1000
          : got * 8 / (endMs == 0 ? 1 : endMs) / 1000;
      _set(() {
        _download = dFinal;
        _liveSpeed = 0;
        _samples.clear();
        _phase = _Phase.upload;
      });

      // 3) الرفع: 4 اتصالات متوازية بدفعات 1MB، وتُهمل أول ثانيتين
      var payload = Uint8List(1000000);
      var upFails = 0;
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
      uw.stop();
      if (_cancel) return;
      _dataMb += sent / 1e6;
      final uWarm = uWarmAt;
      final uFinal = (uWarm != null && lastDone > uWarm)
          ? (sent - sentAtWarm) * 8 / (lastDone - uWarm) / 1000
          : sent * 8 / (lastDone == 0 ? 1 : lastDone) / 1000;
      _set(() {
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

  // ───────── التقييم ─────────
  (String, Color) _rateSpeed(double? v) {
    if (v == null) return ('—', Colors.white38);
    if (v >= 50) return ('ممتاز', _green);
    if (v >= 20) return ('جيد', const Color(0xFF7BD66B));
    if (v >= 8) return ('مقبول', _orange);
    return ('ضعيف', _pink);
  }

  (String, Color) _ratePing(int? v) {
    if (v == null) return ('—', Colors.white38);
    if (v <= 50) return ('ممتاز', _green);
    if (v <= 100) return ('جيد', const Color(0xFF7BD66B));
    if (v <= 200) return ('مقبول', _orange);
    return ('ضعيف', _pink);
  }

  /// أداء التطبيقات: يقارن السرعة والتأخير بما يحتاجه كل تطبيق تقريباً.
  (String, Color) _rateApp(double needDown, int maxPing, {double needUp = 0}) {
    final d = _download ?? 0;
    final u = _upload ?? 0;
    final p = _latency ?? 999;
    if (d >= needDown * 2 && u >= needUp && p <= maxPing) {
      return ('ممتاز', _green);
    }
    if (d >= needDown && u >= needUp * .6 && p <= maxPing * 1.6) {
      return ('جيد', const Color(0xFF7BD66B));
    }
    if (d >= needDown * .6) return ('مقبول', _orange);
    return ('ضعيف', _pink);
  }

  String get _phaseLabel => switch (_phase) {
        _Phase.ping => 'جاري اختبار الاتصال',
        _Phase.download => 'جاري اختبار التحميل',
        _Phase.upload => 'جاري اختبار الرفع',
        _Phase.done => 'اكتمل الفحص',
        _Phase.idle => 'جاهز للاختبار',
      };

  Color get _phaseColor => switch (_phase) {
        _Phase.download => _cyan,
        _Phase.ping => _pink,
        _Phase.done => _green,
        _ => _orange,
      };

  String _fmt(double? v) => v == null ? '--' : v.toStringAsFixed(1);

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF0D1A4A), _bg],
        ),
      ),
      child: SafeArea(
        top: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(14, 14, 14, 128),
          children: [
            _serverCard(),
            if (_phase == _Phase.done) ..._results() else ..._liveWidgets(),
          ],
        ),
      ),
    );
  }

  Widget _serverCard() => Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: Colors.white.withOpacity(.06),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: Colors.white.withOpacity(.08)),
        ),
        child: Row(children: [
          const Icon(Icons.network_check_rounded, color: Colors.white54),
          const Spacer(),
          Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Text(_running ? 'متصل بخادم القياس' : 'اختبار سرعة الإنترنت',
                style: const TextStyle(
                    color: Colors.white, fontWeight: FontWeight.w800)),
            const Text('Cloudflare · speed.cloudflare.com',
                style: TextStyle(color: Colors.white54, fontSize: 11)),
          ]),
        ]),
      );

  // ───────── الحالة الحية ─────────
  List<Widget> _liveWidgets() => [
        const SizedBox(height: 18),
        Center(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 5),
            decoration: BoxDecoration(
              color: _phaseColor.withOpacity(.14),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: _phaseColor.withOpacity(.6)),
            ),
            child: Text(_phaseLabel,
                style: TextStyle(
                    color: _phaseColor,
                    fontSize: 12,
                    fontWeight: FontWeight.w800)),
          ),
        ),
        const SizedBox(height: 6),
        _speedo(),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(_error!,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Color(0xFFFF9292))),
          ),
        _gaugeRow(),
        const SizedBox(height: 14),
        if (_running)
          Center(
            child: OutlinedButton.icon(
              onPressed: _stop,
              icon: const Icon(Icons.close_rounded, size: 18),
              label: const Text('إلغاء'),
              style: OutlinedButton.styleFrom(
                foregroundColor: Colors.white70,
                side: BorderSide(color: Colors.white.withOpacity(.25)),
              ),
            ),
          ),
        const SizedBox(height: 10),
        ClipRRect(
          borderRadius: BorderRadius.circular(9),
          child: LinearProgressIndicator(
            value: _running ? null : 0,
            minHeight: 3,
            backgroundColor: Colors.white12,
            color: _phaseColor,
          ),
        ),
      ];


  double _scale(double v) {
    final f = math.log(1 + v) / math.log(1 + 200);
    return f.clamp(0.0, 1.0);
  }

  Widget _speedo() {
    final color = switch (_phase) {
      _Phase.download => _cyan,
      _Phase.ping => _pink,
      _ => _orange,
    };
    return SizedBox(
      height: 330,
      child: TweenAnimationBuilder<double>(
        tween: Tween(end: _running ? _liveSpeed : 0),
        duration: const Duration(milliseconds: 450),
        curve: Curves.easeOutCubic,
        builder: (context, shown, _) => AnimatedBuilder(
          animation: _anim,
          builder: (context, _) => Stack(
            alignment: Alignment.center,
            children: [
              Positioned.fill(
                child: CustomPaint(
                  painter: _SpeedoPainter(
                    frac: _scale(shown),
                    t: _anim.value,
                    color: color,
                    running: _running,
                    scale: _scale,
                  ),
                ),
              ),
              if (!_running)
                Align(
                  alignment: const Alignment(0, -0.1333),
                  child: GestureDetector(
                  onTap: _run,
                  child: Container(
                    width: 132,
                    height: 132,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: const LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [Color(0xFF1B3A8A), Color(0xFF0F1F5C)],
                      ),
                      border: Border.all(color: _cyan.withOpacity(.7), width: 2),
                      boxShadow: [
                        BoxShadow(
                            color: _cyan.withOpacity(.45), blurRadius: 30),
                      ],
                    ),
                    child: const Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(Icons.bolt_rounded,
                            color: Colors.white, size: 40),
                        Text('ابدأ',
                            style: TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.w900,
                                fontSize: 20)),
                      ],
                    ),
                  ),
                ))
              else
                Align(
                  alignment: const Alignment(0, .72),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        _phase == _Phase.ping
                            ? '${_latency ?? '--'}'
                            : shown.toStringAsFixed(1),
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 50,
                          fontWeight: FontWeight.w900,
                          height: 1,
                          shadows: [
                            Shadow(color: color.withOpacity(.8), blurRadius: 18)
                          ],
                        ),
                      ),
                      Text(_phase == _Phase.ping ? 'ms' : 'Mbps',
                          style: const TextStyle(
                              color: Colors.white60,
                              fontSize: 13,
                              fontWeight: FontWeight.w700)),
                    ],
                  ),
                ),
              if (_running && _samples.length > 1)
                Positioned(
                  left: 24,
                  right: 24,
                  bottom: 0,
                  height: 42,
                  child: CustomPaint(
                      painter: _SparkPainter(List.of(_samples), color)),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _gaugeRow() {
    final down = _rateSpeed(_download);
    final up = _rateSpeed(_upload);
    final ping = _ratePing(_latency);
    return Row(children: [
      Expanded(
          child: _gauge('التحميل', _fmt(_download), 'Mbps', _cyan,
              (_download ?? 0) / 100, down,
              spinning: _phase == _Phase.download)),
      Expanded(
          child: _gauge('الرفع', _fmt(_upload), 'Mbps', _orange,
              (_upload ?? 0) / 100, up,
              spinning: _phase == _Phase.upload)),
      Expanded(
          child: _gauge('اختبار الاتصال', _latency?.toString() ?? '--', 'ms',
              _pink, _latency == null ? 0 : 1 - (_latency! / 200), ping,
              spinning: _phase == _Phase.ping)),
    ]);
  }

  Widget _gauge(String title, String value, String unit, Color color,
      double progress, (String, Color) rating,
      {bool spinning = false}) {
    return Column(children: [
      Text(title,
          style: const TextStyle(
              color: Colors.white70, fontSize: 12, fontWeight: FontWeight.w700)),
      const SizedBox(height: 8),
      SizedBox(
        width: 96,
        height: 96,
        child: Stack(alignment: Alignment.center, children: [
          CustomPaint(
            size: const Size(96, 96),
            painter: _RingPainter(
                progress.clamp(0.0, 1.0), color, spinning ? _anim.value : -1),
          ),
          Column(mainAxisSize: MainAxisSize.min, children: [
            Text(value,
                style: const TextStyle(
                    color: Colors.white,
                    fontSize: 22,
                    fontWeight: FontWeight.w900,
                    height: 1)),
            Text(unit,
                style: const TextStyle(color: Colors.white54, fontSize: 10)),
          ]),
        ]),
      ),
      const SizedBox(height: 8),
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
        decoration: BoxDecoration(
          color: rating.$2.withOpacity(.18),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Text(rating.$1,
            style: TextStyle(
                color: rating.$2, fontSize: 11, fontWeight: FontWeight.w800)),
      ),
    ]);
  }

  // ───────── النتائج ─────────
  List<Widget> _results() {
    final apps = <(String, IconData, Color, (String, Color))>[
      ('Instagram', Icons.camera_alt_rounded, const Color(0xFFE1306C),
          _rateApp(3, 150)),
      ('TikTok', Icons.music_note_rounded, Colors.white, _rateApp(4, 150)),
      ('YouTube', Icons.play_circle_fill_rounded, const Color(0xFFFF3D3D),
          _rateApp(8, 150)),
      ('Telegram', Icons.send_rounded, const Color(0xFF2AABEE),
          _rateApp(1, 200)),
      ('WhatsApp مكالمات', Icons.call_rounded, const Color(0xFF25D366),
          _rateApp(1, 150, needUp: 1)),
      ('Facebook', Icons.facebook_rounded, const Color(0xFF1877F2),
          _rateApp(3, 150)),
      ('الألعاب', Icons.sports_esports_rounded, const Color(0xFF9B6BFF),
          _rateApp(3, 60)),
      ('مكالمات فيديو', Icons.videocam_rounded, const Color(0xFF2D8CFF),
          _rateApp(3, 100, needUp: 3)),
      ('تصفح الويب', Icons.language_rounded, const Color(0xFFFFB229),
          _rateApp(2, 150)),
    ];
    final timeText = _finishedAt == null
        ? '—'
        : DateFormat('HH:mm', 'en').format(_finishedAt!);
    return [
      const SizedBox(height: 16),
      Row(children: [
        FilledButton.icon(
          onPressed: _run,
          icon: const Icon(Icons.refresh_rounded, size: 18),
          label: const Text('إعادة الاختبار'),
        ),
        const Spacer(),
        const Text('النتائج',
            style: TextStyle(
                color: Colors.white,
                fontSize: 18,
                fontWeight: FontWeight.w900)),
      ]),
      const SizedBox(height: 14),
      _gaugeRow(),
      const SizedBox(height: 14),
      Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: Colors.white.withOpacity(.06),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: Colors.white.withOpacity(.08)),
        ),
        child: Column(children: [
          Row(children: [
            Expanded(child: _stat('أقل تأخير', '${_latency ?? '--'} ms')),
            Expanded(child: _stat('التذبذب', '${_jitter ?? '--'} ms')),
          ]),
          const SizedBox(height: 10),
          Row(children: [
            Expanded(
                child: _stat(
                    'البيانات المستهلكة', '${_dataMb.toStringAsFixed(1)} MB')),
            Expanded(child: _stat('الوقت', timeText)),
          ]),
          const SizedBox(height: 10),
          Row(children: [
            const Expanded(child: _Stat2('الخادم', 'Cloudflare')),
          ]),
        ]),
      ),
      const SizedBox(height: 18),
      const Text('أداء التطبيقات',
          textAlign: TextAlign.right,
          style: TextStyle(
              color: Colors.white, fontSize: 16, fontWeight: FontWeight.w900)),
      const SizedBox(height: 10),
      GridView.count(
        crossAxisCount: 3,
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        mainAxisSpacing: 10,
        crossAxisSpacing: 10,
        childAspectRatio: .95,
        children: [
          for (final a in apps)
            Container(
              decoration: BoxDecoration(
                color: Colors.white.withOpacity(.06),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: Colors.white.withOpacity(.08)),
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(
                      color: a.$3.withOpacity(.16),
                      shape: BoxShape.circle,
                    ),
                    child: Icon(a.$2, color: a.$3),
                  ),
                  const SizedBox(height: 6),
                  Text(a.$1,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          color: Colors.white,
                          fontSize: 11,
                          fontWeight: FontWeight.w700)),
                  const SizedBox(height: 4),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 1),
                    decoration: BoxDecoration(
                      color: a.$4.$2.withOpacity(.2),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(a.$4.$1,
                        style: TextStyle(
                            color: a.$4.$2,
                            fontSize: 10,
                            fontWeight: FontWeight.w800)),
                  ),
                ],
              ),
            ),
        ],
      ),
      const SizedBox(height: 10),
      const Text(
          'التقييم تقريبي ويعتمد على السرعة والتأخير وقت الفحص.',
          textAlign: TextAlign.center,
          style: TextStyle(color: Colors.white38, fontSize: 11)),
    ];
  }

  Widget _stat(String label, String value) => Column(children: [
        Text(label,
            style: const TextStyle(color: Colors.white54, fontSize: 11)),
        const SizedBox(height: 2),
        Text(value,
            style: const TextStyle(
                color: Colors.white,
                fontSize: 15,
                fontWeight: FontWeight.w800)),
      ]);
}

class _Stat2 extends StatelessWidget {
  final String label;
  final String value;
  const _Stat2(this.label, this.value);
  @override
  Widget build(BuildContext context) => Column(children: [
        Text(label,
            style: const TextStyle(color: Colors.white54, fontSize: 11)),
        const SizedBox(height: 2),
        Text(value,
            style: const TextStyle(
                color: Colors.white,
                fontSize: 15,
                fontWeight: FontWeight.w800)),
      ]);
}

/// حلقة متوهجة يتساقط خلفها خطوط ضوئية (مثل مذنّب).
class _CometPainter extends CustomPainter {
  final double t;
  final Color color;
  final bool active;
  _CometPainter({required this.t, required this.color, required this.active});

  @override
  void paint(Canvas canvas, Size size) {
    if (!active) return;
    final cx = size.width / 2;
    final ringY = size.height * 0.72;
    final rnd = math.Random(7);
    for (var i = 0; i < 9; i++) {
      final dx = (i - 4) * 5.0;
      final phase = (t + rnd.nextDouble()) % 1.0;
      final len = 40 + 110 * (0.4 + 0.6 * math.sin(phase * math.pi));
      final top = ringY - 16 - len;
      final rect = Rect.fromLTWH(cx + dx - 1, top, 2, len);
      final paint = Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [color.withOpacity(0), color.withOpacity(.85)],
        ).createShader(rect)
        ..strokeWidth = 2
        ..strokeCap = StrokeCap.round;
      canvas.drawLine(Offset(cx + dx, top), Offset(cx + dx, ringY - 16), paint);
    }
    final glow = Paint()
      ..color = color.withOpacity(.5)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 8
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 8);
    final ring = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4;
    final c = Offset(cx, ringY);
    canvas.drawCircle(c, 14, glow);
    canvas.drawCircle(c, 14, ring);
  }

  @override
  bool shouldRepaint(_CometPainter old) =>
      old.t != t || old.color != color || old.active != active;
}

class _RingPainter extends CustomPainter {
  final double progress;
  final Color color;
  final double spin; // -1 = لا دوران
  _RingPainter(this.progress, this.color, this.spin);

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final r = rect.deflate(6);
    canvas.drawArc(
        r,
        0,
        math.pi * 2,
        false,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 7
          ..color = color.withOpacity(.18));
    final p = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 7
      ..strokeCap = StrokeCap.round
      ..color = color;
    if (spin >= 0 && progress <= 0) {
      canvas.drawArc(r, spin * math.pi * 2, math.pi * .6, false, p);
    } else {
      canvas.drawArc(r, -math.pi / 2, math.pi * 2 * progress, false, p);
    }
  }

  @override
  bool shouldRepaint(_RingPainter old) =>
      old.progress != progress || old.color != color || old.spin != spin;
}

/// عدّاد سرعة كامل: قوس متوهج + ثواني + إبرة + ذيل ضوئي + موجات عند الخمول
class _SpeedoPainter extends CustomPainter {
  final double frac;
  final double t;
  final Color color;
  final bool running;
  final double Function(double) scale;
  _SpeedoPainter({
    required this.frac,
    required this.t,
    required this.color,
    required this.running,
    required this.scale,
  });

  static const _start = math.pi * 0.75; // 135°
  static const _sweep = math.pi * 1.5; // 270°

  @override
  void paint(Canvas canvas, Size size) {
    final c = Offset(size.width / 2, size.height * 0.46);
    final r = math.min(size.width / 2 - 20, size.height * 0.46 - 12);
    final rect = Rect.fromCircle(center: c, radius: r);

    // موجات الخمول
    if (!running) {
      for (var i = 0; i < 3; i++) {
        final ph = (t + i / 3) % 1.0;
        canvas.drawCircle(
          c,
          66 + ph * (r - 66),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2
            ..color = color.withOpacity((1 - ph) * .35),
        );
      }
    }

    // المسار الخلفي
    canvas.drawArc(
      rect,
      _start,
      _sweep,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 14
        ..strokeCap = StrokeCap.round
        ..color = Colors.white.withOpacity(.08),
    );

    final angle = _start + _sweep * frac;

    if (running && frac > 0) {
      final grad = SweepGradient(
        startAngle: _start,
        endAngle: _start + _sweep,
        colors: [
          const Color(0xFF22D3EE),
          const Color(0xFF2FD39A),
          const Color(0xFFFFB229),
          const Color(0xFFFF477E),
        ],
        transform: const GradientRotation(0),
      ).createShader(rect);
      // توهج
      canvas.drawArc(
        rect,
        _start,
        _sweep * frac,
        false,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 20
          ..strokeCap = StrokeCap.round
          ..shader = grad
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 12)
          ..color = Colors.white.withOpacity(.6),
      );
      canvas.drawArc(
        rect,
        _start,
        _sweep * frac,
        false,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 14
          ..strokeCap = StrokeCap.round
          ..shader = grad,
      );
      // ذيل ضوئي متحرك خلف الإبرة
      for (var k = 0; k < 14; k++) {
        final a = angle - k * 0.04;
        if (a < _start) break;
        canvas.drawArc(
          rect,
          a,
          0.04,
          false,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 14
            ..color = Colors.white.withOpacity((1 - k / 14) * .45),
        );
      }
    }

    // الثواني
    for (var i = 0; i <= 40; i++) {
      final f = i / 40;
      final a = _start + _sweep * f;
      final major = i % 5 == 0;
      final inner = r - (major ? 30 : 24);
      final outer = r - 18;
      canvas.drawLine(
        c + Offset(math.cos(a), math.sin(a)) * inner,
        c + Offset(math.cos(a), math.sin(a)) * outer,
        Paint()
          ..strokeWidth = major ? 2.4 : 1.2
          ..strokeCap = StrokeCap.round
          ..color = (running && f <= frac)
              ? color.withOpacity(.95)
              : Colors.white.withOpacity(major ? .35 : .18),
      );
    }

    // الأرقام
    for (final v in const [0, 5, 10, 25, 50, 100, 200]) {
      final a = _start + _sweep * scale(v.toDouble());
      final tp = TextPainter(
        text: TextSpan(
          text: '$v',
          style: const TextStyle(
              color: Colors.white54, fontSize: 10, fontWeight: FontWeight.w700),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final pos = c +
          Offset(math.cos(a), math.sin(a)) * (r - 44) -
          Offset(tp.width / 2, tp.height / 2);
      tp.paint(canvas, pos);
    }

    // الإبرة
    if (running) {
      final dir = Offset(math.cos(angle), math.sin(angle));
      final tip = c + dir * (r - 34);
      canvas.drawLine(
        c,
        tip,
        Paint()
          ..strokeWidth = 8
          ..strokeCap = StrokeCap.round
          ..color = color.withOpacity(.35)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
      );
      canvas.drawLine(
        c,
        tip,
        Paint()
          ..strokeWidth = 3.5
          ..strokeCap = StrokeCap.round
          ..color = Colors.white,
      );
      canvas.drawCircle(tip, 5, Paint()..color = color);
      canvas.drawCircle(c, 11, Paint()..color = const Color(0xFF14235A));
      canvas.drawCircle(
          c,
          11,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 3
            ..color = color);
    }
  }

  @override
  bool shouldRepaint(_SpeedoPainter old) =>
      old.frac != frac ||
      old.t != t ||
      old.color != color ||
      old.running != running;
}

/// منحنى السرعة اللحظية أسفل العدّاد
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
