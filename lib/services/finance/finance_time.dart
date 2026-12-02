// حدود الفترات المالية بتوقيت Asia/Baghdad (UTC+3 ثابت، العراق بلا توقيت صيفي)
// بغض النظر عن توقيت الجهاز. الحركات الأصلية لا تُعدَّل: نحسب فقط «الوقت الجداري ببغداد».
// القيمة المرجَّعة DateTime بعلامة UTC تحمل ساعة الجدار ببغداد (لا تُستعمل كلحظة مطلقة).

class BaghdadTime {
  static const Duration offset = Duration(hours: 3);

  static final RegExp _zone = RegExp(r'(Z|[+-]\d{2}:?\d{2})$');
  static final RegExp _dateOnly = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$');
  static final RegExp _ymdSlash = RegExp(
      r'^(\d{4})/(\d{1,2})/(\d{1,2})(?:[ T](\d{1,2}):(\d{2})(?::(\d{2}))?)?$');
  static final RegExp _dmySlash = RegExp(
      r'^(\d{1,2})/(\d{1,2})/(\d{4})(?:[ T](\d{1,2}):(\d{2})(?::(\d{2}))?)?$');

  /// الوقت الجداري ببغداد للحظة مطلقة.
  static DateTime fromInstant(DateTime instant) =>
      instant.toUtc().add(offset);

  /// الآن ببغداد (يمكن تمرير [now] للاختبار).
  static DateTime nowWall([DateTime? now]) => fromInstant(now ?? DateTime.now());

  /// يحلّل قيمة حركة (ISO بمنطقة، أو بلا منطقة = ساعة بغداد، أو تاريخ فقط، أو أرقام Epoch).
  static DateTime? parse(Object? raw) {
    if (raw == null) return null;
    if (raw is num) {
      if (raw <= 0) return null;
      final ms = raw > 100000000000 ? raw.toInt() : (raw * 1000).toInt();
      return fromInstant(DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true));
    }
    final s = '$raw'.trim();
    if (s.isEmpty) return null;
    final d = _dateOnly.firstMatch(s);
    if (d != null) {
      return _mk(int.parse(d.group(1)!), int.parse(d.group(2)!),
          int.parse(d.group(3)!), 12, 0, 0);
    }
    var m = _ymdSlash.firstMatch(s);
    if (m != null) {
      return _mk(int.parse(m.group(1)!), int.parse(m.group(2)!),
          int.parse(m.group(3)!), int.tryParse(m.group(4) ?? '') ?? 12,
          int.tryParse(m.group(5) ?? '') ?? 0, int.tryParse(m.group(6) ?? '') ?? 0);
    }
    m = _dmySlash.firstMatch(s);
    if (m != null) {
      return _mk(int.parse(m.group(3)!), int.parse(m.group(2)!),
          int.parse(m.group(1)!), int.tryParse(m.group(4) ?? '') ?? 12,
          int.tryParse(m.group(5) ?? '') ?? 0, int.tryParse(m.group(6) ?? '') ?? 0);
    }
    final p = DateTime.tryParse(s);
    if (p == null) return null;
    if (_zone.hasMatch(s)) return fromInstant(p); // لحظة مطلقة
    // بلا منطقة: القيمة المكتوبة هي ساعة بغداد نفسها
    return DateTime.utc(p.year, p.month, p.day, p.hour, p.minute, p.second);
  }

  static DateTime? _mk(int y, int mo, int d, int h, int mi, int s) {
    if (mo < 1 || mo > 12 || d < 1 || d > 31 || h > 23 || mi > 59 || s > 59) {
      return null;
    }
    return DateTime.utc(y, mo, d, h, mi, s);
  }

  static String monthKey(DateTime wall) =>
      '${wall.year.toString().padLeft(4, '0')}-${wall.month.toString().padLeft(2, '0')}';

  static String dayKey(DateTime wall) =>
      '${monthKey(wall)}-${wall.day.toString().padLeft(2, '0')}';

  static DateTime startOfDay(DateTime wall) =>
      DateTime.utc(wall.year, wall.month, wall.day);

  static DateTime startOfMonth(DateTime wall) =>
      DateTime.utc(wall.year, wall.month, 1);

  static DateTime startOfNextMonth(DateTime wall) =>
      DateTime.utc(wall.year, wall.month + 1, 1);
}

