import 'dart:math' as math;
import '../core/i18n.dart';

import 'package:flutter/material.dart';

import '../core/optical_signal.dart';

/// عداد OPTICAL RADAR الدائري لقوة الاستقبال الضوئي. رسم ثابت بلا أنيميشن مستمر
/// ولا توهج: قوس مدرّج بمناطق لونية + مؤشر + القيمة والتصنيف بالمنتصف.
/// التدريج LTR دائماً (الضعيف يسار والقوي يمين) حتى بالواجهة العربية RTL.
class OpticalRadar extends StatelessWidget {
  const OpticalRadar({
    super.key,
    required this.rxDbm,
    this.size = 187,
    this.spec = OpticalSpec.classB,
    this.readingAt,
    this.onRefresh,
    this.refreshing = false,
    this.failedRefresh = false,
  });

  final double? rxDbm;

  /// 187 = 220 مصغَّراً 15%.
  final double size;

  /// حدود فئة الجهاز؛ بدون فئة مؤكدة (confirmed=false) يظهر «تقييم مبدئي».
  final OpticalSpec spec;
  final DateTime? readingAt;

  /// زر «حدّث» (اختياري). [refreshing]/[failedRefresh] تُظهران حالة التحديث والفشل بوضوح.
  final VoidCallback? onRefresh;
  final bool refreshing;
  final bool failedRefresh;

  /// قوس 270° و60 تدريجة (كل 5 تدريجات تدريجة رئيسية).
  static const int tickCount = 60;
  static const double sweepDegrees = 270;

  static Color colorOf(OpticalLevel l) => Color(OpticalSignal.colorValue(l));

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final a = OpticalSignal.assess(rxDbm, spec: spec, at: readingAt);
    final level = a.level;
    final color = colorOf(level);
    final hasFooter = readingAt != null || onRefresh != null || a.preliminary;
    final radar = Semantics(
      label: rxDbm == null
          ? 'ماكو قراءة للإشارة الضوئية'
          : Tr.p('الإشارة الضوئية {0} ديسيبل، {1}', [rxDbm!.toStringAsFixed(2), OpticalSignal.label(level)]),
      child: SizedBox(
        width: size,
        height: size,
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: CustomPaint(
            painter: _RadarPainter(
              rx: rxDbm,
              color: color,
              spec: spec,
              track: cs.outlineVariant.withOpacity(.55),
              tick: cs.onSurfaceVariant.withOpacity(.55),
              ring: cs.outlineVariant.withOpacity(.35),
              dotRim: cs.surface,
              label: cs.onSurfaceVariant,
            ),
            // لا نحسب الحجم من حجم الخط: كل نص داخل FittedBox حتى لا يطلع Overflow
            child: Center(
              child: SizedBox(
                width: size * .52,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    // الرقم والإشارة السالبة والوحدة LTR دائماً حتى لا ينعكس ترتيبها بالـRTL
                    Directionality(
                      textDirection: TextDirection.ltr,
                      child: Text(
                        rxDbm == null ? '—' : rxDbm!.toStringAsFixed(2),
                        style: TextStyle(
                            fontSize: size * .2,
                            fontWeight: FontWeight.w900,
                            color: color),
                      ),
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
    if (!hasFooter) return radar;
    final footer = <Widget>[
      if (a.stale)
        Text(Tr.p('تحتاج تحديث · آخر قراءة {0}', [OpticalSignal.ago(readingAt!)]),
            key: const ValueKey('radar-stale'),
            textAlign: TextAlign.center,
            style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w800,
                color: Color(0xFFE9A200)))
      else if (readingAt != null)
        Text(
            '${OpticalSignal.ageLabel(OpticalSignal.ageOf(readingAt))} · ${OpticalSignal.ago(readingAt!)}',
            key: const ValueKey('radar-age'),
            textAlign: TextAlign.center,
            style: TextStyle(
                fontSize: 12,
                color: OpticalSignal.ageOf(readingAt) == ReadingAge.old
                    ? const Color(0xFFE9A200)
                    : cs.onSurfaceVariant)),
      if (a.preliminary)
        Text(Tr.p('تقييم مبدئي: فئة الجهاز ({0}) غير مؤكدة', [spec.cls]),
            key: const ValueKey('radar-prelim'),
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
      if (failedRefresh)
        Text(Tr.t('ما گدرنا نحدّث القراءة، تبقى آخر قراءة محفوظة'),
            key: ValueKey('radar-failed'),
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 11.5, color: Color(0xFFD64545))),
      if (onRefresh != null || refreshing)
        refreshing
            ? const Padding(
                padding: EdgeInsets.only(top: 4),
                child: SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2)))
            : TextButton.icon(
                key: const ValueKey('radar-refresh'),
                onPressed: onRefresh,
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: Text(Tr.t('حدّث')),
                style:
                    TextButton.styleFrom(visualDensity: VisualDensity.compact),
              ),
    ];
    return Column(mainAxisSize: MainAxisSize.min, children: [radar, ...footer]);
  }
}

class _RadarPainter extends CustomPainter {
  _RadarPainter(
      {required this.rx,
      required this.color,
      required this.spec,
      required this.track,
      required this.tick,
      required this.ring,
      required this.dotRim,
      required this.label});

  final double? rx;
  final Color color;
  final OpticalSpec spec;
  final Color label;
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

    // نطاقات الألوان من حدود فئة الجهاز (حساسية/تشبع)، لا أرقام ثابتة لكل الأجهزة
    final sens = spec.sensitivity, over = spec.overload;
    zone(OpticalSignal.scaleMin, sens, OpticalRadar.colorOf(OpticalLevel.bad));
    zone(sens, sens + OpticalSignal.weakMargin,
        OpticalRadar.colorOf(OpticalLevel.weak));
    zone(sens + OpticalSignal.weakMargin, sens + 7,
        OpticalRadar.colorOf(OpticalLevel.good));
    zone(sens + 7, over, OpticalRadar.colorOf(OpticalLevel.excellent));
    zone(over, OpticalSignal.scaleMax, OpticalRadar.colorOf(OpticalLevel.overload));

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

    // قيم حدود المقياس (LTR): الأضعف يسار الأسفل والأقوى يمين الأسفل، وحدّا الفئة على القوس
    void text(String t, double dbm, {bool inside = false}) {
      final ang = _start + _sweep * OpticalSignal.fraction(dbm);
      final d = Offset(math.cos(ang), math.sin(ang));
      final tp = TextPainter(
        text: TextSpan(
            text: t,
            style: TextStyle(
                fontSize: size.width * .052, color: label, fontWeight: FontWeight.w700)),
        textDirection: TextDirection.ltr,
      )..layout();
      final r = inside ? tickOuter - 22 : outer + 1;
      final at = c + d * r - Offset(tp.width / 2, tp.height / 2);
      tp.paint(canvas, at);
    }

    text(OpticalSignal.scaleMin.toStringAsFixed(0), OpticalSignal.scaleMin,
        inside: true);
    text(OpticalSignal.scaleMax.toStringAsFixed(0), OpticalSignal.scaleMax,
        inside: true);
    text(spec.sensitivity.toStringAsFixed(0), spec.sensitivity, inside: true);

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
      o.spec.sensitivity != spec.sensitivity ||
      o.spec.overload != spec.overload ||
      o.label != label ||
      o.track != track ||
      o.tick != tick ||
      o.ring != ring ||
      o.dotRim != dotRim;
}
