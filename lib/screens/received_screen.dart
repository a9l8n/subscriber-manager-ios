import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../services/app_state.dart';

/// مشترك سُجّل منه مبلغ مستلم خلال الشهر الحالي.
class ReceivedEntry {
  final String name;
  final double total;
  final bool paidDebt; // واصل على دين
  final bool paidActivation; // تفعيل مدفوع (مقدماً)
  final DateTime? last;
  const ReceivedEntry(
      this.name, this.total, this.paidDebt, this.paidActivation, this.last);
}

DateTime? _when(Map<dynamic, dynamic> t) {
  for (final k in const ['createdAt', 'date']) {
    final raw = '${t[k] ?? ''}'.trim();
    final d = DateTime.tryParse(raw);
    if (d != null) return d.toLocal();
  }
  return null;
}

/// المقبوض من المشتركين بالشهر الحالي: واصل (income) أو تفعيل مدفوع (activation_paid).
/// كل مشترك يظهر مرة واحدة. حركات البوابة تُستعمل فقط لمن ما عنده حركات محلية (لا ازدواج).
List<ReceivedEntry> monthReceived() {
  final st = AppState.i;
  final now = DateTime.now();
  bool thisMonth(DateTime? d) =>
      d != null && d.year == now.year && d.month == now.month;
  bool received(Object? type) => type == 'income' || type == 'activation_paid';

  String portalName(String id) {
    for (final row in st.subs) {
      final self = row['self'];
      if (self is Map && '${self['id'] ?? ''}' == id) {
        final c = row['customer'];
        final n = c is Map ? '${c['displayValue'] ?? ''}'.trim() : '';
        return n.isNotEmpty ? n : '${row['username'] ?? ''}';
      }
    }
    return '';
  }

  // مفتاح موحّد للمشترك: رقم البوابة إن وُجد، وإلا رقم العميل المحلي
  final localById = {for (final c in st.customers) '${c['id']}': c};
  String keyOf(String cid) {
    final local = localById[cid];
    final pid = '${local?['portalSubscriptionId'] ?? ''}'.trim();
    return pid.isNotEmpty ? pid : cid;
  }

  String nameOf(String cid, Map t) {
    final own = '${t['customerName'] ?? ''}'.trim();
    if (own.isNotEmpty) return own;
    final local = localById[cid];
    final ln = '${local?['name'] ?? ''}'.trim();
    if (ln.isNotEmpty) return ln;
    final pn = portalName(keyOf(cid));
    return pn.isNotEmpty ? pn : cid;
  }

  final totals = <String, double>{};
  final names = <String, String>{};
  final debt = <String, bool>{};
  final act = <String, bool>{};
  final last = <String, DateTime?>{};

  void add(String key, String name, Object? type, double amount, DateTime? d) {
    totals[key] = (totals[key] ?? 0) + amount;
    names.putIfAbsent(key, () => name);
    if (type == 'income') debt[key] = true;
    if (type == 'activation_paid') act[key] = true;
    final prev = last[key];
    if (d != null && (prev == null || d.isAfter(prev))) last[key] = d;
  }

  for (final t in st.transactions) {
    if (!received(t['type']) || !thisMonth(_when(t))) continue;
    final cid = '${t['customerId'] ?? ''}';
    final amount = t['amount'] is num ? (t['amount'] as num).toDouble() : 0.0;
    add(keyOf(cid), nameOf(cid, t), t['type'], amount, _when(t));
  }
  final hist = st.settings['ftthHistory'];
  if (hist is List) {
    final fromTx = totals.keys.toSet();
    for (final h in hist) {
      if (h is! Map || !received(h['type']) || !thisMonth(_when(h))) continue;
      final id = '${h['subId'] ?? ''}';
      // سجلات قديمة بمعرّف local:<id> كانت تُكتب بالخطأ بمخزن البوابة ولم تخصم من أي دين: لا تُعدّ مقبوضاً
      if (id.startsWith('local:') || fromTx.contains(id)) continue;
      final amount = h['amount'] is num ? (h['amount'] as num).toDouble() : 0.0;
      final n = portalName(id);
      add(id, n.isNotEmpty ? n : id, h['type'], amount, _when(h));
    }
  }
  final out = [
    for (final k in totals.keys)
      ReceivedEntry(names[k] ?? k, totals[k]!, debt[k] == true, act[k] == true,
          last[k])
  ]..sort((a, b) => (b.last ?? DateTime(2000)).compareTo(a.last ?? DateTime(2000)));
  return out;
}

class ReceivedScreen extends StatelessWidget {
  const ReceivedScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final list = monthReceived();
    final fmt = NumberFormat('#,###', 'en');
    final total = list.fold<double>(0, (s, e) => s + e.total);
    final paidDebt = list.where((e) => e.paidDebt).length;
    final advance = list.where((e) => e.paidActivation && !e.paidDebt).length;
    final df = DateFormat('MM-dd HH:mm', 'en');
    return Scaffold(
      appBar: AppBar(title: const Text('المقبوض هذا الشهر')),
      body: list.isEmpty
          ? const Center(child: Text('لا توجد مبالغ مستلمة هذا الشهر'))
          : ListView(padding: const EdgeInsets.all(14), children: [
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: cs.surface,
                  borderRadius: BorderRadius.circular(18),
                  border:
                      Border.all(color: cs.outlineVariant.withOpacity(.6)),
                ),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('قبضت من ${list.length} مشترك',
                          style: const TextStyle(
                              fontSize: 18, fontWeight: FontWeight.w900)),
                      const SizedBox(height: 4),
                      Text('المجموع ${fmt.format(total)} د.ع',
                          style: TextStyle(color: cs.onSurfaceVariant)),
                      const SizedBox(height: 4),
                      Text(
                          'سدّدوا دين (واصل): $paidDebt · دفعوا مقدماً (تفعيل مدفوع): $advance',
                          style: TextStyle(
                              fontSize: 12.5, color: cs.onSurfaceVariant)),
                    ]),
              ),
              const SizedBox(height: 10),
              for (final e in list)
                Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: cs.surface,
                    borderRadius: BorderRadius.circular(16),
                    border:
                        Border.all(color: cs.outlineVariant.withOpacity(.5)),
                  ),
                  child: Row(children: [
                    Expanded(
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(e.name,
                                style: const TextStyle(
                                    fontWeight: FontWeight.w800)),
                            const SizedBox(height: 2),
                            Text(
                                [
                                  if (e.paidDebt) 'سدّد دين',
                                  if (e.paidActivation) 'تفعيل مدفوع',
                                  if (e.last != null) df.format(e.last!),
                                ].join(' · '),
                                style: TextStyle(
                                    fontSize: 12, color: cs.onSurfaceVariant)),
                          ]),
                    ),
                    Text('${fmt.format(e.total)} د.ع',
                        style: const TextStyle(fontWeight: FontWeight.w900)),
                  ]),
                ),
            ]),
    );
  }
}
