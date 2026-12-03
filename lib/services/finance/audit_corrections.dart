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
  var s = _n(c['openingDebt']) + _n(c['ledgerAdjust']);
  for (final t in txs) {
    final a = _n(t['amount']);
    switch ('${t['type']}') {
      case 'charge':
        s += a;
      case 'income' || 'waiver':
        s -= a;
    }
  }
  return s;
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
  Map<String, dynamic>? cust(String pid) {
    final m = customers.where((c) => '${c['portalSubscriptionId']}' == pid).toList();
    return m.length == 1 ? m.first : null;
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
    if (t.length != 1 || inc.length != 1 || _n(inc.first['amount']) != 35000 || (b + 35000).abs() > 0.5) {
      conflicts.add('$pid: الحالة لا تطابق المدقَّق (قبض 35,000 وحيد، رصيد −35,000)');
      continue;
    }
    charges.add({'customerId': '${c['id']}', 'amount': 35000.0, 'note': 'تصحيح تدقيق: استحقاق مفقود لتفعيل مقبوض'});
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
    if (w.length != 1 ||
        _n(w.first['amount']) != 10000 ||
        t.any((x) => x['type'] == 'income') ||
        (b - 35000).abs() > 0.5) {
      conflicts.add('11865738: الحالة لا تطابق المدقَّق (إسقاط 10,000 وحيد بلا قبض، دين 35,000)');
    } else {
      recl.add({'txId': '${w.first['id']}', 'from': 'waiver', 'to': 'income'});
      after['11865738'] = b; // لا يتغير: income و waiver يطرحان نفس المبلغ
    }
  }
  if (conflicts.isNotEmpty) {
    return CorrectionPlan(const [], const [], conflicts, before, const {});
  }
  return CorrectionPlan(charges, recl, conflicts, before, after);
}
