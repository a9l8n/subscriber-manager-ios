import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

class SpeedTestScreen extends StatefulWidget {
  const SpeedTestScreen({super.key});
  @override
  State<SpeedTestScreen> createState() => _SpeedTestScreenState();
}

class _SpeedTestScreenState extends State<SpeedTestScreen>
    with SingleTickerProviderStateMixin {
  bool _running = false;
  double? _download;
  double? _upload;
  int? _latency;
  double _live = 0;
  String _phase = '';
  String? _error;
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1300),
  )..repeat();

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  Future<void> _run() async {
    if (_running) return;
    setState(() {
      _running = true;
      _download = null;
      _upload = null;
      _latency = null;
      _live = 0;
      _phase = 'الاتصال';
      _error = null;
    });
    final client = http.Client();
    try {
      final ping = Stopwatch()..start();
      final response = await client
          .get(Uri.parse('https://speed.cloudflare.com/__down?bytes=100000'))
          .timeout(const Duration(seconds: 15));
      ping.stop();
      if (response.statusCode != 200) throw const FormatException();
      _latency = ping.elapsedMilliseconds;
      if (mounted) setState(() {});

      const downloadBytes = 5000000;
      _phase = 'التحميل';
      final downWatch = Stopwatch()..start();
      final req = http.Request(
          'GET',
          Uri.parse(
              'https://speed.cloudflare.com/__down?bytes=$downloadBytes'));
      final streamed =
          await client.send(req).timeout(const Duration(seconds: 45));
      if (streamed.statusCode != 200) throw const FormatException();
      var received = 0;
      await for (final chunk in streamed.stream) {
        received += chunk.length;
        final ms = downWatch.elapsedMilliseconds;
        if (ms > 0 && mounted) {
          setState(() => _live = received * 8 / ms / 1000);
        }
      }
      downWatch.stop();
      _download = received * 8 / downWatch.elapsedMilliseconds / 1000;
      if (mounted) setState(() {});

      _phase = 'الرفع';
      final payload = Uint8List(1000000);
      final upWatch = Stopwatch()..start();
      final up = await client
          .post(Uri.parse('https://speed.cloudflare.com/__up'), body: payload)
          .timeout(const Duration(seconds: 45));
      upWatch.stop();
      if (up.statusCode < 200 || up.statusCode >= 300) {
        throw const FormatException();
      }
      _upload = payload.length * 8 / upWatch.elapsedMilliseconds / 1000;
      _live = _upload!;
    } catch (_) {
      _error =
          'تعذر إكمال الفحص؛ قد يحجب مزود الخدمة خادم القياس. جرّب مجدداً.';
    } finally {
      client.close();
      if (mounted) setState(() => _running = false);
    }
  }

  String _speed(double? value) =>
      value == null ? '—' : value.toStringAsFixed(1);

  @override
  Widget build(BuildContext context) {
    const navy = Color(0xFF0C1738);
    return Container(
      color: navy,
      child: SafeArea(
        top: false,
        child: LayoutBuilder(builder: (context, constraints) {
          return SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 22),
            child: ConstrainedBox(
              constraints:
                  BoxConstraints(minHeight: constraints.maxHeight - 36),
              child: Column(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 10),
                    decoration: BoxDecoration(
                      color: const Color(0xFF26314F),
                      borderRadius: BorderRadius.circular(17),
                      border: Border.all(color: Colors.white.withOpacity(.1)),
                    ),
                    child: Row(children: [
                      const Icon(Icons.wifi_rounded,
                          color: Colors.white, size: 27),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Text(
                                  _running
                                      ? 'جاري الاتصال بخادم القياس…'
                                      : 'اختبار الاتصال عبر HTTPS',
                                  style: const TextStyle(
                                      color: Colors.white,
                                      fontWeight: FontWeight.bold)),
                              const Text('Cloudflare · speed.cloudflare.com',
                                  style: TextStyle(
                                      color: Colors.white70, fontSize: 12)),
                            ]),
                      ),
                      const SizedBox(width: 10),
                      Text(_latency == null ? '—' : '$_latency ms',
                          style: const TextStyle(
                              color: Colors.white70, fontSize: 12)),
                    ]),
                  ),
                  const SizedBox(height: 25),
                  SizedBox(
                    width: 270,
                    height: 270,
                    child: AnimatedBuilder(
                      animation: _pulse,
                      builder: (context, _) {
                        final pulse = _running ? _pulse.value : 0.15;
                        return Stack(alignment: Alignment.center, children: [
                          CustomPaint(
                            size: const Size(270, 270),
                            painter: _NeonGaugePainter(
                                (_live / 100).clamp(0.0, 1.0), pulse),
                          ),
                          Container(
                            width: 194,
                            height: 194,
                            decoration: BoxDecoration(
                              color: const Color(0xFF192548),
                              shape: BoxShape.circle,
                              border: Border.all(
                                  color: Colors.white.withOpacity(.09)),
                              boxShadow: const [
                                BoxShadow(
                                    color: Color(0x44000000), blurRadius: 18)
                              ],
                            ),
                            child: Material(
                              color: Colors.transparent,
                              shape: const CircleBorder(),
                              child: InkWell(
                                customBorder: const CircleBorder(),
                                onTap: _running ? null : _run,
                                child: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      Icon(
                                          _running
                                              ? Icons.sync_rounded
                                              : Icons.play_arrow_rounded,
                                          color: Colors.white,
                                          size: 40),
                                      if (_running)
                                        Text(_live.toStringAsFixed(1),
                                            style: const TextStyle(
                                                color: Color(0xFF22E6F5),
                                                fontSize: 30,
                                                fontWeight: FontWeight.w900)),
                                      Text(
                                          _running
                                              ? 'Mbps · $_phase'
                                              : 'ابدأ الاختبار',
                                          style: const TextStyle(
                                              color: Colors.white,
                                              fontSize: 23,
                                              fontWeight: FontWeight.bold)),
                                    ]),
                              ),
                            ),
                          ),
                        ]);
                      },
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                      _running
                          ? 'يقيس الاتصال والتنزيل والرفع…'
                          : 'اضغط لبدء قياس الاتصال والتحميل والرفع',
                      style: const TextStyle(color: Colors.white70),
                      textAlign: TextAlign.center),
                  if (_error != null)
                    Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Text(_error!,
                            textAlign: TextAlign.center,
                            style: const TextStyle(color: Color(0xFFFF9292)))),
                  const Spacer(),
                  const SizedBox(height: 26),
                  Row(children: [
                    Expanded(
                        child: _resultCircle('الرفع', _speed(_upload), 'Mbps',
                            const Color(0xFF19CDE2))),
                    Expanded(
                        child: _resultCircle('التحميل', _speed(_download),
                            'Mbps', const Color(0xFFFFB22D))),
                    Expanded(
                        child: _resultCircle(
                            'اختبار الاتصال',
                            _latency?.toString() ?? '—',
                            'ms',
                            const Color(0xFFFF477E))),
                  ]),
                  const SizedBox(height: 28),
                  const Text(
                      'الاختبار يستخدم تقريباً 6 MB من البيانات: 5 MB تنزيل و1 MB رفع.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.white60, fontSize: 12)),
                  const SizedBox(height: 12),
                  ClipRRect(
                      borderRadius: BorderRadius.circular(9),
                      child: LinearProgressIndicator(
                          value: _running ? null : 0,
                          minHeight: 4,
                          backgroundColor: const Color(0xFF263456),
                          color: const Color(0xFF42C8E8))),
                ],
              ),
            ),
          );
        }),
      ),
    );
  }

  Widget _ring(double diameter, Color color, double opacity, double stroke) =>
      Container(
        width: diameter,
        height: diameter,
        decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(
                color: color.withOpacity(opacity.clamp(.1, .65)),
                width: stroke),
            boxShadow: [
              BoxShadow(color: color.withOpacity(opacity * .35), blurRadius: 12)
            ]),
      );

  Widget _resultCircle(String title, String value, String unit, Color color) =>
      Column(children: [
        Text(title,
            style: const TextStyle(
                color: Colors.white70, fontWeight: FontWeight.w600)),
        const SizedBox(height: 10),
        Container(
            width: 92,
            height: 92,
            decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(color: color.withOpacity(.34), width: 7),
                color: color.withOpacity(.035)),
            child:
                Column(mainAxisAlignment: MainAxisAlignment.center, children: [
              Text(value,
                  style: const TextStyle(
                      color: Colors.white,
                      fontSize: 20,
                      fontWeight: FontWeight.bold)),
              Text(unit,
                  style: const TextStyle(color: Colors.white60, fontSize: 12))
            ])),
      ]);
}


class _NeonGaugePainter extends CustomPainter {
  final double value;
  final double pulse;
  _NeonGaugePainter(this.value, this.pulse);

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.width / 2 - 12;
    final rect = Rect.fromCircle(center: c, radius: r);
    const start = math.pi * 0.75;
    const sweep = math.pi * 1.5;
    final track = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 12
      ..strokeCap = StrokeCap.round
      ..color = Colors.white.withOpacity(.08);
    canvas.drawArc(rect, start, sweep, false, track);
    final shader = const SweepGradient(
      startAngle: start,
      endAngle: start + sweep,
      colors: [Color(0xFF22E6F5), Color(0xFFB56CFF), Color(0xFFFF477E)],
    ).createShader(rect);
    final glow = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 20
      ..strokeCap = StrokeCap.round
      ..shader = shader
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 12);
    final arc = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 12
      ..strokeCap = StrokeCap.round
      ..shader = shader;
    final v = value <= 0 ? 0.02 + pulse * 0.03 : value;
    canvas.drawArc(rect, start, sweep * v, false, glow);
    canvas.drawArc(rect, start, sweep * v, false, arc);
  }

  @override
  bool shouldRepaint(_NeonGaugePainter old) =>
      old.value != value || old.pulse != pulse;
}
