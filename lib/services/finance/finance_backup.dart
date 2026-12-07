// نسخة احتياطية مالية آمنة: حركات + سجل البوابة + المحذوفات + الأشهر المقفلة + حقول الأرصدة.
// لا تتضمن بيانات البطاقات ولا كلمات المرور ولا الرموز (تُنزع بالاسم تلقائياً)،
// ولا هواتف/عناوين المشتركين. تحمل بصمة سلامة للتحقق قبل الاسترجاع.
// الاسترجاع دالة نقية تُرجع حالة جديدة (لا تعدّل المدخل)؛ AppState يحفظ لقطة كاملة قبل تطبيقها.
import 'dart:convert';

import 'finance_engine.dart' show fnv1a;
import 'finance_merge.dart';
import 'owner_reconciliation.dart';

class FinanceBackup {
  static const String format = 'wakeel-finance-backup';
  static const int version = 1;

  static final RegExp _secretKey = RegExp(
      r'(card|pass|pwd|secret|token|cvv|iban|otp|(^|_)pin($|_))',
      caseSensitive: false);

  static dynamic scrub(dynamic v) {
    if (v is Map) {
      return {
        for (final e in v.entries)
          if (!_secretKey.hasMatch('${e.key}')) '${e.key}': scrub(e.value)
      };
    }
    if (v is List) return [for (final x in v) scrub(x)];
    return v;
  }

  static List<Map<String, dynamic>> _list(Object? v) => v is List
      ? [for (final x in v) if (x is Map) Map<String, dynamic>.from(x)]
      : <Map<String, dynamic>>[];

