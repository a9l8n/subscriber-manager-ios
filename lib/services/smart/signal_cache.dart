/// آخر قراءة ضوئية (RX) فعلية لكل مشترك، تُسجَّل عندما يجلبها التطبيق من المشروع الوطني
/// (مثل فتح تفاصيل المشترك). لا تُخترع قيم: بدون قراءة فعلية لا يظهر تنبيه فني.
class SignalReading {
  final double? rxDbm;
  final String status; // 'Up' | 'Down' | ''
  final DateTime at;
  const SignalReading(this.rxDbm, this.status, this.at);

  Map<String, dynamic> toJson() =>
      {'rx': rxDbm, 'st': status, 'at': at.toIso8601String()};

  static SignalReading? fromJson(Object? v) {
    if (v is! Map) return null;
    final at = DateTime.tryParse('${v['at'] ?? ''}');
    if (at == null) return null;
    final rx = v['rx'];
    return SignalReading(rx is num ? rx.toDouble() : null, '${v['st'] ?? ''}', at);
  }
}

class SignalCache {
  SignalCache._();

  static final Map<String, SignalReading> _byUser = {};

  /// تُستدعى بعد كل قراءة ناجحة؛ [persist] يحفظ الخريطة (يُمرَّر من AppState).
  static void record(String username, String status, double? rx,
      {DateTime? now, void Function(Map<String, dynamic>)? persist}) {
    final key = username.trim().toLowerCase();
    if (key.isEmpty) return;
    final at = now ?? DateTime.now();
    final old = _byUser[key];
    final same = old != null &&
        old.status == status &&
        old.rxDbm == rx &&
        at.difference(old.at).inHours < 6;
    if (same) return;
    _byUser[key] = SignalReading(rx, status, at);
    persist?.call(export());
  }

  static SignalReading? of(String username) =>
      _byUser[username.trim().toLowerCase()];

  static Map<String, dynamic> export() =>
      {for (final e in _byUser.entries) e.key: e.value.toJson()};

  static void load(Object? raw) {
    _byUser.clear();
    if (raw is! Map) return;
    for (final e in raw.entries) {
      final r = SignalReading.fromJson(e.value);
      if (r != null) _byUser['${e.key}'] = r;
    }
  }

  static bool get isEmpty => _byUser.isEmpty;

  static void clearForTest() => _byUser.clear();
}
