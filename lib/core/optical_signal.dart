/// تصنيف الإشارة الضوئية (RX بوحدة dBm) — مصدر واحد للتفاصيل والإحصائيات.
/// الحدود نفسها بمحرك الذكاء: حساسية الجهاز −27 وهامش «ضعيفة» 3 dB.
enum OpticalLevel { unknown, overload, excellent, good, weak, bad }

class OpticalSignal {
  const OpticalSignal._();

  static const double sensitivityDbm = -27;
  static const double weakMargin = 3;

  /// أعلى من هذا الحد الإشارة قوية زيادة (احتمال إشباع بالمستقبل).
  static const double overloadDbm = -8;

  /// مقياس العداد (من الأضعف لليسار إلى الأقوى لليمين).
  static const double scaleMin = -35;
  static const double scaleMax = -5;

  static OpticalLevel classify(double? rx) {
    if (rx == null || rx.isNaN || rx.isInfinite) return OpticalLevel.unknown;
    if (rx > overloadDbm) return OpticalLevel.overload;
    if (rx < sensitivityDbm) return OpticalLevel.bad;
    if (rx < sensitivityDbm + weakMargin) return OpticalLevel.weak;
    if (rx >= -20) return OpticalLevel.excellent;
    return OpticalLevel.good;
  }

  static String label(OpticalLevel l) => switch (l) {
        OpticalLevel.unknown => 'غير معروفة',
        OpticalLevel.overload => 'قوية زايد',
        OpticalLevel.excellent => 'ممتازة',
        OpticalLevel.good => 'زينة',
        OpticalLevel.weak => 'ضعيفة',
        OpticalLevel.bad => 'سيئة',
      };

  /// نسبة موضع القيمة على المقياس 0..1 (للرسم).
  static double fraction(double rx) =>
      ((rx - scaleMin) / (scaleMax - scaleMin)).clamp(0.0, 1.0);
}
