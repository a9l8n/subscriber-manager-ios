import 'package:flutter/material.dart';
import 'package:intl/intl.dart' hide TextDirection;

import '../services/app_state.dart';
import '../services/finance/finance_time.dart';
import '../services/finance/owner_ledger.dart';

String _m(num v) => '${NumberFormat('#,###', 'en').format(v)} د.ع';

const _kindLabels = <OwnerKind, String>{
  OwnerKind.openingCash: 'رصيد افتتاحي — نقد',
  OwnerKind.openingCard: 'رصيد افتتاحي — ماستر',
  OwnerKind.openingWallet: 'رصيد افتتاحي — منظومة',
  OwnerKind.capitalIn: 'رأس مال داخل',
  OwnerKind.capitalOut: 'رأس مال مُسترد',
  OwnerKind.withdrawal: 'مسحوب للمالك',
  OwnerKind.cashToCard: 'تحويل نقد ← ماستر',
  OwnerKind.cardToCash: 'تحويل ماستر ← نقد',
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

  double _v(TextEditingController c) =>
      double.tryParse(c.text.replaceAll(',', '').trim()) ?? 0;

  Future<void> _add() async {
    var kind = OwnerKind.capitalIn;
    final amount = TextEditingController();
    final note = TextEditingController();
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
                    DropdownMenuItem(value: k, child: Text(_kindLabels[k]!))
                ],
                onChanged: (v) => set(() => kind = v ?? kind),
              ),
              TextField(
                  controller: amount,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'المبلغ (د.ع)')),
              TextField(
                  controller: note,
                  decoration: const InputDecoration(labelText: 'ملاحظة')),
            ]),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('إلغاء')),
              FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text('حفظ')),
            ],
          ),
        ),
      ),
    );
    if (ok != true) return;
    final a = double.tryParse(amount.text.replaceAll(',', '').trim()) ?? 0;
    try {
      await AppState.i.addOwnerEntry(
        kind: kind.name,
        amount: a,
        date: BaghdadTime.nowWall().toIso8601String().split('T').first,
        note: note.text,
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('$e'.replaceFirst('Bad state: ', ''))));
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

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: AppState.i,
        builder: (context, _) {
          final st = AppState.i;
          final s = st.ownerSummary;
          final net = st.finance.summarize(FinRange.cycle()).netCashFlow;
          final expCash = s.expectedCash(net);
          final expCard = s.expectedCard();
          final hasCash = _cash.text.trim().isNotEmpty;
          final hasCard = _card.text.trim().isNotEmpty;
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
                    'لا توجد أرصدة افتتاحية افتراضية: أدخلها أنت بتاريخها. أي رقم غير مُدخل يُحسب صفراً.',
                    style: TextStyle(fontSize: 12)),
                const SizedBox(height: 8),
                ListTile(title: const Text('رأس مال داخل'), trailing: Text(_m(s.capitalIn))),
                ListTile(title: const Text('رأس مال مُسترد'), trailing: Text(_m(s.capitalOut))),
                ListTile(
                    title: const Text('رأس المال المتبقي للمالك'),
                    trailing: Text(_m(s.capitalOutstanding))),
                ListTile(title: const Text('المسحوبات'), trailing: Text(_m(s.withdrawals))),
                ListTile(
                    title: const Text('رصيد افتتاحي منظومة (مسجّل)'),
                    trailing: Text(_m(s.openingWallet))),
                const Divider(),
                const Text('مطابقة الصندوق',
                    style: TextStyle(fontWeight: FontWeight.w800)),
                ListTile(
                    title: const Text('النقد المتوقع (افتتاحي + صافي التدفق + الدفتر)'),
                    trailing: Text(_m(expCash))),
                TextField(
                    controller: _cash,
                    keyboardType: TextInputType.number,
                    onChanged: (_) => setState(() {}),
                    decoration: const InputDecoration(labelText: 'النقد الفعلي (عددته)')),
                if (hasCash)
                  ListTile(
                      title: const Text('الفرق (فعلي − متوقع)'),
                      trailing: Text(_m(_v(_cash) - expCash),
                          style: const TextStyle(fontWeight: FontWeight.w800))),
                ListTile(
                    title: const Text('الماستر المتوقع (من الدفتر فقط)'),
                    trailing: Text(_m(expCard))),
                TextField(
                    controller: _card,
                    keyboardType: TextInputType.number,
                    onChanged: (_) => setState(() {}),
                    decoration: const InputDecoration(labelText: 'الماستر الفعلي')),
                if (hasCard)
                  ListTile(
                      title: const Text('الفرق (فعلي − متوقع)'),
                      trailing: Text(_m(_v(_card) - expCard),
                          style: const TextStyle(fontWeight: FontWeight.w800))),
                const Divider(),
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
                        '${_kindLabels[ownerKindOf(e['kind'])] ?? e['kind']} — ${_m((e['amount'] as num))}',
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
