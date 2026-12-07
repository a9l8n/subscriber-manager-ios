import 'dart:convert';

import '../../services/finance/closed_period_compat.dart';
import 'legacy_field_policy.dart';
import 'legacy_state_view.dart';

/// تحقق الإكمال غير المالي: كل زوج (كيان، حقل، قيمة) في المصدر يجب أن يوجد
/// في الإسقاط بنفس العدد على الأقل. لا يُطبع أي قيمة، فقط أسماء الحقول.
///
/// الاستثناءات الموثقة:
/// - القيم null والمفاتيح السرية لا تُقارن (لا تُخزَّن أصلاً).
/// - الأعلام false وledgerV=0 تعادل الغياب.
/// - الإعدادات المهاجَرة إلى جداول تُقارن بمالكها لا هنا.
class LegacyCompleteness {
  const LegacyCompleteness._();

  static const Set<String> migratedSettings = {
    'ftthHistory', 'ftthDebts', 'ftthDebtBase', 'debtMergePolicy',
    'debtIntents', 'debtOps', 'debtServiceExceptions', 'ownerLedger',
    'deletedOps', 'deletedOpIds', 'ftthInAppRenewals', 'ftthExpiresSnapshot',
  };

  /// [preservedRows] = نصوص JSON قانونية لسجلات حُجرت (محفوظة في مكان آخر).
  static List<String> missing(
    Map<String, dynamic> source,
    Map<String, dynamic> projected, {
    Set<String> preservedRows = const {},
  }) {
    final a = _pairs(source, preservedRows);
    final b = _pairs(projected, const {});
    final out = <String>[];
    for (final entry in a.entries) {
      final have = b[entry.key] ?? 0;
      if (have < entry.value) {
        out.add('${_display(entry.key)} ×${entry.value - have}');
      }
    }
    return out..sort();
  }

  static Map<String, int> _pairs(
      Map<String, dynamic> state, Set<String> preserved) {
    final out = <String, int>{};
    void add(String entity, String field, Object? value) {
      if (value == null) return;
      if (value == false) return;
      if (field == 'ledgerV' && value is num && value == 0) return;
      // لقطة معرّفات العمليات مجموعة لا قائمة: الترتيب ليس جزءاً من المعنى.
      final normalized = field == 'uids' && value is List
          ? ([for (final v in value) '$v']..sort())
          : value;
      final key = '$entity|$field|${_canon(normalized)}';
      out[key] = (out[key] ?? 0) + 1;
    }

    void addRow(String entity, Map<String, dynamic> row) {
      if (preserved.contains(canonicalJson(row))) return;
      for (final entry in row.entries) {
        if (LegacyFieldPolicy.isSecretKey(entry.key)) continue;
        add(entity, entry.key, entry.value);
      }
    }

    final view = LegacyStateView.from(state);
    for (final c in view.customers) {
      addRow('customer', c);
    }
    for (final t in view.transactions) {
      addRow('transaction', t.row);
    }
    for (final p in view.closedPeriods) {
      final n = normalizeClosedPeriod(Map<String, dynamic>.from(p));
      final debtors = n.remove('debtors');
      n.remove('debts');
      addRow('closedPeriod', n);
      if (debtors is List) {
        for (final d in debtors) {
          if (d is Map) addRow('closedPeriodDebtor', Map<String, dynamic>.from(d));
        }
      }
    }
    for (final entry in view.settings.entries) {
      if (migratedSettings.contains(entry.key)) continue;
      if (LegacyFieldPolicy.nonImportableSettings.contains(entry.key)) continue;
      if (LegacyFieldPolicy.isSecretKey(entry.key)) continue;
      add('setting', entry.key, entry.value);
    }
    final ownerLedger = view.settings['ownerLedger'];
    if (ownerLedger is List) {
      for (final e in ownerLedger) {
        if (e is Map) addRow('ownerEntry', Map<String, dynamic>.from(e));
      }
    }
    final intents = view.settings['debtIntents'];
    if (intents is Map) {
      for (final e in intents.entries) {
        final value = e.value;
        if (value is Map) {
          for (final f in value.entries) {
            if (LegacyFieldPolicy.isSecretKey('${f.key}')) continue;
            add('debtIntent', '${e.key}.${f.key}', f.value);
          }
        }
      }
    }
    final debtOps = view.settings['debtOps'];
    if (debtOps is Map) {
      for (final e in debtOps.entries) {
        final value = e.value;
        if (value is Map) {
          for (final f in value.entries) {
            if (LegacyFieldPolicy.isSecretKey('${f.key}')) continue;
            add('debtOperation', '${e.key}.${f.key}', f.value);
          }
        }
      }
    }
    return out;
  }

  static String _display(String key) {
    final parts = key.split('|');
    return parts.length >= 2 ? '${parts[0]}.${parts[1]}' : parts.first;
  }

  static Object? _canon(Object? value) {
    if (value is Map) {
      final keys = value.keys.map((k) => '$k').toList()..sort();
      return {for (final k in keys) k: _canon(value[k])};
    }
    if (value is List) return [for (final v in value) _canon(v)];
    if (value is num) return value.toDouble();
    return value;
  }

  /// نص قانوني حتمي يُستعمل لمطابقة السجلات المحجورة.
  static String canonicalJson(Object? value) => jsonEncode(_canon(value));
}
