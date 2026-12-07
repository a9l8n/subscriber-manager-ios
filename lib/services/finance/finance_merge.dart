// دمج المخازن المالية (transactions / ftthHistory / closedPeriods) عند المزامنة والاستيراد.
// قواعد: الاتحاد بالمعرّف الفريد؛ الحالي يغلب عند التعارض (والقادم يُسجَّل تعارضاً)؛
// المحذوف المعتمد (deletedOps/deletedOpIds) لا يُحيا ولا يتكرر؛ لا حذف تلقائي لشيء؛
// حركة بلا معرّف: مضاعفات متعددة (أكبر عدد من الجانبين) لأن التشابه وحده ليس دليل تكرار.
import 'dart:convert';

import 'finance_engine.dart';
import 'finance_time.dart';

class FinMergeResult {
  final List<Map<String, dynamic>> merged;
  final List<Map<String, dynamic>> conflicts;
  final int skippedDeleted;
  final int added;
  const FinMergeResult(this.merged, this.conflicts, this.skippedDeleted, this.added);
}

class FinanceMerge {
  static double _n(Object? v) =>
      v is num ? v.toDouble() : double.tryParse('${v ?? ''}') ?? 0;

  /// مفتاح المعرّف الفريد للحركة ('' إن لم يوجد).
  static String idKey(Map t) {
    final op = '${t['opId'] ?? ''}'.trim();
    if (op.isNotEmpty) return op;
    final id = '${t['id'] ?? ''}'.trim();
    return id.isEmpty ? '' : 'id:$id';
  }

  static String _sig(Map t) =>
      '${t['type']}|${_n(t['amount'])}|${t['createdAt'] ?? t['date'] ?? ''}|${t['customerId'] ?? t['subId'] ?? ''}|${t['description'] ?? ''}';

  /// كل معرّفات المحذوفات المعتمدة (id و opId) من الجانبين.
  static Set<String> tombstones(
      Iterable<Map> deletedOps, Iterable<Object?> deletedOpIds) {
    final out = <String>{};
    for (final d in deletedOps) {
      final id = '${d['id'] ?? ''}'.trim();
      final op = '${d['opId'] ?? ''}'.trim();
      if (id.isNotEmpty) {
        out
          ..add(id)
          ..add('id:$id');
      }
      if (op.isNotEmpty) out.add(op);
    }
    for (final d in deletedOpIds) {
      final s = '$d'.trim();
      if (s.isNotEmpty) {
        out
          ..add(s)
          ..add('id:$s');
      }
    }
    return out;
  }

  static bool _isDeleted(Map t, Set<String> tomb) {
    final id = '${t['id'] ?? ''}'.trim();
    final op = '${t['opId'] ?? ''}'.trim();
    return (id.isNotEmpty && (tomb.contains(id) || tomb.contains('id:$id'))) ||
        (op.isNotEmpty && tomb.contains(op));
  }

  static bool _same(Map a, Map b) {
    final kind = finKindForTransaction(a);
    if (kind != finKindForTransaction(b)) return false;
    if (kind == FinKind.portalFunding &&
        FinanceAccount.fromField(a['fundingAccount']) !=
            FinanceAccount.fromField(b['fundingAccount'])) return false;
    if ((_n(a['amount']) - _n(b['amount'])).abs() > 0.000001) return false;
    final sa = '${a['customerId'] ?? a['subId'] ?? ''}';
    final sb = '${b['customerId'] ?? b['subId'] ?? ''}';
    if (sa != sb) return false;
    final wa = BaghdadTime.parse(a['createdAt'] ?? a['date']);
    final wb = BaghdadTime.parse(b['createdAt'] ?? b['date']);
    if (wa == null || wb == null) return wa == wb;
    return wa.isAtSameMomentAs(wb);
  }

