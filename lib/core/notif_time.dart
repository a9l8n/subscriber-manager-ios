import 'arabic_count.dart';
import 'i18n.dart';

/// تنسيق أوقات الإشعارات: الوقت المطلق بتوقيت Asia/Baghdad (UTC+3 بلا توقيت صيفي)
/// والوقت النسبي بعربية سليمة (مفرد/مثنى/جمع) أو بالإنجليزية، وتصنيف اليوم/أمس.
/// كل المدخلات لحظات مطلقة؛ الجهاز لا يؤثر بالمنطقة الزمنية.
class NotifTime {
  const NotifTime._();

  static const _baghdad = Duration(hours: 3);

  /// الوقت الجداري ببغداد (يُعامل كـUTC للقراءة فقط).
  static DateTime wall(DateTime instant) => instant.toUtc().add(_baghdad);

  /// يحوّل نص وقت من البوابة إلى لحظة مطلقة: مع Z أو إزاحة يُحترم كما هو، وبلا
  /// منطقة يُعدّ وقتاً جدارياً ببغداد (لا بتوقيت الجهاز). null إن لم يُفهم.
  static DateTime? parsePortal(Object? raw) {
    final text = '${raw ?? ''}'.trim();
    if (text.isEmpty) return null;
    final parsed = DateTime.tryParse(text);
    if (parsed == null) return null;
    final hasZone = RegExp(r'(Z|[+-]\d{2}:?\d{2})$', caseSensitive: false).hasMatch(text);
    if (hasZone) return parsed.toUtc();
    return DateTime.utc(parsed.year, parsed.month, parsed.day, parsed.hour,
            parsed.minute, parsed.second, parsed.millisecond)
        .subtract(_baghdad);
  }

  static String _two(int n) => n.toString().padLeft(2, '0');

  static String dayKey(DateTime instant) {
    final w = wall(instant);
    return '${w.year}-${_two(w.month)}-${_two(w.day)}';
  }

  /// فرق الأيام التقويمية ببغداد (now − at).
  static int daysBetween(DateTime at, DateTime now) {
    final a = wall(at), n = wall(now);
    return DateTime.utc(n.year, n.month, n.day)
        .difference(DateTime.utc(a.year, a.month, a.day))
        .inDays;
  }

  /// 2026/12/09 ببغداد.
  static String date(DateTime instant) {
    final w = wall(instant);
    return '${w.year}/${_two(w.month)}/${_two(w.day)}';
  }

  /// 7:19 ص / 7:19 PM.
  static String clock(DateTime instant) {
    final w = wall(instant);
    final h = w.hour % 12 == 0 ? 12 : w.hour % 12;
    final pm = w.hour >= 12;
    final suffix = Tr.isEnglish ? (pm ? 'PM' : 'AM') : (pm ? 'م' : 'ص');
    return '$h:${_two(w.minute)} $suffix';
  }

  /// التاريخ والساعة الفعلية: «2026/12/09 7:19 ص».
  static String absolute(DateTime instant) => '${date(instant)} ${clock(instant)}';

  /// الوقت النسبي. المستقبل (انحراف ساعة صغير) يُعامل «هسه».
  static String relative(DateTime at, DateTime now) {
    final d = now.toUtc().difference(at.toUtc());
    final mins = d.inMinutes;
    if (mins < 1) return Tr.isEnglish ? 'Just now' : 'هسه';
    if (Tr.isEnglish) {
      if (mins < 60) return '$mins ${mins == 1 ? 'minute' : 'minutes'} ago';
      if (d.inHours < 24) {
        return '${d.inHours} ${d.inHours == 1 ? 'hour' : 'hours'} ago';
      }
      return '${d.inDays} ${d.inDays == 1 ? 'day' : 'days'} ago';
    }
    if (mins < 60) return 'قبل ${_ar(mins, 'دقيقة', 'دقيقتين', 'دقائق')}';
    if (d.inHours < 24) {
      return 'قبل ${_ar(d.inHours, 'ساعة', 'ساعتين', 'ساعات')}';
    }
    final days = d.inDays;
    return 'قبل ${_ar(days, 'يوم', 'يومين', 'أيام', many: 'يوماً')}';
  }

  static String _ar(int n, String one, String two, String few, {String? many}) =>
      ArabicCount.unit(n, one, two, few, many ?? one);

  /// «قبل 7 ساعات · 2026/12/09 7:19 ص» — النسبي للقريب ثم المطلق دائماً.
  static String full(DateTime at, DateTime now) =>
      '${relative(at, now)} · ${absolute(at)}';

  /// تصنيف القائمة: اليوم، أمس، وإلا تاريخ اليوم نفسه (2026/12/05).
  static String dayLabel(DateTime at, DateTime now) {
    final days = daysBetween(at, now);
    if (days <= 0) return Tr.t('اليوم');
    if (days == 1) return Tr.t('أمس');
    return date(at);
  }
}
