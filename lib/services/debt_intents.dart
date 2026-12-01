// نوايا التفعيل المالية المعلّقة: قرار الحالة التالية (منطق نقي للاختبار).
//
// المبدأ: تقدّم تاريخ انتهاء الاشتراك وحده ليس دليلاً كافياً على نجاح عملية تفعيل بعينها
// (قد يكون تفعيلاً خارجياً أو من اللوحة). لذلك:
//  • دليل رسمي مؤكد (معرّف العملية/سجل التفعيل) → استرجاع تلقائي للدين مرة واحدة.
//  • بدون دليل: تقدّم الانتهاء أو مضيّ المدة → «تحتاج مراجعة» (لا تسجيل تلقائي، ولا حذف).
enum Proof { confirmed, notFound, unknown }

enum IntentAction { keep, review, autoRecover }

class IntentDecision {
  final IntentAction action;
  final String? reason;
  const IntentDecision(this.action, [this.reason]);
}

const intentReasonExpiryAdvanced =
    'تقدّم تاريخ انتهاء الاشتراك، لكن لا يوجد دليل رسمي على أنه من هذه العملية';
const intentReasonTimeout = 'مضت 48 ساعة دون تأكيد نجاح العملية';
const intentReasonIncomplete = 'بيانات العملية ناقصة';

IntentDecision decideIntent({
  required DateTime now,
  required DateTime? createdAt,
  required DateTime? endBefore,
  required DateTime? portalExpires,
  Proof proof = Proof.unknown,
  Duration reviewAfter = const Duration(hours: 48),
}) {
  if (proof == Proof.confirmed) {
    return const IntentDecision(IntentAction.autoRecover);
  }
  if (createdAt == null) {
    return const IntentDecision(IntentAction.review, intentReasonIncomplete);
  }
  if (endBefore != null &&
      portalExpires != null &&
      portalExpires.toUtc().isAfter(endBefore.toUtc())) {
    return const IntentDecision(IntentAction.review, intentReasonExpiryAdvanced);
  }
  if (now.toUtc().difference(createdAt.toUtc()) > reviewAfter) {
    return const IntentDecision(IntentAction.review, intentReasonTimeout);
  }
  return const IntentDecision(IntentAction.keep);
}

/// حالات النية المخزّنة
class IntentStatus {
  static const pending = 'pending'; // بانتظار تأكيد
  static const review = 'review'; // تحتاج مراجعة يدوية
  static const recovered = 'recovered'; // سُجّل الدين (تلقائياً أو يدوياً)
  static const dismissed = 'dismissed'; // أُغلقت: لم تُنفَّذ / سُجّلت بمسار آخر

  static bool isActive(String? s) => s == null || s == pending || s == review;
}
