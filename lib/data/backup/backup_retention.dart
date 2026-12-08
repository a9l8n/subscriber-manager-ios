import 'dart:convert';

import '../../services/finance/finance_time.dart';

/// سياسة الاحتفاظ: أحدث نسخة سليمة لكل يوم/أسبوع/شهر (بتوقيت بغداد).
class RetentionPolicy {
  const RetentionPolicy({this.daily = 14, this.weekly = 8, this.monthly = 12});

  final int daily;
  final int weekly;
  final int monthly;

  Map<String, int> toJson() =>
      {'daily': daily, 'weekly': weekly, 'monthly': monthly};
}

class RetentionCandidate {
  const RetentionCandidate({
    required this.backupId,
    required this.createdAt,
    required this.intact,
    this.protected = false,
    this.busy = false,
  });

  final String backupId;
  final DateTime? createdAt;

  /// الملف موجود ويطابق بصمته.
  final bool intact;
  final bool protected;

  /// قيد الرفع.
  final bool busy;
}

/// قرار فقط، بلا حذف. لا يُحذف: المحمية، قيد الرفع، التالفة أو المفقودة (تحتاج
/// مراجعة بشرية)، مجهولة التاريخ، وأحدث نسخة سليمة مهما كانت السياسة.
({Set<String> keep, List<String> delete}) planRetention(
    List<RetentionCandidate> candidates, RetentionPolicy policy) {
  // الترتيب المُدخل هو ترتيب الإنشاء؛ عند تساوي الوقت الأحدث إدخالاً أحدث.
  final order = {
    for (var i = 0; i < candidates.length; i++) candidates[i].backupId: i
  };
  final dated = [
    for (final c in candidates)
      if (c.intact && c.createdAt != null) c
  ]..sort((a, b) {
      final byTime = b.createdAt!.compareTo(a.createdAt!);
      return byTime != 0
          ? byTime
          : order[b.backupId]!.compareTo(order[a.backupId]!);
    });

  final keep = <String>{
    for (final c in candidates)
      if (c.protected || c.busy || !c.intact || c.createdAt == null) c.backupId,
    if (dated.isNotEmpty) dated.first.backupId,
  };

  void bucket(int limit, String Function(DateTime wall) key) {
    final seen = <String>{};
    for (final c in dated) {
      if (seen.length >= limit) break;
      if (seen.add(key(BaghdadTime.nowWall(c.createdAt!)))) {
        keep.add(c.backupId);
      }
    }
  }

  bucket(policy.daily, (w) => '${w.year}-${w.month}-${w.day}');
  // مفتاح الأسبوع = تاريخ اثنينه.
  bucket(policy.weekly, (w) {
    final monday = DateTime.utc(w.year, w.month, w.day - (w.weekday - 1));
    return jsonEncode([monday.year, monday.month, monday.day]);
  });
  bucket(policy.monthly, (w) => '${w.year}-${w.month}');

  return (
    keep: keep,
    delete: [
      for (final c in candidates)
        if (!keep.contains(c.backupId)) c.backupId
    ],
  );
}
