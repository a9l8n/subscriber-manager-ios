import 'package:flutter/material.dart';
import '../core/i18n.dart';
import 'package:intl/intl.dart';

import '../services/app_state.dart';
import '../services/finance/finance_engine.dart';
import '../services/finance/finance_time.dart';
import 'finance_detail_screen.dart';

/// مشترك سُجّل منه مبلغ مستلم خلال الشهر الحالي (بتوقيت بغداد).
class ReceivedEntry {
  final String name;
  final double total;
  final bool paidDebt; // واصل على دين
  final bool paidActivation; // تفعيل مدفوع (مقدماً)
  final DateTime? last;
  final String subject; // مفتاح المشترك الموحّد (لعرض حركاته)
  const ReceivedEntry(
      this.name, this.total, this.paidDebt, this.paidActivation, this.last,
      [this.subject = '']);
}

/// المقبوض من المشتركين بالشهر الحالي، من المحرك المالي الموحّد (نفس مصدر الرئيسية والتقارير):
/// تسديد (income) + تجديد نقدي (activation_paid) من المخزنين دون احتساب العملية مرتين.
/// كل مشترك يظهر مرة واحدة.
List<ReceivedEntry> monthReceived() {
  final rows = AppState.i.finance
      .query(range: FinRange.cycle(), kinds: finCollectedKinds);
  final total = <String, double>{};
  final names = <String, String>{};
  final debt = <String, bool>{};
  final act = <String, bool>{};
  final last = <String, DateTime?>{};
  for (final t in rows) {
    final k = t.subject.isEmpty ? 'tx:${t.uid}' : t.subject;
    total[k] = (total[k] ?? 0) + t.amount;
    if (t.name.isNotEmpty) names.putIfAbsent(k, () => t.name);
    if (t.kind == FinKind.payment) debt[k] = true;
    if (t.kind == FinKind.cashActivation) act[k] = true;
    final prev = last[k];
    if (t.wall != null && (prev == null || t.wall!.isAfter(prev))) last[k] = t.wall;
  }
  final out = [
    for (final k in total.keys)
      ReceivedEntry(names[k] ?? (k.startsWith('tx:') ? 'غير محدَّد' : k),
          total[k]!, debt[k] == true, act[k] == true, last[k],
          k.startsWith('tx:') ? '' : k)
  ]..sort((a, b) => (b.last ?? DateTime.utc(2000)).compareTo(a.last ?? DateTime.utc(2000)));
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
      appBar: AppBar(title: Text(Tr.t('المقبوض هذه الدورة'))),
      body: list.isEmpty
          ? Center(child: Text(Tr.t('ماكو مبالغ مستلمة هذه الدورة')))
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
                      Text(Tr.p('قبضت من {0} مشترك', [list.length]),
                          style: const TextStyle(
                              fontSize: 18, fontWeight: FontWeight.w900)),
                      const SizedBox(height: 4),
                      FinanceTap(
                        title: Tr.t('مقبوضات الدورة'),
                        kinds: finIncomeKinds,
                        child: Text(Tr.p('المجموع {0} د.ع', [fmt.format(total)]),
                            style: TextStyle(color: cs.onSurfaceVariant)),
                      ),
                      const SizedBox(height: 4),
                      Text(
                          Tr.p('سدّدوا دين (واصل): {0} · دفعوا مقدماً (تفعيل مدفوع): {1}', [paidDebt, advance]),
                          style: TextStyle(
                              fontSize: 12.5, color: cs.onSurfaceVariant)),
                    ]),
              ),
              const SizedBox(height: 10),
              for (final e in list)
                InkWell(
                  onTap: e.subject.isEmpty
                      ? null
                      : () => FinanceDetailScreen.open(context,
                          title: e.name,
                          period: FinPeriod.cycle,
                          kinds: finIncomeKinds,
                          subject: e.subject),
                  child: Container(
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
                    Text(Tr.p('{0} د.ع', [fmt.format(e.total)]),
                        style: const TextStyle(fontWeight: FontWeight.w900)),
                  ]),
                )),
            ]),
    );
  }
}
