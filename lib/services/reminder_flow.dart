/// منطق التذكير بلا واجهة (يُختبر مباشرة): تطبيع الهاتف، منع التكرار غير المقصود، ونص الحالة.
/// فتح واتساب ليس دليل إرسال: التسجيل يتم فقط بعد تأكيد المستخدم.
class ReminderFlow {
  const ReminderFlow._();

  /// رقم دولي لواتساب (964…) أو null إن كان الرقم غير صالح/مفقوداً.
  static String? normalizePhone(String raw) {
    var p = raw.replaceAll(RegExp(r'[^0-9]'), '');
    if (p.startsWith('00')) p = p.substring(2);
    if (p.startsWith('0')) p = '964${p.substring(1)}';
    if (p.length == 10 && p.startsWith('7')) p = '964$p';
    return p.length < 8 ? null : p;
  }

  static bool sentToday(DateTime? last, DateTime now) =>
      last != null &&
      last.year == now.year &&
      last.month == now.month &&
      last.day == now.day;

  static String _clock(DateTime t) {
    final h12 = t.hour % 12 == 0 ? 12 : t.hour % 12;
    final mm = t.minute.toString().padLeft(2, '0');
    return '$h12:$mm ${t.hour < 12 ? 'ص' : 'م'}';
  }

  /// «تم التذكير اليوم 3:20 م» / «آخر تذكير: قبل N يوم» / «لم يُذكَّر بعد».
  static String statusLabel(DateTime? last, DateTime now) {
    if (last == null) return 'لم يُذكَّر بعد';
    if (sentToday(last, now)) return 'تم التذكير اليوم ${_clock(last)}';
    final days = DateTime(now.year, now.month, now.day)
        .difference(DateTime(last.year, last.month, last.day))
        .inDays;
    return days == 1 ? 'آخر تذكير: أمس' : 'آخر تذكير: قبل $days يوم';
  }
}
