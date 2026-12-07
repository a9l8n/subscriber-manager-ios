import 'package:sqflite/sqflite.dart';

import '../../services/finance/finance_engine.dart';
import '../../services/finance/finance_time.dart';

/// ذاكرة واحدة محدودة (محرك واحد) لملخصات لوحة المالية.
///
/// - يُعاد بناء المحرك فقط عند تغيّر عدد/أحدث صف في الجداول المؤثرة.
/// - لا يخزّن إلا محركاً واحداً (لا نمو غير محدود).
/// - لا يغيّر أي معادلة: يستعمل `FinanceEngine` نفسه.
class FinancialDashboard {
  FinancialDashboard(this.db);

  final Database db;
  FinanceEngine? _engine;
  String _key = '';

  Future<String> _dataKey() async {
    final tx = await db.rawQuery(
        'SELECT COUNT(*) AS n, COALESCE(MAX(rowid), 0) AS m FROM transactions');
    final customers = await db
        .rawQuery('SELECT COUNT(*) AS n, COALESCE(MAX(rowid), 0) AS m FROM subscribers');
    final settings = await db.rawQuery(
        "SELECT COUNT(*) AS n FROM settings WHERE key IN ('ftthDebtBase', 'debtMergePolicy')");
    return '${tx.first['n']}:${tx.first['m']}:'
        '${customers.first['n']}:${customers.first['m']}:'
        '${settings.first['n']}';
  }

  Future<FinanceEngine> engine() async {
    final key = await _dataKey();
    final cached = _engine;
    if (cached != null && key == _key) return cached;

    final customers = await db.query('subscribers');
    final rows = await db.query('transactions', orderBy: 'legacy_seq ASC, row_uid ASC');
    final history = [
      for (final row in rows)
        if ('${row['source']}' == 'portal') row
    ];
    final local = [
      for (final row in rows)
        if ('${row['source']}' == 'local') row
    ];
    final built = FinanceEngine.build(
      transactions: local,
      history: history,
      customerToSubject: {
        for (final c in customers)
          '${c['id']}': '${c['portal_subscription_id'] ?? c['id']}'
      },
      names: {
        for (final c in customers)
          '${c['portal_subscription_id'] ?? c['id']}': '${c['name'] ?? ''}'
      },
      opening: {
        for (final c in customers)
          '${c['portal_subscription_id'] ?? c['id']}': FinOpening(
              ((c['opening_debt'] as num?) ?? 0).toDouble() +
                  ((c['ledger_adjust'] as num?) ?? 0).toDouble())
      },
    );
    _engine = built;
    _key = key;
    return built;
  }

  Future<FinSummary> summary(FinRange range) async =>
      (await engine()).summarize(range);

  Future<FinSummary> monthSummary(String month) =>
      summary(FinRange.monthOf(month));
}
