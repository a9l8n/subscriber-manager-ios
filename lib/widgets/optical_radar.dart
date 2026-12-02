import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../core/optical_signal.dart';

/// عداد OPTICAL RADAR الدائري لقوة الاستقبال الضوئي. رسم ثابت بلا أنيميشن مستمر
/// ولا توهج: قوس مدرّج بمناطق لونية + مؤشر + القيمة والتصنيف بالمنتصف.
/// التدريج LTR دائماً (الضعيف يسار والقوي يمين) حتى بالواجهة العربية RTL.
class OpticalRadar extends StatelessWidget {
  const OpticalRadar({super.key, required this.rxDbm, this.size = 170});

  final double? rxDbm;
  final double size;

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
        height: size * .82,
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: CustomPaint(
            painter: _RadarPainter(
              rx: rxDbm,
              color: color,
              track: cs.outlineVariant.withOpacity(.55),
              needle: cs.onSurface,
            ),
            child: Align(
              alignment: const Alignment(0, .28),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Text(
                  rxDbm == null ? '—' : rxDbm!.toStringAsFixed(2),
                  style: TextStyle(
                      fontSize: size * .17,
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
    );
  }
}

class _RadarPainter extends CustomPainter {
  _RadarPainter(
      {required this.rx,
      required this.color,
      required this.track,
      required this.needle});

  final double? rx;
  final Color color;
  final Color track;
  final Color needle;

  static const _start = math.pi * .8;
  static const _sweep = math.pi * 1.4;

  @override
  void paint(Canvas canvas, Size size) {
    final stroke = size.width * .075;
    final c = Offset(size.width / 2, size.height * .62);
    final r = size.width / 2 - stroke;
    final rect = Rect.fromCircle(center: c, radius: r);
    Paint arc(Color col, [double w = 0]) => Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = w == 0 ? stroke : w
      ..strokeCap = StrokeCap.butt
      ..color = col;
    canvas.drawArc(rect, _start, _sweep, false, arc(track));
    // مناطق التصنيف على المقياس: سيئ | ضعيف | زين | ممتاز | زايد
    void zone(double from, double to, Color col) {
      final a = OpticalSignal.fraction(from), b = OpticalSignal.fraction(to);
      canvas.drawArc(rect, _start + _sweep * a, _sweep * (b - a), false,
          arc(col.withOpacity(.85)));
    }

    zone(OpticalSignal.scaleMin, -27, const Color(0xFFD64545));
    zone(-27, -24, const Color(0xFFE9A200));
    zone(-24, -20, const Color(0xFF56AD62));
    zone(-20, -8, const Color(0xFF22A06B));
    zone(-8, OpticalSignal.scaleMax, const Color(0xFF3B82F6));
    final v = rx;
    if (v == null) return;
    final ang = _start + _sweep * OpticalSignal.fraction(v);
    final tip = c + Offset(math.cos(ang), math.sin(ang)) * (r + stroke * .8);
    final base = c + Offset(math.cos(ang), math.sin(ang)) * (r - stroke * 1.5);
    canvas.drawLine(base, tip, arc(needle, 3)..strokeCap = StrokeCap.round);
    canvas.drawCircle(tip, stroke * .42, Paint()..color = color);
    canvas.drawCircle(
        tip,
        stroke * .42,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = needle);
  }

  @override
  bool shouldRepaint(_RadarPainter o) =>
      o.rx != rx || o.color != color || o.track != track || o.needle != needle;
}
