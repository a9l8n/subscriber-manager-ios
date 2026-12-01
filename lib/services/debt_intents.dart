// قرار تنفيذ «نية التفعيل» المحفوظة (تنجو من إغلاق التطبيق). منطق نقي للاختبار.
enum IntentDecision { apply, wait, drop }

IntentDecision decideIntent({
  required DateTime now,
  required DateTime? createdAt,
  required DateTime? endBefore,
  required DateTime? portalExpires,
  Duration maxAge = const Duration(hours: 48),
}) {
  if (createdAt == null || now.toUtc().difference(createdAt.toUtc()) > maxAge) {
    return IntentDecision.drop;
  }
  if (portalExpires == null || endBefore == null) return IntentDecision.wait;
  return portalExpires.toUtc().isAfter(endBefore.toUtc())
      ? IntentDecision.apply
      : IntentDecision.wait;
}
