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

  /// المحرك نفسه من جلسة قائمة (لقرار يُتخذ داخل معاملة الكتابة).
  static Future<FinanceEngine> buildFrom(ReadSession session) => _build(session);

  static Future<FinanceEngine> _build(ReadSession session) async {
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

    // نفس تجميع `AppState.finance`: افتتاحي العملاء يُجمع لكل اشتراك، ثم تُضاف
    // قاعدة دين البوابة بحدّ قصّها.
    double number(Object? value) {
      final amount =
          value is num ? value.toDouble() : double.tryParse('${value ?? ''}');
      return amount != null && amount.isFinite ? amount : 0;
    }

    String trimmed(Object? value) {
      final text = '${value ?? ''}'.trim();
      return text == 'null' ? '' : text;
    }

    final customerToSubject = <String, String>{};
    final names = <String, String>{};
    final opening = <String, FinOpening>{};
    final byPortal = <String, List<Map>>{};
    final byId = <String, List<Map>>{};
    for (final c in customers) {
      final id = '${c['id'] ?? ''}';
      final portalId = '${c['portalSubscriptionId'] ?? ''}'.trim();
      final subject = portalId.isNotEmpty ? portalId : id;
      customerToSubject[id] = subject;
      final name = '${c['name'] ?? ''}'.trim();
      if (name.isNotEmpty) names[subject] = name;
      final previous = opening[subject];
      opening[subject] = FinOpening(
          (previous?.base ?? 0) + number(c['openingDebt']) + adjustOf(c),
          previous?.cutoff ?? 0);
      final portalKey = trimmed(c['portalSubscriptionId']);
      if (portalKey.isNotEmpty) (byPortal[portalKey] ??= []).add(c);
      if (trimmed(c['id']).isNotEmpty) (byId[trimmed(c['id'])] ??= []).add(c);
    }

    final basis = <String, Map>{
      for (final entry in (settings['ftthDebtBase'] is Map
              ? settings['ftthDebtBase'] as Map
              : const {})
          .entries)
        if (entry.value is Map) '${entry.key}': entry.value as Map,
    };
    basis.forEach((id, b) {
      final previous = opening[id];
      opening[id] = FinOpening((previous?.base ?? 0) + number(b['b']),
          (b['c'] as num?)?.toInt() ?? 0);
    });

    // نفس `AppState.debtOverlaps`: رصيد موجب بالمخزنين معاً لا يُصنَّف تسديده.
    final historyBySubject = <String, List<LedgerEntry>>{};
    for (final t in history) {
      final type = '${t['type'] ?? ''}';
      if (type != 'charge' && type != 'income' && type != 'waiver') continue;
      (historyBySubject['${t['subId'] ?? ''}'] ??= [])
          .add(LedgerEntry('${t['id'] ?? ''}', type, number(t['amount'])));
    }
    final policies = settings['debtMergePolicy'] is Map
        ? settings['debtMergePolicy'] as Map
        : const {};
    final mirrored = settings['ftthDebts'] is Map
        ? settings['ftthDebts'] as Map
        : const {};

    Map? linkedCustomer(String subject) {
      if (subject.startsWith('local:')) {
        final hits = byId[trimmed(subject.substring(6))] ?? const <Map>[];
        if (hits.length == 1) return hits.first;
      }
      final hits = byPortal[trimmed(subject)] ?? const <Map>[];
      return hits.length == 1 ? hits.first : null;
    }

    final ambiguous = <String>{};
    for (final subject in <String>{
      for (final key in mirrored.keys) '$key',
      ...historyBySubject.keys,
    }) {
      final customer = linkedCustomer(subject);
      if (customer == null) continue;
      final base = basis[subject];
      final overlap = DebtLedger.overlaps(
        portal: DebtLedger.portalBalance(
          base: base == null ? 0 : number(base['b']),
          cutoff: base == null ? 0 : (base['c'] as num?)?.toInt() ?? 0,
          entries: historyBySubject[subject] ?? const <LedgerEntry>[],
        ),
        customer: DebtLedger.customerBalance(
          opening: number(customer['openingDebt']),
          adjust: adjustOf(customer),
          entries: entriesByCustomer['${customer['id']}'] ??
              const <LedgerEntry>[],
        ),
        policy: '${policies[subject]}' == 'customer' ? 'customer' : null,
      );
      if (overlap) ambiguous.add(subject);
    }

    return FinanceEngine.build(
      transactions: transactions,
      history: history,
      customerToSubject: customerToSubject,
      names: names,
      opening: opening,
      ambiguous: ambiguous,
      tombstones: FinanceMerge.tombstones(
        (settings['deletedOps'] as List? ?? const []).whereType<Map>(),
        (settings['deletedOpIds'] as List? ?? const []),
      ),
    );
  }

  Future<FinSummary> summary(FinRange range) async =>
      (await engine()).summarize(range);

  Future<FinSummary> monthSummary(String month) =>
      summary(FinRange.monthOf(month));
}
