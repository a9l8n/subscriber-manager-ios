import 'app_state.dart';

/// آخر تذكير واتساب أُرسل لكل مشترك (يُحفظ في الإعدادات ويدخل بالنسخ الاحتياطي).
class ReminderLog {
  static Map<String, dynamic> get _map {
    final v = AppState.i.settings['reminderLog'];
    return v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};
  }

  static Future<void> record(String id) async {
    if (id.isEmpty) return;
    final m = _map..[id] = DateTime.now().toIso8601String();
    await AppState.i.setSetting('reminderLog', m);
  }

  static DateTime? lastAt(String id) => DateTime.tryParse('${_map[id] ?? ''}');

  /// نص جاهز: «آخر تذكير: اليوم / قبل N يوم» أو «لم يُذكَّر بعد»
  static String label(String id) {
    final at = lastAt(id);
    if (at == null) return 'لم يُذكَّر بعد';
    final now = DateTime.now();
    final days = DateTime(now.year, now.month, now.day)
        .difference(DateTime(at.year, at.month, at.day))
        .inDays;
    return days <= 0 ? 'آخر تذكير: اليوم' : 'آخر تذكير: قبل $days يوم';
  }
}
