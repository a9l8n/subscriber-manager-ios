enum SubStatus { active, nearEnd, expired }

class Subscriber {
  final String id;
  final String portalId;
  final String customerId;
  final String apiStatus;
  final bool connected;
  final Map<String, dynamic> raw;
  bool suspended;
  String name;
  String phone;
  String username;
  String deviceName;
  String ip;
  String planType;
  double price;
  double debt;
  DateTime start;
  DateTime end;
  String? panelId;

  Subscriber({
    required this.id,
    required this.name,
    this.phone = '',
    this.username = '',
    this.deviceName = '',
    this.ip = '',
    this.planType = '',
    this.price = 0,
    this.debt = 0,
    required this.start,
    required this.end,
    this.panelId,
    this.portalId = '',
    this.customerId = '',
    this.apiStatus = '',
    this.connected = false,
    this.suspended = false,
    this.raw = const {},
  });

  factory Subscriber.fromPortal(Map<String, dynamic> item,
      {double debt = 0, bool suspended = false}) {
    final customer = _map(item['customer']);
    final self = _map(item['self']);
    final local = _map(item['_legacy']);
    final bundle = item['bundle'];
    final end = DateTime.tryParse('${item['expires'] ?? ''}')?.toLocal() ??
        DateTime.now();
    // بداية الاشتراك الحالي = قبل شهر من الانتهاء (البوابة تحتفظ بأول تفعيل)
    final start = periodStart(end);
    final subscriptionId =
        '${self['id'] ?? item['id'] ?? item['username'] ?? ''}';
    final customerId = '${customer['id'] ?? ''}';
    return Subscriber(
      id: subscriptionId,
      portalId: subscriptionId,
      customerId: customerId,
      name:
          '${customer['displayValue'] ?? local['name'] ?? item['username'] ?? 'مشترك'}',
      phone:
          '${item['localPhone'] ?? local['phone'] ?? local['line'] ?? customer['phone'] ?? customer['phoneNumber'] ?? customer['mobile'] ?? customer['mobileNumber'] ?? item['phone'] ?? item['phoneNumber'] ?? ''}',
      username: '${item['username'] ?? ''}',
      deviceName: '${item['deviceName'] ?? item['macAddress'] ?? ''}',
      ip: '${item['ipAddress'] ?? ''}',
      planType: bundle is Map
          ? '${bundle['displayValue'] ?? bundle['name'] ?? ''}'
          : '${bundle ?? ''}',
      price: _number(item['localPrice'] ?? local['price']),
      debt: debt,
      start: start,
      end: end,
      panelId: 'national',
      apiStatus: '${item['status'] ?? ''}',
      connected: item['hasActiveSession'] == true,
      suspended: suspended,
      raw: Map<String, dynamic>.from(item),
    );
  }

  static DateTime periodStart(DateTime end) {
    final lastDay = DateTime(end.year, end.month, 0).day;
    return DateTime(end.year, end.month - 1,
        end.day > lastDay ? lastDay : end.day, end.hour, end.minute);
  }

  /// نهاية الدورة الجارية: إذا جُدِّد الاشتراك قبل انتهائه (مدفوع مقدماً)
  /// فالدورة الجارية هي القديمة التي لم تنتهِ بعد، والتجديد يبدأ بعدها.
  DateTime get periodEnd {
    var e = end;
    final now = DateTime.now();
    while (true) {
      final prev = periodStart(e);
      if (prev.isAfter(now)) {
        e = prev;
      } else {
        return e;
      }
    }
  }

  /// اسم الـ FAT المستخرج من اليوزر (مثل ...1958F17P3 أو ...1958FAT2 → FAT17 / FAT2).
  String get fatName {
    final m = RegExp(r'\d{4}(?:FAT|F)(\d{1,3})', caseSensitive: false)
        .firstMatch(username);
    return m == null ? '' : 'FAT${int.parse(m.group(1)!)}';
  }

  DateTime get periodBegin => periodStart(periodEnd);

  int get daysLeft {
    final today = DateTime.now();
    final endDay = DateTime(end.year, end.month, end.day);
    final todayDay = DateTime(today.year, today.month, today.day);
    return endDay.difference(todayDay).inDays;
  }

  SubStatus get status {
    if (apiStatus.toLowerCase() == 'expired') return SubStatus.expired;
    if (daysLeft < 0) return SubStatus.expired;
    if (daysLeft <= 3) return SubStatus.nearEnd;
    return SubStatus.active;
  }

  static Map<String, dynamic> _map(Object? value) =>
      value is Map ? Map<String, dynamic>.from(value) : <String, dynamic>{};

  static double _number(Object? value) =>
      value is num ? value.toDouble() : double.tryParse('$value') ?? 0;
}
