import 'package:flutter/material.dart';
import 'package:intl/intl.dart' hide TextDirection;

import '../services/app_state.dart';
import '../services/finance/finance_engine.dart';
import '../services/finance/finance_ids.dart';
import '../services/finance/finance_time.dart';
import '../services/finance/owner_ledger.dart';
import '../widgets/debt_retry.dart';

String _m(num v) => '${NumberFormat('#,###', 'en').format(v)} د.ع';

const _kindLabels = <OwnerKind, String>{
  OwnerKind.openingCash: 'رصيد افتتاحي — نقد',
  OwnerKind.openingCard: 'رصيد افتتاحي — ماستر',
  OwnerKind.openingWallet: 'رصيد افتتاحي — بوابة المشروع الوطني',
  OwnerKind.openingZainCash: 'رصيد افتتاحي — زين كاش',
  OwnerKind.capitalIn: 'رأس مال داخل',
  OwnerKind.capitalOut: 'رأس مال مُسترد',
  OwnerKind.withdrawal: 'مسحوب للمالك',
  OwnerKind.cashToCard: 'تحويل من النقد إلى ماستر',
  OwnerKind.cardToCash: 'تحويل من ماستر إلى النقد',
  OwnerKind.cashToZainCash: 'تحويل من النقد إلى زين كاش',
  OwnerKind.zainCashToCash: 'تحويل من زين كاش إلى النقد',
  OwnerKind.cardToZainCash: 'تحويل من ماستر إلى زين كاش',
  OwnerKind.zainCashToCard: 'تحويل من زين كاش إلى ماستر',
};

/// دفتر المالك والصندوق: يدوي بالكامل، بلا أي قيمة افتراضية ولا تعديل تلقائي للبيانات.
class OwnerLedgerScreen extends StatefulWidget {
  const OwnerLedgerScreen({super.key});
  @override
  State<OwnerLedgerScreen> createState() => _OwnerLedgerScreenState();
}

class _OwnerLedgerScreenState extends State<OwnerLedgerScreen> {
  final _cash = TextEditingController();
  final _card = TextEditingController();
  final _zainCash = TextEditingController();
  bool _adding = false;

  double? _v(String text) {
    final amount = double.tryParse(text.replaceAll(',', '').trim());
    return amount != null && amount.isFinite && amount >= 0 ? amount : null;
  }

  String _entryAmount(Object? value) {
    final amount = _v('$value');
    return amount == null ? 'مبلغ غير صالح' : _m(amount);
  }

  @override
  void dispose() {
    _cash.dispose();
    _card.dispose();
    _zainCash.dispose();
    super.dispose();
  }

