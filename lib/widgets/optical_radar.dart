import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../core/optical_signal.dart';

/// عداد OPTICAL RADAR الدائري لقوة الاستقبال الضوئي. رسم ثابت بلا أنيميشن مستمر
/// ولا توهج: قوس مدرّج بمناطق لونية + مؤشر + القيمة والتصنيف بالمنتصف.
/// التدريج LTR دائماً (الضعيف يسار والقوي يمين) حتى بالواجهة العربية RTL.
class OpticalRadar extends StatelessWidget {
  const OpticalRadar({super.key, required this.rxDbm, this.size = 220});

  final double? rxDbm;
  final double size;

  /// قوس 270° و60 تدريجة (كل 5 تدريجات تدريجة رئيسية).
  static const int tickCount = 60;
  static const double sweepDegrees = 270;

  static Color colorOf(OpticalLevel l) => switch (l) {
        OpticalLevel.excellent => const Color(0xFF22A06B),
        OpticalLevel.good => const Color(0xFF56AD62),
        OpticalLevel.weak => const Color(0xFFE9A200),
        OpticalLevel.bad => const Color(0xFFD64545),
        OpticalLevel.overload => const Color(0xFF3B82F6),
        OpticalLevel.unknown => const Color(0xFF8A8F98),
      };

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final level = OpticalSignal.classify(rxDbm);
    final color = colorOf(level);
    return Semantics(
      label: rxDbm == null
          ? 'الإشارة الضوئية غير معروفة'
          : 'الإشارة الضوئية ${rxDbm!.toStringAsFixed(2)} ديسيبل، ${OpticalSignal.label(level)}',
      child: SizedBox(
        width: size,
        height: size,
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: CustomPaint(
            painter: _RadarPainter(
              rx: rxDbm,
              color: color,
              track: cs.outlineVariant.withOpacity(.55),
              tick: cs.onSurfaceVariant.withOpacity(.55),
              ring: cs.outlineVariant.withOpacity(.35),
              dotRim: cs.surface,
            ),
            // لا نحسب الحجم من حجم الخط: كل نص داخل FittedBox حتى لا يطلع Overflow
            child: Center(
              child: SizedBox(
                width: size * .52,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Text(
                      rxDbm == null ? '—' : rxDbm!.toStringAsFixed(2),
                      style: TextStyle(
                          fontSize: size * .2,
                          fontWeight: FontWeight.w900,
                          color: color),
                    ),
                    Text('dBm',
                        style: TextStyle(
                            fontSize: 11, color: cs.onSurfaceVariant)),
                    const SizedBox(height: 2),
                    Directionality(
                      textDirection: TextDirection.rtl,
                      child: Text(OpticalSignal.label(level),
                          style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w800,
                              color: color)),
                    ),
                  ]),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RadarPainter extends CustomPainter {
  _RadarPainter(
      {required this.rx,
      required this.color,
      required this.track,
      required this.tick,
      required this.ring,
      required this.dotRim});

  final double? rx;
  final Color color;
  final Color track;
  final Color tick;
  final Color ring;
  final Color dotRim;

  static const _start = math.pi * .75; // 135° (أسفل اليسار)
  static const _sweep = math.pi * 1.5; // 270°

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final outer = size.width / 2 - 6;
    final stroke = size.width * .055;
    final arcR = outer - stroke / 2;
    final rect = Rect.fromCircle(center: c, radius: arcR);
    Paint line(Color col, double w, [StrokeCap cap = StrokeCap.butt]) => Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = w
      ..strokeCap = cap
      ..color = col;

    // حلقات داخلية (خطوط رفيعة ثابتة)
    for (final f in const [.74, .6, .46]) {
      canvas.drawCircle(c, outer * f, line(ring, 1));
    }
    // مسار القوس + مناطق التصنيف
    canvas.drawArc(rect, _start, _sweep, false, line(track, stroke));
    void zone(double from, double to, Color col) {
      final a = OpticalSignal.fraction(from), b = OpticalSignal.fraction(to);
      canvas.drawArc(rect, _start + _sweep * a, _sweep * (b - a), false,
          line(col.withOpacity(.85), stroke));
    }

    zone(OpticalSignal.scaleMin, -27, const Color(0xFFD64545));
    zone(-27, -24, const Color(0xFFE9A200));
    zone(-24, -20, const Color(0xFF56AD62));
    zone(-20, -8, const Color(0xFF22A06B));
    zone(-8, OpticalSignal.scaleMax, const Color(0xFF3B82F6));

    // 60 تدريجة داخل القوس (الرئيسية كل 5)
    final tickOuter = arcR - stroke / 2 - 3;
    for (var i = 0; i <= OpticalRadar.tickCount; i++) {
      final ang = _start + _sweep * i / OpticalRadar.tickCount;
      final major = i % 5 == 0;
      final len = major ? 9.0 : 5.0;
      final d = Offset(math.cos(ang), math.sin(ang));
      canvas.drawLine(c + d * tickOuter, c + d * (tickOuter - len),
          line(tick, major ? 1.6 : 1));
    }

    // مؤشر نقطي على القوس (بدون إبرة ولا توهج)
    final v = rx;
    if (v == null) return;
    final ang = _start + _sweep * OpticalSignal.fraction(v);
    final tip = c + Offset(math.cos(ang), math.sin(ang)) * arcR;
    canvas.drawCircle(tip, stroke * .72, Paint()..color = dotRim);
    canvas.drawCircle(tip, stroke * .52, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_RadarPainter o) =>
      o.rx != rx ||
      o.color != color ||
      o.track != track ||
      o.tick != tick ||
      o.ring != ring ||
      o.dotRim != dotRim;
}
