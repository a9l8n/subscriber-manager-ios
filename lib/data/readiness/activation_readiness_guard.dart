import '../access/read_session.dart';

class CutoverReadiness {
  const CutoverReadiness({
    required this.ready,
    required this.blockers,
    required this.warnings,
  });
  final bool ready;
  final List<String> blockers;
  final List<String> warnings;
}

/// بوابة جاهزية قبل أي تحويل فعلي للعمل على القاعدة الجديدة.
///
/// fail-closed: أي شيء غير مفهوم أو غير محسوم يمنع التحويل.
class ActivationReadinessGuard {
  const ActivationReadinessGuard();

  /// الكيانات الوحيدة التي لا تعتبر جوهراً؛ ما عداها (حتى المجهول) يمنع.
  static const Set<String> _nonEssentialQuarantineEntities = {'topLevel'};

  Future<CutoverReadiness> evaluate(ReadSession session) async {
    final blockers = <String>[];
    final warnings = <String>[];

    final versionRows = await session.rawQuery('PRAGMA user_version');
    final version = ((versionRows.first.values.first as num?) ?? 0).toInt();
    if (version < 1) {
      blockers.add('مخطط القاعدة غير مهيأ (user_version=$version)');
    }

    final quarantine = await session.rawQuery('''
      SELECT entity, COUNT(*) AS n FROM import_quarantine GROUP BY entity ORDER BY entity
    ''');
    for (final row in quarantine) {
      final entity = '${row['entity']}';
      final n = ((row['n'] as num?) ?? 0).toInt();
      if (_nonEssentialQuarantineEntities.contains(entity)) {
        warnings.add('سجلات محجورة غير جوهرية: $entity=$n');
      } else {
        blockers.add('سجلات محجورة قد تؤثر مالياً أو وظيفياً: $entity=$n');
      }
    }

    final conflicts = await session.rawQuery('''
      SELECT COUNT(*) AS n FROM operation_conflicts WHERE status = 'open'
    ''');
    final openConflicts = ((conflicts.first['n'] as num?) ?? 0).toInt();
    if (openConflicts > 0) {
      blockers.add('تعارضات عمليات مفتوحة: $openConflicts');
    }

    final review = await session.rawQuery('''
      SELECT COUNT(*) AS n FROM operations WHERE status = 'needs_review'
    ''');
    final needsReview = ((review.first['n'] as num?) ?? 0).toInt();
    if (needsReview > 0) {
      blockers.add('عمليات بانتظار مراجعة يدوية: $needsReview');
    }

    final pending = await session.rawQuery('''
      SELECT COUNT(*) AS n FROM operations WHERE status = 'pending'
    ''');
    final pendingCount = ((pending.first['n'] as num?) ?? 0).toInt();
    if (pendingCount > 0) {
      blockers.add('نوايا عمليات معلّقة غير محسومة: $pendingCount');
    }

    final failed = await session.rawQuery('''
      SELECT COUNT(*) AS n FROM operations WHERE status = 'failed'
    ''');
    final failedCount = ((failed.first['n'] as num?) ?? 0).toInt();
    if (failedCount > 0) {
      warnings.add('عمليات فاشلة مسجلة (راجعها): $failedCount');
    }

    final runs = await session.rawQuery('''
      SELECT status, COUNT(*) AS n FROM import_runs
      WHERE status <> 'completed' GROUP BY status ORDER BY status
    ''');
    for (final row in runs) {
      blockers.add('استيراد غير مكتمل: ${row['status']}=${row['n']}');
    }

    return CutoverReadiness(
      ready: blockers.isEmpty,
      blockers: blockers,
      warnings: warnings,
    );
  }
}