  /// يدمج قائمتين. الترتيب: الحالي أولاً (يغلب) ثم ما انفرد به القادم.
  static FinMergeResult mergeLists(
    List<Map<String, dynamic>> current,
    List<Map<String, dynamic>> incoming,
    Set<String> tomb,
  ) {
    final out = <Map<String, dynamic>>[];
    final byKey = <String, Map<String, dynamic>>{};
    final conflicts = <Map<String, dynamic>>[];
    var skipped = 0, added = 0;
    final noIdCur = <String, int>{};
    for (final t in current) {
      if (_isDeleted(t, tomb)) {
        skipped++;
        continue;
      }
      final k = idKey(t);
      if (k.isEmpty) {
        noIdCur[_sig(t)] = (noIdCur[_sig(t)] ?? 0) + 1;
        out.add(t);
        continue;
      }
      final prev = byKey[k];
      if (prev == null) {
        byKey[k] = t;
        out.add(t);
      } else if (_same(prev, t)) {
        // تكرار حرفي لنفس المعرّف داخل الجانب نفسه: يُبقى واحد (لا حذف لمحتوى مختلف)
      } else {
        out.add(t);
        conflicts.add({'key': k, 'kept': prev, 'other': t, 'where': 'current'});
      }
    }
    final noIdIn = <String, int>{};
    for (final t in incoming) {
      if (_isDeleted(t, tomb)) {
        skipped++;
        continue;
      }
      final k = idKey(t);
      if (k.isEmpty) {
        final s = _sig(t);
        final seen = (noIdIn[s] ?? 0) + 1;
        noIdIn[s] = seen;
        if (seen > (noIdCur[s] ?? 0)) {
          out.add(t);
          added++;
          noIdCur[s] = seen; // لا نضيف أكثر من أكبر عدد من الجانبين
        }
        continue;
      }
      final prev = byKey[k];
      if (prev == null) {
        byKey[k] = t;
        out.add(t);
        added++;
      } else if (!_same(prev, t)) {
        conflicts.add({'key': k, 'kept': prev, 'other': t, 'where': 'incoming'});
      }
    }
    return FinMergeResult(out, conflicts, skipped, added);
  }

  /// الأشهر المقفلة: الحالي يغلب بالمعرّف؛ اختلاف الأرقام يُسجَّل ولا يُطبَّق بصمت.
  static ({List<Map<String, dynamic>> periods, List<Map<String, dynamic>> conflicts})
      mergeClosed(List<Map<String, dynamic>> current,
          List<Map<String, dynamic>> incoming) {
    const fields = [
      'collected',
      'expenses',
      'portalFunding',
      'activationCosts',
      'activations',
      'activationsAmount',
      'ownerDue',
      'ownerPaid',
      'debtTotal'
    ];
    final by = <String, Map<String, dynamic>>{};
    final conflicts = <Map<String, dynamic>>[];
    String periodKey(Map<String, dynamic> p) {
      final id = '${p['id'] ?? ''}'.trim();
      if (id.isNotEmpty) return 'id:$id';
      if (p['summary'] is Map || p['debts'] is List) {
        final from = '${p['from'] ?? ''}';
        final to = '${p['to'] ?? ''}';
        return from.isEmpty && to.isEmpty
            ? 'legacy:${jsonEncode(p)}'
            : 'legacy:$from|$to|${p['label'] ?? ''}';
      }
      final month = '${p['month'] ?? ''}'.trim();
      return month.isEmpty ? 'record:${jsonEncode(p)}' : 'month:$month';
    }

    final periods = [...current];
    for (final p in current) {
      by.putIfAbsent(periodKey(p), () => p);
    }
    for (final p in incoming) {
      final k = periodKey(p);
      final prev = by[k];
      if (prev == null) {
        by[k] = p;
        periods.add(p);
        continue;
      }
      final diffs = [
        for (final f in fields)
          if ((_n(prev[f]) - _n(p[f])).abs() > 0.0001) f
      ];
      if (diffs.isNotEmpty) {
        conflicts.add({
          'period': k,
          'fields': diffs,
          'kept': {for (final f in diffs) f: prev[f]},
          'incoming': {for (final f in diffs) f: p[f]},
        });
      }
    }
    return (periods: periods, conflicts: conflicts);
  }
}
