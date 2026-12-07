// تخطيط التنبيهات المالية (ما يُجدول ولمن) كدوال نقية بلا Flutter/إضافات، فتُختبر بدقة.
// الجدولة الفعلية تبقى في NotificationService.
typedef AlertItem = ({String name, DateTime day});

class NotificationPlan {
  /// مدة مرور الدين المسموحة 7/10/15 وإلا 10
  static int overdueDays(Object? v) =>
      v is int && (v == 7 || v == 10 || v == 15) ? v : 10;

  /// مدينون مضى على آخر استحقاق لهم [days] يوماً، مرتبون بالأقرب.
  /// يُستثنى من دينه صفر (سُدِّد).
  static List<AlertItem> debtOverdue({
    required Iterable<Map<String, dynamic>> customers,
    required Iterable<Map<String, dynamic>> transactions,
    required double Function(Map<String, dynamic> customer) debtOf,
    required int days,
  }) {
    final latest = <String, DateTime>{};
    for (final t in transactions) {
      if ('${t['type']}' != 'charge') continue;
      final id = '${t['customerId'] ?? ''}';
      final d = DateTime.tryParse('${t['createdAt'] ?? ''}')?.toLocal();
      if (id.isEmpty || d == null) continue;
      final c = latest[id];
      if (c == null || d.isAfter(c)) latest[id] = d;
    }
    final list = <AlertItem>[];
    for (final c in customers) {
      final d = latest['${c['id'] ?? ''}'];
      if (d == null || debtOf(c) <= 0) continue;
      final due = DateTime(d.year, d.month, d.day).add(Duration(days: days));
      list.add((name: '${c['name'] ?? c['firstname'] ?? ''}', day: due));
    }
    list.sort((a, b) => a.day.compareTo(b.day));
    return list;
  }

  /// وعود التسديد: {id: {d: تاريخ ISO, n: اسم}}
  static List<AlertItem> promises(Map<String, dynamic> promises) {
    final list = <AlertItem>[];
    promises.forEach((k, v) {
      if (v is Map) {
        final d = DateTime.tryParse('${v['d']}');
        if (d != null) list.add((name: '${v['n']}', day: d));
      }
    });
    list.sort((a, b) => a.day.compareTo(b.day));
    return list;
  }

  /// المتأخرون الذين حلّ موعدهم الآن: معرّف اشتراك البوابة → الاسم. للإشعارات الداخلية.
  static Map<String, String> overdueDueNow({
    required Iterable<Map<String, dynamic>> customers,
    required Iterable<Map<String, dynamic>> transactions,
    required double Function(Map<String, dynamic> customer) debtOf,
    required int days,
    required DateTime now,
  }) {
    final latest = <String, DateTime>{};
    for (final t in transactions) {
      if ('${t['type']}' != 'charge') continue;
      final id = '${t['customerId'] ?? ''}';
      final d = DateTime.tryParse('${t['createdAt'] ?? ''}')?.toLocal();
      if (id.isEmpty || d == null) continue;
      final c = latest[id];
      if (c == null || d.isAfter(c)) latest[id] = d;
    }
    final today = DateTime(now.year, now.month, now.day);
    final out = <String, String>{};
    for (final c in customers) {
      final d = latest['${c['id'] ?? ''}'];
      final pid = '${c['portalSubscriptionId'] ?? ''}'.trim();
      if (d == null || pid.isEmpty || debtOf(c) <= 0) continue;
      final due = DateTime(d.year, d.month, d.day).add(Duration(days: days));
      if (!due.isAfter(today)) out[pid] = '${c['name'] ?? c['firstname'] ?? ''}';
    }
    return out;
  }
}
