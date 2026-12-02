/// تصنيف الإشارة الضوئية (RX بوحدة dBm) — مصدر واحد للتفاصيل والإحصائيات والرادار والتشخيص والإشعارات.
/// الحدود حسب فئة الجهاز الضوئية (B+ / C+) عند معرفتها؛ بدونها تُعتمد B+ كتقييم مبدئي غير مؤكد.
enum OpticalLevel { unknown, overload, excellent, good, weak, bad }

/// عمر القراءة الفعلية (وقت جلبها من الجهاز لا وقت تحميلها من الكاش).
enum ReadingAge { fresh, saved, old, needsRefresh, none }

/// مصادر العتبات (توثيق):
/// - ITU-T G.984.2 (GPON): الفئة B+ حساسية المستقبل −27 dBm وحد التشبع −8 dBm؛ الفئة C+ −32 / −12 dBm.
/// - القيمة المقروءة من `/api/subscriptions/device/ont` (rxPower) هي استقبال الـONU، ولا تُخلط
///   مع استقبال الـOLT (غير متاح من الـAPI، فلا يُعرض ولا يُستنتج).
/// - «النطاق المريح» = 7 dB فأكثر فوق الحساسية؛ القريب من الحد الأدنى لا يُعتبر ممتازاً.
/// - حد الحساسية والتشبع هما حدّا العمل الأقصيان، وليسا نطاق التشغيل المريح؛ لذلك الهامش (3 dB) يُعدّ «ضعيفة».
/// - فئة الجهاز لا تُستنتج من قيمة RX؛ بدون فئة مؤكدة يكون التقييم «مبدئي».
const String kOpticalThresholdSources =
    'ITU-T G.984.2 (B+ −27/−8, C+ −32/−12 dBm), ONU RX only';

/// حدود الاستقبال لفئة جهاز: الحساسية وحد التشبع. [confirmed] = اختارها المستخدم أو عُرفت من الموديل.
class OpticalSpec {
  final String cls;
  final double sensitivity;
  final double overload;
  final bool confirmed;
  const OpticalSpec(this.cls, this.sensitivity, this.overload,
      {this.confirmed = false});

  /// B+ ‎(−27/−8 dBm) و C+ ‎(−32/−12 dBm): الفئتان الشائعتان بـGPON.
  static const classB = OpticalSpec('B+', -27, -8);
  static const classC = OpticalSpec('C+', -32, -12);

  static OpticalSpec forClass(String cls, {bool confirmed = false}) =>
      cls == 'C+'
          ? OpticalSpec('C+', classC.sensitivity, classC.overload,
              confirmed: confirmed)
          : OpticalSpec('B+', classB.sensitivity, classB.overload,
              confirmed: confirmed);

  /// الهامش الضوئي = RX − حد الحساسية.
  double? marginOf(double? rx) => rx == null ? null : rx - sensitivity;
}

/// تقييم جاهز للعرض: المستوى + هل التقييم مبدئي + هل القراءة قديمة.
class OpticalAssessment {
  final double? rx;
  final OpticalLevel level;
  final OpticalSpec spec;
  final DateTime? at;
  final bool stale;
  const OpticalAssessment(this.rx, this.level, this.spec, this.at, this.stale);

  /// بلا فئة مؤكدة: التقييم مبدئي ولا يُقدَّم قطعياً (ولا يُعتبر ممتازاً اعتماداً على افتراض).
  bool get preliminary => !spec.confirmed && rx != null;
  double? get marginDb => spec.marginOf(rx);
}

class OpticalSignal {
  const OpticalSignal._();

  static const double sensitivityDbm = -27;
  static const double weakMargin = 3;

  /// أعلى من هذا الحد الإشارة قوية زيادة (احتمال إشباع بالمستقبل).
  static const double overloadDbm = -8;

  /// مقياس العداد (من الأضعف لليسار إلى الأقوى لليمين).
  static const double scaleMin = -35;
  static const double scaleMax = -5;

  /// عمر القراءة الذي تُعتبر بعده «تحتاج تحديث» (يطابق مهلة محرك الذكاء 72 ساعة).
  static const int staleHours = 72;