  Future<void> _add() async {
    if (_adding) return;
    _adding = true;
    try {
      var kind = OwnerKind.capitalIn;
      var amount = '';
      var note = '';
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => Directionality(
          textDirection: TextDirection.rtl,
          child: StatefulBuilder(
            builder: (ctx, set) => AlertDialog(
              title: const Text('حركة جديدة بدفتر المالك'),
              content: Column(mainAxisSize: MainAxisSize.min, children: [
                DropdownButton<OwnerKind>(
                  isExpanded: true,
                  value: kind,
                  items: [
                    for (final k in OwnerKind.values)
                      DropdownMenuItem(
                        value: k,
                        child: Text(_kindLabels[k] ?? k.name),
                      ),
                  ],
                  onChanged: (v) => set(() => kind = v ?? kind),
                ),
                TextField(
                  onChanged: (value) => amount = value,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'المبلغ (د.ع)'),
                ),
                TextField(
                  onChanged: (value) => note = value,
                  decoration: const InputDecoration(labelText: 'ملاحظة'),
                ),
              ]),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('إلغاء'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text('حفظ'),
                ),
              ],
            ),
          ),
        ),
      );
      if (ok != true || !mounted) return;
      final id = FinanceIds.next();
      final date = BaghdadTime.nowWall().toIso8601String().split('T').first;
      await saveConfirmedFinanceOperation(
        context,
        () => AppState.i.addOwnerEntry(
          kind: kind.name,
          amount: _v(amount) ?? double.nan,
          date: date,
          note: note,
          opId: id,
        ),
      );
    } finally {
      _adding = false;
    }
  }

  Future<void> _void(Map<String, dynamic> e) async {
    final reason = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: const Text('إلغاء الحركة'),
          content: TextField(
              controller: reason,
              decoration: const InputDecoration(labelText: 'سبب الإلغاء (إلزامي)')),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('رجوع')),
            FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('تأكيد الإلغاء')),
          ],
        ),
      ),
    );
    if (ok == true && reason.text.trim().isNotEmpty) {
      await AppState.i.voidOwnerEntry('${e['id']}', reason.text);
    }
  }

  Future<void> _settle(Map<String, dynamic> c) async {
    final amount = (c['credit'] as num).toDouble();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: const Text('تأكيد التسوية'),
          content: Text(
              'سيُضاف استحقاق ${_m(amount)} على «${c['name']}» لأن قبضه سُجّل بلا استحقاق، فيصير رصيده صفراً. '
              'لا تؤكد إلا إذا كان القبض حقيقياً لتجديد/تفعيل فعلي. لا يمكن التراجع إلا بإلغاء الحركة يدوياً.'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('لا تعدّل')),
            FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('نعم، سجّل الاستحقاق')),
          ],
        ),
      ),
    );
    if (ok == true) {
      await AppState.i.settleCreditCustomer('${c['id']}', amount);
    }
  }

  Future<void> _applyCorrection() async {
    final plan = AppState.i.auditCorrectionPlan();
    if (!mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: const Text('تصحيح تدقيق (مرة واحدة)'),
          content: Text(plan.ok
              ? 'سيُؤخذ نسخة احتياطية أولاً ثم: استحقاق 35,000 لحامد وفاضل عبد حسن (بلا قبض جديد)، وإعادة تصنيف إسقاط فليحة 10,000 إلى قبض فعلي (دينها 35,000 يبقى). لا خصم من المنظومة.\n\n'
                  '${[
                    for (final id in plan.before.keys)
                      '$id: ${plan.before[id]} ← ${plan.after[id]}',
                  ].join('\n')}'
              : 'لا يمكن التنفيذ: ${plan.conflicts.join(' | ')}'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('إلغاء')),
            if (plan.ok)
              FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text('نفّذ مرة واحدة')),
          ],
        ),
      ),
    );
    if (ok != true) return;
    try {
      await AppState.i.applyAuditCorrections(confirmed: plan);
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('تم التصحيح')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('$e'.replaceFirst('Bad state: ', ''))));
      }
    }
  }

  List<Widget> _compareBalance(
    String account,
    bool hasOpening,
    double expected,
    TextEditingController controller,
  ) {
    final actual = _v(controller.text);
    return [
      ListTile(
        title: Text('$account المتوقع'),
        trailing: Text(hasOpening ? _m(expected) : 'الافتتاحي غير مسجّل'),
      ),
      TextField(
        controller: controller,
        keyboardType: TextInputType.number,
        onChanged: (_) => setState(() {}),
        decoration: InputDecoration(labelText: '$account الفعلي'),
      ),
      if (actual != null && hasOpening)
        ListTile(
          title: const Text('الفرق (فعلي − متوقع)'),
          trailing: Text(_m(actual - expected),
              style: const TextStyle(fontWeight: FontWeight.w800)),
        ),
    ];
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: AppState.i,
        builder: (context, _) {
          final st = AppState.i;
          final s = st.ownerSummary;
          final flow = st.finance.summarize(FinRange.all);
          final expCash = s.expectedCash(flow.cashBoxFlow);
          final expCard = s.expectedCard(flow.fundingFrom(FinanceAccount.card));
          final expZain = s.expectedZainCash(
              flow.fundingFrom(FinanceAccount.zainCash));
          final expWallet = s.expectedWallet(
              funding: flow.portalFunding, consumption: flow.activationCosts);
          final cashOpening = s.recordedOpenings.contains(OwnerKind.openingCash);
          final cardOpening = s.recordedOpenings.contains(OwnerKind.openingCard);
          final zainOpening = s.recordedOpenings.contains(OwnerKind.openingZainCash);
          final walletOpening = s.recordedOpenings.contains(OwnerKind.openingWallet);
          final observedWallet = st.balance;
          final entries = st.ownerEntries.reversed.toList();
          final credits = st.creditCustomers();
          return Directionality(
            textDirection: TextDirection.rtl,
            child: Scaffold(
              appBar: AppBar(title: const Text('دفتر المالك والصندوق')),
              floatingActionButton: FloatingActionButton.extended(
                  onPressed: _add,
                  icon: const Icon(Icons.add),
                  label: const Text('حركة')),
              body: ListView(padding: const EdgeInsets.all(14), children: [
                const Text(
                    'تبدأ المطابقة بالافتتاحيات وتشمل الحركات المسجّلة في كل الدورات.',
                    style: TextStyle(fontSize: 12)),
                const SizedBox(height: 8),
                ListTile(title: const Text('رأس مال داخل'), trailing: Text(_m(s.capitalIn))),
                ListTile(title: const Text('رأس مال مُسترد'), trailing: Text(_m(s.capitalOut))),
                ListTile(
                    title: const Text('رأس المال المتبقي للمالك'),
                    trailing: Text(_m(s.capitalOutstanding))),
                ListTile(title: const Text('المسحوبات'), trailing: Text(_m(s.withdrawals))),
                const Divider(),
                const Text('مطابقة الأرصدة',
                    style: TextStyle(fontWeight: FontWeight.w800)),
                ..._compareBalance('النقد', cashOpening, expCash, _cash),
                ..._compareBalance('الماستر', cardOpening, expCard, _card),
                ..._compareBalance('زين كاش', zainOpening, expZain, _zainCash),
                const Divider(),
                ListTile(
                    title: const Text('تعبئة رصيد البوابة'),
                    trailing: Text(_m(flow.portalFunding))),
                ListTile(
                    title: const Text('تكلفة استهلاك البوابة المسجّلة'),
                    trailing: Text(_m(flow.activationCosts))),
                ListTile(
                    title: const Text('رصيد البوابة المتوقع من الحركات المسجّلة'),
                    trailing: Text(walletOpening ? _m(expWallet) : 'الافتتاحي غير مسجّل')),
                if (observedWallet != null && observedWallet.isFinite) ...[
                  ListTile(
                      title: const Text('رصيد البوابة المقروء'),
                      trailing: Text(_m(observedWallet))),
                  if (walletOpening)
                    ListTile(
                        title: const Text('الفرق (مقروء − متوقع)'),
                        trailing: Text(_m(observedWallet - expWallet))),
                ],
                const Divider(),
                if (AppState.i.auditCorrectionPlan().ok)
                  ListTile(
                    leading: const Icon(Icons.rule_folder_outlined),
                    title: const Text('تصحيح تدقيق جاهز (حامد، فاضل، فليحة)'),
                    trailing: TextButton(
                        onPressed: _applyCorrection, child: const Text('مراجعة وتنفيذ')),
                  ),
                Text('أرصدة دائنة للمراجعة (${credits.length})',
                    style: const TextStyle(fontWeight: FontWeight.w800)),
                if (credits.isEmpty) const Text('لا توجد.'),
                for (final c in credits)
                  ListTile(
                    dense: true,
                    title: Text('${c['name']}'),
                    subtitle: Text('قبض بلا استحقاق: ${_m(c['credit'] as num)}'),
                    trailing: TextButton(
                        onPressed: () => _settle(c), child: const Text('تسوية مقترحة')),
                  ),
                const Divider(),
                const Text('سجل الحركات', style: TextStyle(fontWeight: FontWeight.w800)),
                if (entries.isEmpty) const Text('لا حركات بعد.'),
                for (final e in entries)
                  ListTile(
                    dense: true,
                    title: Text(
                        '${_kindLabels[ownerKindOf(e['kind'])] ?? e['kind']} — ${_entryAmount(e['amount'])}',
                        style: TextStyle(
                            decoration: e['voided'] == true
                                ? TextDecoration.lineThrough
                                : null)),
                    subtitle: Text(
                        '${e['date']} ${e['note'] ?? ''}${e['voided'] == true ? ' · ملغاة: ${e['voidReason']}' : ''}'),
                    trailing: e['voided'] == true
                        ? null
                        : IconButton(
                            icon: const Icon(Icons.block), onPressed: () => _void(e)),
                  ),
                const SizedBox(height: 80),
              ]),
            ),
          );
        },
      );
}
