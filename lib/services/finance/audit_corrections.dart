import '../debt_ledger.dart';

/// تصحيح محاسبي لمرة واحدة (تدقيق 03/12/2026). دالة نقية: تخطط ولا تكتب.
/// الأهداف بمعرّف المنظومة (portalSubscriptionId):
///  - حامد 11516856 وفاضل عبد حسن 11517000: قبض 35,000 بلا استحقاق (رصيد −35,000) → إضافة استحقاق 35,000 فقط.
///  - فليحة 11865738: إسقاط 10,000 «تعديل الدين» هو قبض فعلي → إعادة تصنيف نوع الحركة نفسها إلى income (دين 35,000 يبقى).
/// أي شرط غير مطابق ⇒ لا يُنفَّذ شيء إطلاقاً (all-or-nothing).
const auditCorrectionId = 'audit-2026-12-03-v1';

class CorrectionPlan {
  final List<Map<String, dynamic>> addCharges; // {customerId, amount, note}
  final List<Map<String, dynamic>> reclassify; // {txId, from, to}
  final List<String> conflicts;
  final Map<String, double> before, after; // الرصيد لكل portalId
  const CorrectionPlan(this.addCharges, this.reclassify, this.conflicts, this.before, this.after);
  bool get ok => conflicts.isEmpty && (addCharges.isNotEmpty || reclassify.isNotEmpty);
}

double _n(Object? v) => v is num ? v.toDouble() : double.tryParse('${v ?? ''}') ?? 0;

double _bal(Map<String, dynamic> c, Iterable<Map<String, dynamic>> txs) {
  final entries = [
    for (final t in txs)
      LedgerEntry('${t['id']}', '${t['type']}', _n(t['amount'])),
  ];
  final opening = _n(c['openingDebt']);
  final adjust = c['ledgerV'] == 1
      ? _n(c['ledgerAdjust'])
      : DebtLedger.migrationAdjust(
          opening: opening, legacyDebt: _n(c['debt']), entries: entries);
  return DebtLedger.customerBalance(
      opening: opening, adjust: adjust, entries: entries);
}

CorrectionPlan planAuditCorrections({
  required List<Map<String, dynamic>> customers,
  required List<Map<String, dynamic>> transactions,
  required Set<String> applied,
}) {
  final conflicts = <String>[];
  final charges = <Map<String, dynamic>>[];
  final recl = <Map<String, dynamic>>[];
  final before = <String, double>{}, after = <String, double>{};
  if (applied.contains(auditCorrectionId)) {
    return CorrectionPlan(const [], const [], const ['طُبّق هذا التصحيح مسبقاً'], before, after);
  }
  final customerIds = <String, int>{};
  final transactionIds = <String, int>{};
  final operationIds = <String, int>{};
  void count(Map<String, int> counts, Object? value) {
    final key = '${value ?? ''}'.trim();
    if (key.isNotEmpty) counts.update(key, (n) => n + 1, ifAbsent: () => 1);
  }
  for (final c in customers) {
    count(customerIds, c['id']);
  }
  for (final t in transactions) {
    count(transactionIds, t['id']);
    count(operationIds, t['opId']);
  }

  bool uniqueTransaction(Map<String, dynamic> t) {
    final op = '${t['opId'] ?? ''}'.trim();
    return transactionIds['${t['id'] ?? ''}'.trim()] == 1 &&
        (op.isEmpty || operationIds[op] == 1) &&
        t['voided'] != true;
  }

  Map<String, dynamic>? cust(String pid) {
    final m = customers.where((c) => '${c['portalSubscriptionId']}' == pid).toList();
    if (m.length != 1 || customerIds['${m.first['id'] ?? ''}'.trim()] != 1) {
      return null;
    }
    return m.first;
  }

  List<Map<String, dynamic>> of(Map<String, dynamic> c) =>
      transactions.where((t) => '${t['customerId']}' == '${c['id']}').toList();

  for (final pid in const ['11516856', '11517000']) {
    final c = cust(pid);
    if (c == null) {
      conflicts.add('$pid: الزبون غير موجود أو مكرر');
      continue;
    }
    final t = of(c);
    final inc = t.where((x) => x['type'] == 'income').toList();
    final b = _bal(c, t);
    before[pid] = b;
    if (t.length != 1 || inc.length != 1 || !uniqueTransaction(inc.first) || !b.isFinite || _n(inc.first['amount']) != 35000 || (b + 35000).abs() > 0.5) {
      conflicts.add('$pid: الحالة لا تطابق المدقَّق (قبض 35,000 وحيد، رصيد −35,000)');
      continue;
    }
    charges.add({'customerId': '${c['id']}', 'amount': 35000.0, 'receiptId': '${inc.first['id']}', 'note': 'تصحيح تدقيق: استحقاق مفقود لتفعيل مقبوض'});
    after[pid] = 0;
  }

  final f = cust('11865738');
  if (f == null) {
    conflicts.add('11865738: الزبون غير موجود أو مكرر');
  } else {
    final t = of(f);
    final w = t.where((x) => x['type'] == 'waiver').toList();
    final b = _bal(f, t);
    before['11865738'] = b;
    if (w.length != 1 || !t.every(uniqueTransaction) || !b.isFinite ||
        _n(w.first['amount']) != 10000 ||
        t.any((x) => x['type'] == 'income') ||
        (b - 35000).abs() > 0.5) {
      conflicts.add('11865738: الحالة لا تطابق المدقَّق (إسقاط 10,000 وحيد بلا قبض، دين 35,000)');
    } else {
      recl.add({'txId': '${w.first['id']}', 'customerId': '${f['id']}', 'from': 'waiver', 'to': 'income'});
      after['11865738'] = b; // لا يتغير: income و waiver يطرحان نفس المبلغ
    }
  }
  if (conflicts.isNotEmpty) {
    return CorrectionPlan(const [], const [], conflicts, before, const {});
  }
  return CorrectionPlan(charges, recl, conflicts, before, after);
}
