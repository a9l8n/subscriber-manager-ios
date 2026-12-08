import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/data/backup/backup_retention.dart';

RetentionCandidate _c(String id, DateTime at,
        {bool intact = true, bool protected = false, bool busy = false}) =>
    RetentionCandidate(
        backupId: id,
        createdAt: at,
        intact: intact,
        protected: protected,
        busy: busy);

void main() {
  final start = DateTime.utc(2026, 12, 31, 9);

  test('الافتراضي 14 يومياً و8 أسبوعياً و12 شهرياً', () {
    final all = [
      for (var i = 0; i < 500; i++) _c('d$i', start.subtract(Duration(days: i)))
    ];
    final plan = planRetention(all, const RetentionPolicy());
    for (var i = 0; i < 14; i++) {
      expect(plan.keep, contains('d$i'));
    }
    expect(plan.delete, contains('d499'));
    // 12 شهراً + 14 يوماً + أسابيع إضافية، لا أكثر من مجموع الحدود.
    expect(plan.keep.length, inInclusiveRange(25, 34));
    expect(plan.keep.length + plan.delete.length, 500);
  });

  test('الأحدث في اليوم يبقى، والمحمية والتالفة وقيد الرفع لا تُحذف', () {
    final plan = planRetention([
      _c('new', start),
      _c('older-same-day', start.subtract(const Duration(hours: 1))),
      _c('protected', start.subtract(const Duration(hours: 2)),
          protected: true),
      _c('damaged', start.subtract(const Duration(hours: 3)), intact: false),
      _c('busy', start.subtract(const Duration(hours: 4)), busy: true),
    ], const RetentionPolicy(daily: 1, weekly: 1, monthly: 1));
    expect(plan.delete, ['older-same-day']);
  });

  test('آخر نسخة سليمة لا تُحذف حتى لو كانت أحدث منها تالفة', () {
    final plan = planRetention([
      _c('bad', start, intact: false),
      _c('good', start.subtract(const Duration(days: 900))),
    ], const RetentionPolicy(daily: 1, weekly: 1, monthly: 1));
    expect(plan.delete, isEmpty);
  });
}
