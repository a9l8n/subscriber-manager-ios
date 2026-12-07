// أداة بصمة مالية حتمية تُستعمل لاختبارات التكافؤ (M0) ولاحقاً للمقارنة
// بين المصدر القديم (app_state JSON) والمصدر العلائقي (M2).
//
// البصمة تقرأ فقط مخرجات المحرك المالي القائم (FinanceEngine/DebtLedger/OwnerLedger)
// ولا تعيد أي حساب بنفسها. أي اختلاف في البصمة = اختلاف في السلوك المالي.
import 'dart:convert';

import 'package:wakeel_app/services/app_state.dart';
import 'package:wakeel_app/services/finance/finance_engine.dart';
import 'package:wakeel_app/services/finance/finance_time.dart';

/// ترتيب مفاتيح الخرائط recursively حتى تكون المقارنة مستقلة عن ترتيب الإدراج.
Object? canonicalize(Object? value) {
  if (value is Map) {
    final keys = value.keys.map((k) => '$k').toList()..sort();
    return {for (final k in keys) k: canonicalize(value[k])};
  }
  if (value is List) return [for (final v in value) canonicalize(v)];
  // 0 و0.0 نفس الرقم: SQLite REAL قد تعيد double حيث كان المصدر int.
  if (value is num) return value.toDouble();
  return value;
}

String canonicalJson(Object? value) => jsonEncode(canonicalize(value));

/// فرق تفصيلي بين قيمتين (فارغ = متطابقتان).
List<String> financialDiff(Object? expected, Object? actual, [String path = '']) {
  final out = <String>[];
  if (expected is Map && actual is Map) {
    final keys = <String>{
      for (final k in expected.keys) '$k',
      for (final k in actual.keys) '$k',
    };
    for (final k in keys) {
      out.addAll(financialDiff(
          expected[k], actual[k], path.isEmpty ? k : '$path.$k'));
    }
    return out;
  }
  if (expected is List && actual is List) {
    if (expected.length != actual.length) {
      out.add('$path: length ${expected.length} != ${actual.length}');
    }
    final n = expected.length < actual.length ? expected.length : actual.length;
    for (var i = 0; i < n; i++) {
      out.addAll(financialDiff(expected[i], actual[i], '$path[$i]'));
    }
    return out;
  }
  if (canonicalJson(expected) != canonicalJson(actual)) {
    out.add('$path: ${canonicalJson(expected)} != ${canonicalJson(actual)}');
  }
  return out;
}

Map<String, dynamic> _summary(FinanceEngine engine, FinRange range) {
  final m = engine.summarize(range);
  return {
    'payments': m.payments,
    'cashActivations': m.cashActivations,
    'collected': m.collected,
    'expenses': m.expenses,
    'rebateReceived': m.rebateReceived,
    'rebateAccrued': m.rebateAccrued,
    'waived': m.waived,
    'newCharges': m.newCharges,
    'adjustCharges': m.adjustCharges,
    'adjustWaivers': m.adjustWaivers,
    'priorDebtCollected': m.priorDebtCollected,
    'archivedDebtCollected': m.archivedDebtCollected,
    'previousDebtCollected': m.previousDebtCollected,
    'unpairedDebtActivation': m.unpairedDebtActivation,
    'unclassifiedPayments': m.unclassifiedPayments,
    'netCashFlow': m.netCashFlow,
    'netProfitAccrual': m.netProfitAccrual,
    'accrualRevenue': m.accrualRevenue,
    'subscriptionNetFlow': m.subscriptionNetFlow,
    'payers': m.payers,
    'paymentsCount': m.paymentsCount,
    'cashActivationsCount': m.cashActivationsCount,
    'debtActivationsCount': m.debtActivationsCount,
    'expensesCount': m.expensesCount,
    'unpairedCount': m.unpairedCount,
    'unclassifiedCount': m.unclassifiedCount,
    'archivedDebtCount': m.archivedDebtCount,
  };
}

/// بصمة كاملة لحالة AppState: العملاء وأرصدتهم، المخزنان لكل مشترك،
/// ملخصات المحرك لفترات ثابتة، الحركات المحتسبة، المشاكل، دفتر المالك والنوايا.
Map<String, dynamic> captureFinancialFingerprint(AppState s) {
  final engine = s.finance;

  final customerRows = [...s.customers]
    ..sort((a, b) => '${a['id']}'.compareTo('${b['id']}'));
  final customers = [
    for (final c in customerRows)
      {
        'id': '${c['id'] ?? ''}',
        'portal': '${c['portalSubscriptionId'] ?? ''}',
        'openingDebt': c['openingDebt'],
        'ledgerAdjust': c['ledgerAdjust'],
        'ledgerV': c['ledgerV'],
        'debt': c['debt'],
        'balance': s.debtForCustomer(c),
      }
  ];

  final subjectIds = <String>{};
  for (final c in s.customers) {
    final id = '${c['id'] ?? ''}'.trim();
    if (id.isNotEmpty) subjectIds.add(id);
  }
  final hist = s.settings['ftthHistory'];
  if (hist is List) {
    for (final h in hist) {
      if (h is! Map) continue;
      final id = '${h['subId'] ?? ''}'.trim();
      if (id.isNotEmpty) subjectIds.add(id);
    }
  }
  for (final key in ['ftthDebts', 'ftthDebtBase']) {
    final m = s.settings[key];
    if (m is Map) {
      for (final k in m.keys) {
        if ('$k'.trim().isNotEmpty) subjectIds.add('$k');
      }
    }
  }
  final subjects = subjectIds.toList()..sort();

  final txs = [...engine.txs]..sort((a, b) => a.uid.compareTo(b.uid));
  final issues = [...engine.issues]
    ..sort((a, b) => '${a.code}|${a.uid}'.compareTo('${b.code}|${b.uid}'));
  final intents = [...s.financialIntents]
    ..sort((a, b) => '${a['opId']}'.compareTo('${b['opId']}'));
  final owner = s.ownerSummary;

  return {
    'customers': customers,
    'subjects': [
      for (final id in subjects) {'id': id, 'debt': s.debtFor(id)}
    ],
    'totalDebt': s.totalDebt,
    'owner': {
      'capitalOutstanding': owner.capitalOutstanding,
      'totalDue': owner.totalDue,
      'cashDelta': owner.cashDelta,
      'cardDelta': owner.cardDelta,
      'zainCashDelta': owner.zainCashDelta,
      'electronicDelta': owner.electronicDelta,
      'rebateShare': owner.rebateShare,
      'settlements': owner.settlements,
    },
    'summaryAll': _summary(engine, FinRange.all),
    'summaryJan': _summary(engine, FinRange.monthOf('2026-01')),
    'summaryFeb': _summary(engine, FinRange.monthOf('2026-02')),
    'countedTransactions': [
      for (final t in txs) '${t.uid}|${t.kind.name}|${t.amount}|${t.subject}'
    ],
    'excludedCount': engine.excluded.length,
    'issues': [for (final i in issues) '${i.code}|${i.uid}'],
    'intents': [for (final e in intents) '${e['opId']}|${e['status']}'],
  };
}
