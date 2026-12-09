import 'package:flutter/foundation.dart';

/// ساعة موثوقة: تحسب الآن = ساعة الجهاز + فرق مقاس مع وقت السيرفر الفعلي.
///
/// كل الأوقات المخزّنة لحظات مطلقة (UTC). في الوضع المركزي يعيد كل رد من السيرفر
/// (`serverTime`) ضبط الفرق، فلا يتأخر/يتقدم الإشعار بسبب ساعة جهاز خاطئة. قبل
/// أول رد (أو بلا سيرفر) يبقى الفرق صفراً أي ساعة الجهاز. الفرق يُعاد تعلّمه عند
/// كل اتصال بعد إعادة التشغيل (لا يُخزَّن، كي لا يعيش فرق قديم بعد تصحيح الجهاز ساعته).
class TrustedClock {
  const TrustedClock._();

  static Duration _offset = Duration.zero;
  static DateTime Function() _device = DateTime.now;

  /// فرق (السيرفر − الجهاز) الحالي.
  static Duration get offset => _offset;

  /// اللحظة الحالية بوقت السيرفر (نوع UTC).
  static DateTime now() => _device().toUtc().add(_offset);

  /// يرصد وقت السيرفر من رد وصل الآن. يتجاهل القيم غير المعقولة.
  static void observeServer(Object? serverTime, {DateTime? receivedAt}) {
    final parsed = serverTime is DateTime
        ? serverTime
        : DateTime.tryParse('${serverTime ?? ''}');
    if (parsed == null) return;
    final device = (receivedAt ?? _device()).toUtc();
    final diff = parsed.toUtc().difference(device);
    if (diff.abs() > const Duration(days: 3650)) return;
    _offset = diff;
  }

  @visibleForTesting
  static void reset({DateTime Function()? device}) {
    _offset = Duration.zero;
    _device = device ?? DateTime.now;
  }
}