  /// تصنيف عمر القراءة (منفصل تماماً عن جدول المزامنة؛ لا يعني طلباً كل ساعة).
  static ReadingAge ageOf(DateTime? at, {DateTime? now}) {
    if (at == null) return ReadingAge.none;
    final h = (now ?? DateTime.now()).difference(at).inMinutes / 60.0;
    if (h < 1) return ReadingAge.fresh;
    if (h < 24) return ReadingAge.saved;
    if (h < staleHours) return ReadingAge.old;
    return ReadingAge.needsRefresh;
  }

  static String ageLabel(ReadingAge a) => switch (a) {
        ReadingAge.fresh => 'قراءة حديثة',
        ReadingAge.saved => 'قراءة محفوظة',
        ReadingAge.old => 'قراءة قديمة',
        ReadingAge.needsRefresh => 'تحتاج تحديث',
        ReadingAge.none => 'ماكو قراءة',
      };

  /// [sensitivity]/[overload] من فئة الجهاز؛ الافتراضي B+ (−27/−8).
  /// «ممتازة» = 7 dB أو أكثر فوق الحساسية (−20 لـB+).
  static OpticalLevel classify(double? rx,
      {double sensitivity = sensitivityDbm, double overload = overloadDbm}) {
    if (rx == null || rx.isNaN || rx.isInfinite) return OpticalLevel.unknown;
    if (rx > overload) return OpticalLevel.overload;
    if (rx < sensitivity) return OpticalLevel.bad;
    if (rx < sensitivity + weakMargin) return OpticalLevel.weak;
    if (rx >= sensitivity + 7) return OpticalLevel.excellent;
    return OpticalLevel.good;
  }

  /// المقيّم الموحّد: كل الشاشات تستدعيه بدل عتبات خاصة بها.
  static OpticalAssessment assess(double? rx,
      {OpticalSpec spec = OpticalSpec.classB, DateTime? at, DateTime? now}) {
    final stale = ageOf(at, now: now) == ReadingAge.needsRefresh;
    return OpticalAssessment(
        rx,
        classify(rx, sensitivity: spec.sensitivity, overload: spec.overload),
        spec,
        at,
        stale);
  }

  /// لون دلالي موحّد للقيمة (يُستعمل لنص RX نفسه أيضاً لا السماوي دائماً).
  static const _colors = {
    OpticalLevel.excellent: 0xFF22A06B,
    OpticalLevel.good: 0xFF56AD62,
    OpticalLevel.weak: 0xFFE9A200,
    OpticalLevel.bad: 0xFFD64545,
    OpticalLevel.overload: 0xFF3B82F6,
    OpticalLevel.unknown: 0xFF8A8F98,
  };
  static int colorValue(OpticalLevel l) => _colors[l]!;

  static String label(OpticalLevel l) => switch (l) {
        OpticalLevel.unknown => 'ماكو قراءة',
        OpticalLevel.overload => 'قوية زايد',
        OpticalLevel.excellent => 'ممتازة',
        OpticalLevel.good => 'زينة',
        OpticalLevel.weak => 'ضعيفة',
        OpticalLevel.bad => 'سيئة',
      };

  /// نسبة موضع القيمة على المقياس 0..1 (للرسم).
  static double fraction(double rx) =>
      ((rx - scaleMin) / (scaleMax - scaleMin)).clamp(0.0, 1.0);

  /// عمر القراءة بعربي سليم بالمفرد والمثنى والجمع: قبل ساعتين، قبل 7 ساعات، قبل 15 ساعة.
  static String ago(DateTime at, {DateTime? now}) {
    final d = (now ?? DateTime.now()).difference(at);
    if (d.inMinutes < 1) return 'هسه';
    if (d.inMinutes < 60) {
      return 'قبل ${_unit(d.inMinutes, 'دقيقة', 'دقيقتين', 'دقايق', 'دقيقة')}';
    }
    if (d.inHours < 24) {
      return 'قبل ${_unit(d.inHours, 'ساعة', 'ساعتين', 'ساعات', 'ساعة')}';
    }
    return 'قبل ${_unit(d.inDays, 'يوم', 'يومين', 'أيام', 'يوم')}';
  }

  /// 1 مفرد، 2 مثنى، 3–10 جمع، 11+ مفرد (قاعدة العدد العربية).
  static String _unit(int n, String one, String two, String few, String many) {
    if (n == 1) return one;
    if (n == 2) return two;
    if (n >= 3 && n <= 10) return '$n $few';
    return '$n $many';
  }
}
