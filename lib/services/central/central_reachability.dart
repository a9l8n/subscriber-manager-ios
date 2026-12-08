import 'central_api_client.dart';

/// السيرفر المركزي غير متاح: لا تُنفَّذ أي عملية مالية محلياً بدلاً عنه.
class CentralServerOffline implements Exception {
  const CentralServerOffline(this.message);

  final String message;

  @override
  String toString() => 'CentralServerOffline($message)';
}

/// حارس الاتصال قبل العمليات المالية.
///
/// المعمارية المركزية: السيرفر هو الكاتب الوحيد. إذا لم يرد، تفشل العملية
/// صراحةً ولا يُكتب شيء في قاعدة محلية موازية. الفحص يُخزَّن لثوانٍ قليلة
/// فقط حتى لا يُضرب السيرفر بكل إجراء واجهة.
class CentralReachability {
  CentralReachability(
    this.client, {
    this.cacheFor = const Duration(seconds: 3),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final CentralApiClient client;
  final Duration cacheFor;
  final DateTime Function() _now;

  bool? _online;
  DateTime? _checkedAt;

  /// آخر نتيجة معروفة (null = لم يُفحص بعد).
  bool? get lastKnown => _online;

  Future<bool> probe({bool force = false}) async {
    final checked = _checkedAt;
    if (!force &&
        checked != null &&
        _online != null &&
        _now().difference(checked) < cacheFor) {
      return _online!;
    }
    var online = false;
    try {
      await client.get('/api/v1/health');
      online = true;
    } on CentralApiUnreachable {
      online = false;
    } on CentralApiException {
      // السيرفر رد (حتى لو برفض): الاتصال قائم، والصلاحية تُحسم بالطلب نفسه.
      online = true;
    }
    _online = online;
    _checkedAt = _now();
    return online;
  }

  /// يفشل مغلقاً قبل أي كتابة مالية.
  Future<void> requireOnline() async {
    if (!await probe()) {
      throw const CentralServerOffline(
          'السيرفر المركزي غير متاح؛ لا تُنفَّذ العمليات المالية محلياً');
    }
  }

  void markOffline() {
    _online = false;
    _checkedAt = _now();
  }
}
