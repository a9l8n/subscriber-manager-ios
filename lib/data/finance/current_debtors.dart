import 'dart:convert';

import '../../services/debt_ledger.dart';
import '../access/read_session.dart';
import '../adapters/legacy_state_projector.dart';

typedef CurrentDebtor = ({String id, String name, String phone, double debt});

/// قائمة المدينين الحالية بنفس قواعد `AppState.currentDebtors` على القاعدة
/// العلائقية:
/// - لكل اشتراك بوابة: رصيد سجل البوابة (بسياسة الدمج) + العميل المربوط ربطاً
///   مؤكداً (معرّف الاشتراك ثم اسم المستخدم).
/// - ثم العملاء الذين لا يطابقهم أي اشتراك (حتى بالاسم) بمعرّف `local:`.
class CurrentDebtors {
  const CurrentDebtors();

  Future<List<CurrentDebtor>> of(ReadSession session) async {
    final state = await const LegacyStateProjector().project(session);
    final portal = await session.query('portal_subscriptions',
        orderBy: 'subscription_id ASC');

    double number(Object? value) {
      final amount =
          value is num ? value.toDouble() : double.tryParse('${value ?? ''}');
      return amount != null && amount.isFinite ? amount : 0;
    }

    String idKey(Object? value) {
      final text = '${value ?? ''}'.trim();
      return text == 'null' ? '' : text;
    }

    String key(Object? value) => idKey(value).toLowerCase();

    final customers = (state['customers'] as List).cast<Map>();
    final settings = Map<String, dynamic>.from(state['settings'] as Map);

    final entriesByCustomer = <String, List<LedgerEntry>>{};
    final historyBySubject = <String, List<LedgerEntry>>{};
    void collect(Map<String, List<LedgerEntry>> into, Iterable<Map> rows,
        String subjectField) {
      for (final t in rows) {
        final type = '${t['type'] ?? ''}';
        if (type != 'charge' && type != 'income' && type != 'waiver') continue;
        (into['${t[subjectField] ?? ''}'] ??= [])
            .add(LedgerEntry('${t['id'] ?? ''}', type, number(t['amount'])));
      }
    }

    collect(entriesByCustomer, (state['transactions'] as List).cast<Map>(),
        'customerId');
    collect(historyBySubject,
        (settings['ftthHistory'] as List? ?? const []).cast<Map>(), 'subId');

    double customerRaw(Map c) {
      final entries =
          entriesByCustomer['${c['id'] ?? ''}'] ?? const <LedgerEntry>[];
      final opening = number(c['openingDebt']);
      return DebtLedger.customerBalance(
        opening: opening,
        adjust: c['ledgerV'] == 1
            ? number(c['ledgerAdjust'])
            : DebtLedger.migrationAdjust(
                opening: opening,
                legacyDebt: number(c['debt']),
                entries: entries),
        entries: entries,
      );
    }

    final byPortal = <String, List<Map>>{};
    final byUser = <String, List<Map>>{};
    final byName = <String, List<Map>>{};
    for (final c in customers) {
      void index(Map<String, List<Map>> map, String value) {
        if (value.isNotEmpty) (map[value] ??= []).add(c);
      }

      index(byPortal, idKey(c['portalSubscriptionId']));
      index(byUser, key(c['username'] ?? c['user'] ?? c['profile']));
      index(byName, key(c['name'] ?? c['firstname']));
    }

    /// نتيجة الربط وهل هي بالاسم وحده؛ التعدد لا يربط أحداً.
    ({Map? customer, bool byNameOnly}) match(
        String id, String username, String name) {
      for (final (index, value, nameOnly) in [
        (byPortal, id, false),
        (byUser, key(username), false),
        (byName, key(name), true),
      ]) {
        if (value.isEmpty) continue;
        final hits = index[value] ?? const <Map>[];
        if (hits.length > 1) break;
        if (hits.length == 1) {
          return (customer: hits.first, byNameOnly: nameOnly);
        }
      }
      return (customer: null, byNameOnly: false);
    }

    final basis = settings['ftthDebtBase'] is Map
        ? settings['ftthDebtBase'] as Map
        : const {};
    final policies = settings['debtMergePolicy'] is Map
        ? settings['debtMergePolicy'] as Map
        : const {};

    final out = <CurrentDebtor>[];
    final matched = <String>{};
    for (final row in portal) {
      final id = idKey(row['subscription_id']);
      final username = '${row['username'] ?? ''}';
      final display = _displayName(row['raw_json']);
      final link = match(id, username, display);
      final linked = link.customer;
      if (linked != null) matched.add('${linked['id']}');
      final confirmed = link.byNameOnly ? null : linked;
      final base = basis[id] is Map ? basis[id] as Map : null;
      final debt = DebtLedger.totalWithPolicy(
        portal: DebtLedger.portalBalance(
          base: base == null ? 0 : number(base['b']),
          cutoff: base == null ? 0 : (base['c'] as num?)?.toInt() ?? 0,
          entries: historyBySubject[id] ?? const <LedgerEntry>[],
        ),
        customer: confirmed == null ? 0 : customerRaw(confirmed),
        policy: '${policies[id]}' == 'customer' ? 'customer' : null,
      );
      if (debt <= 0) continue;
      out.add((
        id: id,
        name: display.isEmpty ? username : display,
        phone: '${confirmed?['phone'] ?? ''}',
        debt: debt,
      ));
    }
    for (final c in customers) {
      if (matched.contains('${c['id'] ?? ''}')) continue;
      final debt = DebtLedger.total(portal: 0, customer: customerRaw(c));
      if (debt <= 0) continue;
      out.add((
        id: 'local:${c['id']}',
        name: '${c['name'] ?? ''}',
        phone: '${c['phone'] ?? ''}',
        debt: debt,
      ));
    }
    out.sort((a, b) => b.debt.compareTo(a.debt));
    return out;
  }

  String _displayName(Object? rawJson) {
    try {
      final item = jsonDecode('${rawJson ?? '{}'}');
      final customer = item is Map ? item['customer'] : null;
      return customer is Map ? '${customer['displayValue'] ?? ''}' : '';
    } on FormatException {
      return '';
    }
  }
}
