import 'package:sqflite/sqflite.dart';

import '../access/read_session.dart';

/// إصدار مالي دائم للقاعدة: بصمة من محتوى السجل والأرصدة والعمليات.
///
/// تُستخدم لربط لقطة محرك مالي (allocationEngine) بحالة القاعدة والتحقق منها
/// **داخل** معاملة الكتابة، فلا يُسمح للقطة قديمة بتفويض عملية مالية.
class FinancialRevision {
  const FinancialRevision._();

  static Future<String> of(DatabaseExecutor db) => _compute(db.rawQuery);

  static Future<String> ofSession(ReadSession session) =>
      _compute(session.rawQuery);

  static Future<String> _compute(
      Future<List<Map<String, Object?>>> Function(String, [List<Object?>?])
          query) async {
    final tx = await query('''
      SELECT COUNT(*) AS n, COALESCE(MAX(rowid), 0) AS m,
             COALESCE(SUM(amount), 0) AS s
      FROM transactions
    ''');
    // لا يدخل سجل العمليات هنا: حجز العملية نفسها يكتب صفاً داخل معاملتها،
    // فلا يجوز أن يُبطل لقطتها. اللقطة تخص بيانات المحرك المالي فقط.
    final subs = await query('''
      SELECT COUNT(*) AS n, COALESCE(MAX(rowid), 0) AS m,
             COALESCE(SUM(opening_debt), 0) AS o,
             COALESCE(SUM(ledger_adjust), 0) AS a,
             COALESCE(SUM(legacy_debt), 0) AS d,
             COALESCE((SELECT GROUP_CONCAT(pid) FROM
               (SELECT portal_subscription_id AS pid FROM subscribers ORDER BY id)), '') AS p,
             COALESCE((SELECT GROUP_CONCAT(un) FROM
               (SELECT username AS un FROM subscribers ORDER BY id)), '') AS u
      FROM subscribers
    ''');
    final basis = await query('''
      SELECT COUNT(*) AS n, COALESCE(SUM(base_amount), 0) AS s FROM debt_basis
    ''');
    final policies = await query('SELECT COUNT(*) AS n FROM debt_merge_policy');
    final deleted = await query('SELECT COUNT(*) AS n FROM deleted_operations');
    final deletedIds =
        await query('SELECT COUNT(*) AS n FROM deleted_operation_ids');
    // حدود الدورات المقفلة تدخل التخصيص (archiveAllowed) فيجب أن تدخل الإصدار.
    final periods = await query('''
      SELECT COUNT(*) AS n, COALESCE(MAX(rowid), 0) AS m,
             COALESCE((SELECT GROUP_CONCAT(k) FROM (
               SELECT id || '|' || COALESCE(cycle_from, '') || '|' ||
                      COALESCE(cycle_to, '') || '|' || legacy AS k
               FROM closed_periods ORDER BY rowid
             )), '') AS c
      FROM closed_periods
    ''');
    return '${tx.first['n']}:${tx.first['m']}:${tx.first['s']}:'
        '${subs.first['n']}:${subs.first['m']}:${subs.first['o']}:'
        '${subs.first['a']}:${subs.first['d']}:'
        '${subs.first['p']}:${subs.first['u']}:'
        '${basis.first['n']}:${basis.first['s']}:'
        '${policies.first['n']}:${deleted.first['n']}:'
        '${deletedIds.first['n']}:'
        '${periods.first['n']}:${periods.first['m']}:${periods.first['c']}';
  }
}