  static Map<String, dynamic> _map(Object? v) =>
      v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};

  static const _customerFields = [
    'id',
    'portalSubscriptionId',
    'username',
    'name',
    'openingDebt',
    'ledgerAdjust',
    'ledgerV',
    'debt',
  ];

  static const _settingKeys = [
    'ftthHistory',
    'deletedOps',
    'deletedOpIds',
    'ftthDebtBase',
    'ftthDebts',
    'debtMergePolicy',
    'rebatePerActivation',
    'rebatePerActivationIqd',
    'ftthInAppRenewals',
    'ownerLedger',
    ownerOpeningKey,
    ownerOpeningHistoryKey,
    ownerMatchesKey,
    ownerCycleKey,
    financeResetHistoryKey,
    'auditCorrections',
    'debtIntents',
    'debtOps',
    'debtServiceExceptions',
  ];

  static String checksum(Map<String, dynamic> payload) {
    final s = jsonEncode(payload);
    final a = fnv1a(s);
    final b = fnv1a('${s.length}:$s');
    return '${a.toRadixString(16).padLeft(8, '0')}${b.toRadixString(16).padLeft(8, '0')}';
  }

  /// [state] = localState (customers/transactions/closedPeriods/settings).
  static Map<String, dynamic> build(Map<String, dynamic> state, {DateTime? now}) {
    final st = _map(state['settings']);
    final payload = <String, dynamic>{
      'transactions': scrub(_list(state['transactions'])),
      'closedPeriods': scrub(_list(state['closedPeriods'])),
      'customers': [
        for (final c in _list(state['customers']))
          {for (final f in _customerFields) if (c.containsKey(f)) f: c[f]}
      ],
      'settings': {
        for (final k in _settingKeys)
          if (st.containsKey(k)) k: scrub(st[k])
      },
    };
    return {
      'format': format,
      'version': version,
      'createdAt': (now ?? DateTime.now()).toUtc().toIso8601String(),
      'counts': {
        'transactions': (payload['transactions'] as List).length,
        'ftthHistory': ((payload['settings'] as Map)['ftthHistory'] as List?)?.length ?? 0,
        'closedPeriods': (payload['closedPeriods'] as List).length,
        'customers': (payload['customers'] as List).length,
      },
      'checksum': checksum(payload),
      'payload': payload,
    };
  }

  /// null = سليمة، وإلا سبب الرفض.
  static String? verify(Object? backup) {
    if (backup is! Map) return 'ملف غير صالح';
    if (backup['format'] != format) return 'ليست نسخة مالية من هذا التطبيق';
    if (backup['version'] is! int || (backup['version'] as int) > version) {
      return 'إصدار النسخة غير مدعوم';
    }
    final p = backup['payload'];
    if (p is! Map) return 'المحتوى مفقود';
    if (checksum(Map<String, dynamic>.from(p)) != backup['checksum']) {
      return 'بصمة السلامة غير مطابقة (الملف تالف أو معدَّل)';
    }
    return null;
  }

  static List<Map<String, dynamic>> mergeOwnerEntries(
      List<Map<String, dynamic>> current,
      List<Map<String, dynamic>> incoming) {
    final owner = [...current];
    final ownerIds = {for (final e in owner) '${e['id'] ?? ''}'};
    final ownerJson = owner.map(jsonEncode).toSet();
    for (final entry in incoming) {
      final id = '${entry['id'] ?? ''}';
      if (id.isEmpty ? ownerJson.add(jsonEncode(entry)) : ownerIds.add(id)) {
        owner.add(entry);
      }
    }
    return owner;
  }

  /// يُرجع الحالة بعد الاسترجاع + أرقام العملاء التي لم تعد موجودة (لا تُنشأ).
  static ({Map<String, dynamic> state, List<String> missingCustomers}) apply(
      Map<String, dynamic> state, Map<String, dynamic> backup) {
    final err = verify(backup);
    if (err != null) throw FormatException(err);
    final p = Map<String, dynamic>.from(backup['payload'] as Map);
    final out = Map<String, dynamic>.from(jsonDecode(jsonEncode(state)) as Map);
    final st = _map(out['settings']);
    final bs = _map(scrub(p['settings']));
    List ids(Object? value) => value is List ? value : const [];
    final deleted = [
      ..._list(st['deletedOps']),
      ..._list(bs['deletedOps']),
    ];
    final deletedIds = {...ids(st['deletedOpIds']), ...ids(bs['deletedOpIds'])};
    final tomb = FinanceMerge.tombstones(deleted, deletedIds);
    final tx = FinanceMerge.mergeLists(
        _list(out['transactions']), _list(scrub(p['transactions'])), tomb);
    final history = FinanceMerge.mergeLists(
        _list(st['ftthHistory']), _list(bs['ftthHistory']), tomb);
    final periods = FinanceMerge.mergeClosed(
        _list(out['closedPeriods']), _list(scrub(p['closedPeriods'])));
    out['transactions'] = tx.merged;
    out['closedPeriods'] = periods.periods;
    st['ftthHistory'] = history.merged;
    st['deletedOps'] = {
      for (final entry in deleted) jsonEncode(entry): entry,
    }.values.toList();
    st['deletedOpIds'] = deletedIds.toList();
    for (final key in const [
      'ftthDebtBase', 'ftthDebts', 'debtMergePolicy',
      'ftthInAppRenewals', 'auditCorrections', 'debtIntents', 'debtOps', 'debtServiceExceptions',
    ]) {
      st[key] = {..._map(bs[key]), ..._map(st[key])};
    }
    for (final key in ['rebatePerActivation', 'rebatePerActivationIqd']) {
      if (bs.containsKey(key)) st.putIfAbsent(key, () => bs[key]);
    }
    final oldOpening = bs[ownerOpeningKey];
    st[ownerOpeningHistoryKey] = mergeOwnerEntries(
      _list(st[ownerOpeningHistoryKey]), [
        ..._list(bs[ownerOpeningHistoryKey]),
        if (st[ownerOpeningKey] != null && oldOpening is Map &&
            jsonEncode(st[ownerOpeningKey]) != jsonEncode(oldOpening)) _map(oldOpening),
      ],
    );
    if (oldOpening is Map) st.putIfAbsent(ownerOpeningKey, () => oldOpening);
    st[ownerMatchesKey] = mergeOwnerEntries(
        _list(st[ownerMatchesKey]), _list(bs[ownerMatchesKey]));
    if (bs.containsKey(ownerCycleKey)) {
      st.putIfAbsent(ownerCycleKey, () => bs[ownerCycleKey]);
    }
    st[financeResetHistoryKey] = mergeOwnerEntries(
        _list(st[financeResetHistoryKey]), _list(bs[financeResetHistoryKey]));
    st['ownerLedger'] = mergeOwnerEntries(
        _list(st['ownerLedger']), _list(bs['ownerLedger']));
    st['financeMergeConflicts'] = [
      ..._list(st['financeMergeConflicts']),
      for (final c in tx.conflicts) {'kind': 'transactions', ...c},
      for (final c in history.conflicts) {'kind': 'ftthHistory', ...c},
      for (final c in periods.conflicts) {'kind': 'closedPeriod', ...c},
    ];
    out['settings'] = st;
    final cust = _list(out['customers']);
    final byId = <String, List<Map<String, dynamic>>>{};
    for (final c in cust) {
      final id = '${c['id'] ?? ''}'.trim();
      if (id.isNotEmpty) byId.putIfAbsent(id, () => []).add(c);
    }
    final missing = <String>[];
    for (final b in _list(p['customers'])) {
      final id = '${b['id'] ?? ''}'.trim();
      final matches = byId[id];
      final portal = '${b['portalSubscriptionId'] ?? ''}'.trim();
      if (matches == null || matches.length != 1 ||
          (portal.isNotEmpty && portal != '${matches.single['portalSubscriptionId'] ?? ''}'.trim())) {
        missing.add(id);
        continue;
      }
      final c = matches.single;
      const balanceFields = ['openingDebt', 'ledgerAdjust', 'ledgerV', 'debt'];
      if (balanceFields.any(c.containsKey)) continue;
      for (final f in balanceFields) {
        if (b.containsKey(f)) c[f] = b[f];
      }
    }
    out['customers'] = cust;
    return (state: out, missingCustomers: missing);
  }
}
