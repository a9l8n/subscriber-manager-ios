import 'package:sqflite/sqflite.dart';

import '../../services/finance/finance_engine.dart';
import '../../services/finance/finance_merge.dart';
import '../../services/finance/finance_time.dart';
import '../access/read_session.dart';
import '../adapters/legacy_state_projector.dart';

/// ذاكرة واحدة محدودة (محرك واحد) لملخصات لوحة المالية.
///
/// - يُعاد بناء المحرك فقط عند تغيّر عدد/أحدث صف في الجداول المؤثرة.
/// - لا يخزّن إلا محركاً واحداً (لا نمو غير محدود).
/// - لا يغيّر أي معادلة: يستعمل `FinanceEngine` نفسه على خرائط الشكل القديم
///   التي ينتجها `LegacyStateProjector` (نفس مدخلات المحرك).
class FinancialDashboard {
  FinancialDashboard(this.db);

  final Database db;
  FinanceEngine? _engine;
  String _key = '';

  Future<String> _dataKey() async {
    final tx = await db.rawQuery(
        'SELECT COUNT(*) AS n, COALESCE(MAX(rowid), 0) AS m FROM transactions');
    final customers = await db.rawQuery(
        'SELECT COUNT(*) AS n, COALESCE(MAX(rowid), 0) AS m FROM subscribers');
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

    final state = await ReadSession.run(
        db, const LegacyStateProjector().project);
    final customers = (state['customers'] as List).cast<Map>();
    final transactions = (state['transactions'] as List).cast<Map>();
    final settings = Map<String, dynamic>.from(state['settings'] as Map);
    final history = (settings['ftthHistory'] as List? ?? const []).cast<Map>();

    final built = FinanceEngine.build(
      transactions: transactions,
      history: history,
      customerToSubject: {
        for (final c in customers)
          '${c['id']}': '${c['portalSubscriptionId'] ?? c['id']}'
      },
      names: {
        for (final c in customers)
          '${c['portalSubscriptionId'] ?? c['id']}': '${c['name'] ?? ''}'
      },
      opening: {
        for (final c in customers)
          '${c['portalSubscriptionId'] ?? c['id']}': FinOpening(
              ((c['openingDebt'] as num?) ?? 0).toDouble() +
                  ((c['ledgerV'] as num?) == 1
                      ? (((c['ledgerAdjust'] as num?) ?? 0).toDouble())
                      : 0))
      },
      tombstones: FinanceMerge.tombstones(
        (settings['deletedOps'] as List? ?? const []).whereType<Map>(),
        (settings['deletedOpIds'] as List? ?? const []),
      ),
      // حالات التداخل الغامضة لا تُربط تلقائياً؛ تبقى للمراجعة كما في التطبيق.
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
