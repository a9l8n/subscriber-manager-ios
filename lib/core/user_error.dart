import 'dart:async';
import 'dart:io';

import '../services/central/central_api_client.dart';
import '../services/central/central_app_ops.dart';
import '../services/central/central_reachability.dart';
import 'i18n.dart';

/// رسالة خطأ مفهومة للمستخدم (معرّبة): لا نعرض أسماء الاستثناءات التقنية.
/// رسالة الخادم العربية تُعرض كما هي عند وجودها؛ والرموز المعروفة تُترجم.
String userError(Object e) {
  if (e is StateError) return e.message;
  if (e is CentralApiException) {
    final byCode = switch (e.code) {
      'operation_pending' => Tr.t('العملية لم تُحسم بعد؛ لا تُعد المحاولة قبل التحقق من حالتها.'),
      'conflict' || 'revision_conflict' => Tr.t('تغيّرت البيانات من جهاز آخر؛ حدّث الصفحة ثم أعد المحاولة.'),
      'forbidden' => Tr.t('ليست لديك صلاحية لهذه العملية.'),
      'rate_limited' => Tr.t('طلبات كثيرة؛ انتظر قليلاً ثم أعد المحاولة.'),
      _ => null,
    };
    if (byCode != null) return byCode;
    if (e.status == 401) return Tr.t('انتهت الجلسة؛ سجّل الدخول من جديد.');
    if (e.status == 403) return Tr.t('ليست لديك صلاحية لهذه العملية.');
    if (e.status == 404) return Tr.t('العنصر المطلوب غير موجود.');
    if (e.status >= 500) return Tr.t('خطأ في السيرفر المركزي؛ أعد المحاولة بعد قليل.');
    if (e.message.trim().isNotEmpty) return e.message;
    return Tr.t('تعذّر تنفيذ العملية.');
  }
  if (e is CentralApiUnreachable || e is CentralServerOffline || e is CentralOfflineRead || e is SocketException) {
    return Tr.t('تعذّر الوصول إلى السيرفر المركزي. الكتابة متوقفة حتى يعود الاتصال.');
  }
  if (e is TimeoutException) return Tr.t('انتهت مهلة الاتصال بالسيرفر.');
  if (e is HandshakeException) return Tr.t('تعذّر التحقق من اتصال السيرفر الآمن.');
  if (e is FormatException) return Tr.t('استجابة غير مفهومة من السيرفر.');
  if (e is ArgumentError) return '${e.message ?? Tr.t('مدخل غير صالح')}';
  return Tr.t('حدث خطأ غير متوقع.');
}
