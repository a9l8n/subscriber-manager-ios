import 'finance_values.dart';

/// توافق مخططات `closedPeriods`: يحوّل المخطط القديم
/// ({label, from, to, summary, debts[{customerId,name,debt}], transactions})
/// إلى الشكل الحالي للعرض فقط. لا يكتب شيئاً ولا يغيّر السجل الأصلي.
bool isLegacyClosedPeriod(Map<String, dynamic> p) =>
    p['cycleFrom'] == null && (p['summary'] is Map || p['debts'] is List);

double _n(Object? v) => v is num ? v.toDouble() : double.tryParse('$v') ?? 0;

String _month(Object? iso) {
  final s = '${iso ?? ''}';
  return s.length >= 7 ? s.substring(0, 7) : '';
}

/// نسخة عرض سليمة. السجل القديم يُوسم legacy=true و isTest=true ويُمنع تسديده من الأرشيف.
Map<String, dynamic> normalizeClosedPeriod(Map<String, dynamic> p) {
  p = normalizeFinanceFlags(p, const ['legacy', 'isTest']);
  if (!isLegacyClosedPeriod(p)) return p;
  final sum = p['summary'] is Map ? Map<String, dynamic>.from(p['summary'] as Map) : const <String, dynamic>{};
  final debts = p['debts'] is List ? p['debts'] as List : const [];
  final debtors = [
    for (final d in debts)
      if (d is Map)
        {
          'id': '${d['customerId'] ?? d['id'] ?? ''}',
          'name': '${d['name'] ?? ''}',
          'debt': _n(d['debt']),
        }
  ];
  return {
    ...p,
    'month': '${p['month'] ?? ''}'.isNotEmpty
        ? p['month']
        : (_month(p['to']).isNotEmpty ? _month(p['to']) : _month(p['from'])),
    'activations': p['activations'] ?? 0,
    'activationsAmount': _n(p['activationsAmount']),
    'expenses': p['expenses'] ?? _n(sum['expense']),
    'collected': p['collected'] ?? _n(sum['income']),
    'netCashFlow': p['netCashFlow'] ?? _n(sum['net']),
    'ownerDue': _n(p['ownerDue']),
    'ownerPaid': _n(p['ownerPaid'] ?? sum['ownerPaid']),
    'debtors': debtors,
    'debtTotal': debtors.fold<double>(0, (a, d) => a + _n(d['debt'])),
    'legacy': true,
    'isTest': p['isTest'] ?? true,
  };
}
