import 'app_state.dart';
import 'reminder_flow.dart';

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

  /// نص جاهز: «تم التذكير اليوم 3:20 م» / «آخر تذكير: قبل N يوم» / «لم يُذكَّر بعد»
  static String label(String id) =>
      ReminderFlow.statusLabel(lastAt(id), DateTime.now());
}