/// فترة نصف مفتوحة [from, to) بالوقت الجداري ببغداد.
class FinRange {
  final DateTime from;
  final DateTime to;
  const FinRange(this.from, this.to);

  bool contains(DateTime wall) => !wall.isBefore(from) && wall.isBefore(to);

  String get key => '${from.toIso8601String()}|${to.toIso8601String()}';

  static FinRange today([DateTime? now]) {
    final w = BaghdadTime.nowWall(now);
    final s = BaghdadTime.startOfDay(w);
    return FinRange(s, s.add(const Duration(days: 1)));
  }

  /// آخر 7 أيام تنتهي بنهاية اليوم الحالي.
  static FinRange week([DateTime? now]) {
    final w = BaghdadTime.nowWall(now);
    final e = BaghdadTime.startOfDay(w).add(const Duration(days: 1));
    return FinRange(e.subtract(const Duration(days: 7)), e);
  }

  static FinRange month([DateTime? now]) {
    final w = BaghdadTime.nowWall(now);
    return FinRange(
        BaghdadTime.startOfMonth(w), BaghdadTime.startOfNextMonth(w));
  }

  /// يوم بداية دورة الحساب (تفعيلات المشتركين تبدأ 14 وتُقفل 9 من الشهر التالي). يُضبط من إعدادات التطبيق.
  static int cycleStartDay = 14;

  /// مفتاح الدورة (yyyy-MM لشهر بدايتها) التي يقع فيها [wall].
  static String cycleKeyOf(DateTime wall, {int? startDay}) {
    final d = startDay ?? cycleStartDay;
    final start = wall.day >= d
        ? DateTime.utc(wall.year, wall.month, 1)
        : DateTime.utc(wall.year, wall.month - 1, 1);
    return BaghdadTime.monthKey(start);
  }

  /// دورة بمفتاح yyyy-MM لشهر بدايتها: [يوم البداية، نفس اليوم من الشهر التالي).
  /// أيام 10–13 تنتمي للدورة التي تنتهي (فتُقفل حسابياً يوم 9 لكن العمليات المتأخرة لا تضيع).
  static FinRange cycleOf(String key, {int? startDay}) {
    final d = startDay ?? cycleStartDay;
    final p = key.split('-');
    final y = int.parse(p[0]);
    final m = int.parse(p[1]);
    return FinRange(DateTime.utc(y, m, d), DateTime.utc(y, m + 1, d));
  }

  /// دورات مقفولة فعلياً (من إقفال الحساب): كل دورة [from, to) و to = لحظة الإقفال. تُضبط من AppState.
  static List<FinRange> closedCycles = const [];

  /// كل الدورات مرتبة: المقفولة ثم المفتوحة الحالية. الدورة تنتهي لحظة إقفال الحساب وتبدأ الجديدة منها.
  /// قبل أول إقفال: بداية الدورة المفتوحة تُؤخذ من قاعدة يوم البداية (14).
  static List<FinRange> allCycles([DateTime? now]) {
    final closed = [...closedCycles]..sort((a, b) => a.from.compareTo(b.from));
    final openFrom = closed.isNotEmpty
        ? closed.last.to
        : cycleOf(cycleKeyOf(BaghdadTime.nowWall(now))).from;
    return [...closed, FinRange(openFrom, DateTime.utc(9999))];
  }

  /// الدورة المفتوحة الحالية.
  static FinRange cycle([DateTime? now]) => allCycles(now).last;

  /// مفتاح الدورة = بدايتها ISO.
  static String cycleId(FinRange r) => r.from.toIso8601String();

  static FinRange? cycleById(String id) {
    for (final c in allCycles()) {
      if (cycleId(c) == id) return c;
    }
    return null;
  }

  static bool isOpenCycle(FinRange r) => r.to.year >= 9999;

  /// شهر معيّن بصيغة yyyy-MM.
  static FinRange monthOf(String month) {
    final p = month.split('-');
    final y = int.parse(p[0]);
    final m = int.parse(p[1]);
    return FinRange(DateTime.utc(y, m, 1), DateTime.utc(y, m + 1, 1));
  }

  /// كل الأزمنة (للتصفية بلا فترة).
  static final FinRange all =
      FinRange(DateTime.utc(1970), DateTime.utc(9999));
}
