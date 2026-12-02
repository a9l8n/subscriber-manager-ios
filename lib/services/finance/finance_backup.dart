// نسخة احتياطية مالية آمنة: حركات + سجل البوابة + المحذوفات + الأشهر المقفلة + حقول الأرصدة.
// لا تتضمن بيانات البطاقات ولا كلمات المرور ولا الرموز (تُنزع بالاسم تلقائياً)،
// ولا هواتف/عناوين المشتركين. تحمل بصمة سلامة للتحقق قبل الاسترجاع.
// الاسترجاع دالة نقية تُرجع حالة جديدة (لا تعدّل المدخل)؛ AppState يحفظ لقطة كاملة قبل تطبيقها.
import 'dart:convert';

import 'finance_engine.dart' show fnv1a;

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
      ? [for (final x in v) if (x is Map) Map<String, dynamic>.from(scrub(x) as Map)]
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
      'transactions': _list(state['transactions']),
      'closedPeriods': _list(state['closedPeriods']),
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

  /// يُرجع الحالة بعد الاسترجاع + أرقام العملاء التي لم تعد موجودة (لا تُنشأ).
  static ({Map<String, dynamic> state, List<String> missingCustomers}) apply(
      Map<String, dynamic> state, Map<String, dynamic> backup) {
    final err = verify(backup);
    if (err != null) throw FormatException(err);
    final p = Map<String, dynamic>.from(backup['payload'] as Map);
    final out = Map<String, dynamic>.from(jsonDecode(jsonEncode(state)) as Map);
    out['transactions'] = _list(p['transactions']);
    out['closedPeriods'] = _list(p['closedPeriods']);
    final st = _map(out['settings']);
    final bs = _map(p['settings']);
    for (final k in _settingKeys) {
      if (bs.containsKey(k)) {
        st[k] = bs[k];
      } else {
        st.remove(k);
      }
    }
    out['settings'] = st;
    final cust = _list(out['customers']);
    final byId = {for (final c in cust) '${c['id']}': c};
    final missing = <String>[];
    for (final b in _list(p['customers'])) {
      final c = byId['${b['id']}'];
      if (c == null) {
        missing.add('${b['id']}');
        continue;
      }
      for (final f in const ['openingDebt', 'ledgerAdjust', 'ledgerV', 'debt']) {
        if (b.containsKey(f)) {
          c[f] = b[f];
        } else {
          c.remove(f);
        }
      }
    }
    out['customers'] = cust;
    return (state: out, missingCustomers: missing);
  }
}
