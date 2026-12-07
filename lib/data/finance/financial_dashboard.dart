import 'package:sqflite/sqflite.dart';

import '../../services/debt_ledger.dart';
import '../../services/finance/finance_engine.dart';
import '../../services/finance/finance_merge.dart';
import '../../services/finance/finance_time.dart';
import '../access/read_session.dart';
import '../adapters/legacy_state_projector.dart';
import 'financial_revision.dart';

/// ذاكرة واحدة محدودة (محرك واحد) لملخصات لوحة المالية.
///
/// - اللقطة تُربط بإصدار مالي دائم (`FinancialRevision`) ويُتحقق منه داخل
///   معاملة الكتابة قبل استعمالها لأي قرار.
/// - لا يخزّن إلا محركاً واحداً (لا نمو غير محدود).
/// - يستعمل `FinanceEngine` نفسه على خرائط الشكل القديم من `LegacyStateProjector`.
class FinancialDashboard {
  FinancialDashboard(this.db);

  final Database db;
  FinanceEngine? _engine;
  String? _revision;

  /// لقطة متسقة: الإصدار والمحرك من نفس معاملة القراءة.
  Future<({FinanceEngine engine, String revision})> snapshot() async {
    final revision = await ReadSession.run(db, (session) async {
      final current = await FinancialRevision.ofSession(session);
      if (_engine == null || _revision != current) {
        _engine = await _build(session);
        _revision = current;
      }
      return current;
    });
    return (engine: _engine!, revision: revision);
  }

  Future<FinanceEngine> engine() async => (await snapshot()).engine;

  Future<FinanceEngine> _build(ReadSession session) async {
    final state = await const LegacyStateProjector().project(session);
    final customers = (state['customers'] as List).cast<Map>();
    final transactions = (state['transactions'] as List).cast<Map>();
    final settings = Map<String, dynamic>.from(state['settings'] as Map);
    final history = (settings['ftthHistory'] as List? ?? const []).cast<Map>();

    // قيود كل عميل لحساب تسوية الترحيل للصفوف غير المرحَّلة (نفس AppState).
    final entriesByCustomer = <String, List<LedgerEntry>>{};
    for (final t in transactions) {
      final customerId = '${t['customerId'] ?? ''}'.trim();
      final type = '${t['type'] ?? ''}';
      if (customerId.isEmpty ||
          (type != 'charge' && type != 'income' && type != 'waiver')) {
        continue;
      }
      final amount = t['amount'] is num
          ? (t['amount'] as num).toDouble()
          : double.tryParse('${t['amount'] ?? ''}') ?? 0;
      (entriesByCustomer[customerId] ??= [])
          .add(LedgerEntry('${t['id'] ?? ''}', type, amount));
    }

    double adjustOf(Map c) {
      final opening = ((c['openingDebt'] as num?) ?? 0).toDouble();
      if ((c['ledgerV'] as num?) == 1) {
        return ((c['ledgerAdjust'] as num?) ?? 0).toDouble();
      }
      return DebtLedger.migrationAdjust(
        opening: opening,
        legacyDebt: ((c['debt'] as num?) ?? 0).toDouble(),
        entries: entriesByCustomer['${c['id']}'] ?? const <LedgerEntry>[],
      );
    }

    return FinanceEngine.build(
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
              ((c['openingDebt'] as num?) ?? 0).toDouble() + adjustOf(c))
      },
      tombstones: FinanceMerge.tombstones(
        (settings['deletedOps'] as List? ?? const []).whereType<Map>(),
        (settings['deletedOpIds'] as List? ?? const []),
      ),
      // حالات التداخل الغامضة لا تُربط تلقائياً؛ تبقى للمراجعة كما في التطبيق.
    );
  }

  Future<FinSummary> summary(FinRange range) async =>
      (await engine()).summarize(range);

  Future<FinSummary> monthSummary(String month) =>
      summary(FinRange.monthOf(month));
}
