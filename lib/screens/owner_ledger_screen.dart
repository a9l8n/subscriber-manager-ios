import 'package:flutter/material.dart';
import 'package:intl/intl.dart' hide TextDirection;

import '../services/app_state.dart';
import '../services/finance/owner_reconciliation.dart';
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
  OwnerKind.rebateShare: 'تخصيص حصة المالك من الراجع',
  OwnerKind.settlement: 'تسوية من النقد',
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
  const OwnerLedgerScreen({super.key, this.state});
  final AppState? state;
  @override
  State<OwnerLedgerScreen> createState() => _OwnerLedgerScreenState();
}

class _OwnerLedgerScreenState extends State<OwnerLedgerScreen> {
  AppState get _state => widget.state ?? AppState.i;
  final fields = {for (final a in BoxAccount.values) a: TextEditingController()};
  bool _adding = false, _saving = false, _dirty = false;

  double? _v(String text) => parseReconciliationAmount(text);
  String _format(num value) => NumberFormat('#,##0.###', 'en').format(value);

  @override
  void initState() {
    super.initState();
    final stored = _state.ownerMatches.firstOrNull;
    for (final e in readBoxAmounts(stored?['actual']).entries) {
      fields[e.key]!.text = _format(e.value);
    }
  }

  @override
  void dispose() {
    for (final field in fields.values) {
      field.dispose();
    }
    super.dispose();
  }

  Map<BoxAccount, double> _amounts(Map<BoxAccount, String> values) => {
    for (final e in values.entries)
      if (e.value.trim().isNotEmpty)
        e.key: _v(e.value) ?? (throw StateError('تحقق من رصيد ${e.key.label}')),
  };

  void _toast(String text) => ScaffoldMessenger.of(context)
      .showSnackBar(SnackBar(content: Text(text)));

  Future<void> _save() async {
    if (_saving) return;
    setState(() => _saving = true);
    FocusManager.instance.primaryFocus?.unfocus();
    try {
      final amounts = _amounts(fields.map((a, c) => MapEntry(a, c.text)));
      await _state.saveOwnerMatch(FinanceIds.next(), amounts);
      if (!mounted) return;
      for (final e in amounts.entries) {
        fields[e.key]!.text = _format(e.value);
      }
      setState(() => _dirty = false);
      _toast('تم حفظ الأرصدة والمطابقة');
    } catch (e) {
      if (mounted) _toast(e is StateError ? e.message : 'تعذّر الحفظ. أعد المحاولة.');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _opening() async {
    final st = _state;
    final saved = st.settings[ownerOpeningKey];
    final original = readBoxAmounts(saved is Map ? saved['amounts'] : null);
    final values = original.map((k, v) => MapEntry(k, _format(v)));
    final today = BaghdadTime.nowWall();
    var day = saved is Map ? DateTime.tryParse('${saved['date']}') ?? today : today;
    final confirmed = await showDialog<Map<BoxAccount, double>>(
      context: context, builder: (context) => StatefulBuilder(builder: (ctx, update) =>
        AlertDialog(
          title: const Text('إعداد الأرصدة الافتتاحية'),
          scrollable: true,
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            const Text('أدخل الأرصدة في بداية اليوم المحدد قبل حركاته. اترك الرصيد المجهول فارغاً.'),
            TextButton(onPressed: () async {
              final picked = await showDatePicker(context: ctx, initialDate: day,
                  firstDate: DateTime(1970), lastDate: today);
              if (picked != null && ctx.mounted) update(() => day = picked);
            }, child: Text('تاريخ البداية ${BaghdadTime.dayKey(day)}')),
            for (final a in BoxAccount.values) TextFormField(
              initialValue: values[a], keyboardType: TextInputType.number,
              textInputAction: TextInputAction.next,
              decoration: InputDecoration(labelText: a.label),
              onChanged: (v) => values[a] = v,
            ),
          ]),
          actions: [FilledButton(onPressed: () {
            try {
              final amounts = _amounts(values);
              if (amounts.isEmpty) throw StateError('أدخل افتتاحياً واحداً على الأقل');
              Navigator.pop(ctx, amounts);
            } on StateError catch (e) {
              if (mounted) _toast(e.message);
            }
          }, child: const Text('تأكيد الافتتاحيات'))],
        )));
    if (confirmed == null || !mounted) return;
    try {
      await st.saveOwnerOpening(day, confirmed);
      if (mounted) {
        setState(() {});
        _toast('تم حفظ الافتتاحيات');
      }
    } catch (_) {
      if (mounted) _toast('تعذّر حفظ الافتتاحيات');
    }
  }

  Future<void> _add() async {
    if (_adding) return;
    _adding = true;
    try {
      var kind = OwnerKind.capitalIn.name;
      var account = FinanceAccount.cash;
      var date = BaghdadTime.nowWall();
      String? validation;
      var amount = '';
      var note = '';
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => Directionality(
          textDirection: TextDirection.rtl,
          child: StatefulBuilder(
            builder: (ctx, set) => AlertDialog(
              title: const Text('حركة جديدة بدفتر المالك'),
              scrollable: true,
              content: Column(mainAxisSize: MainAxisSize.min, children: [
                DropdownButton<String>(
                  isExpanded: true,
                  value: kind,
                  items: [
                    for (final k in OwnerKind.values.where((k) => !OwnerLedger.openingKinds.contains(k)))
                      DropdownMenuItem(
                        value: k.name,
                        child: Text(_kindLabels[k] ?? k.name),
                      ),
                    const DropdownMenuItem(value: 'funding', child: Text('تعبئة رصيد البوابة')),
                    const DropdownMenuItem(value: 'rebate', child: Text('راجع الشركة المستلم')),
                  ],
                  onChanged: (v) => set(() => kind = v ?? kind),
                ),
                TextButton(onPressed: () async {
                  final picked = await showDatePicker(context: ctx, initialDate: date,
                      firstDate: DateTime(1970), lastDate: BaghdadTime.nowWall());
                  if (picked != null && ctx.mounted) set(() => date = picked);
                }, child: Text(BaghdadTime.dayKey(date))),
                if (kind == 'funding' || kind == 'rebate')
                  Row(children: [
                    Expanded(child: Text(kind == 'funding' ? 'مصدر التعبئة' : 'وجهة القبض')),
                    DropdownButton<FinanceAccount>(value: account,
                      items: [for (final a in FinanceAccount.values)
                        DropdownMenuItem(value: a, child: Text(a.label))],
                      onChanged: (v) => set(() => account = v ?? account)),
                  ]),
                if (validation != null) Text(validation!),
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
                  onPressed: () {
                    if ((_v(amount) ?? 0) <= 0 ||
                        (['settlement', 'rebateShare'].contains(kind) && note.trim().isEmpty)) {
                      set(() => validation = 'أدخل مبلغاً موجباً ووثّق التسوية أو التخصيص بملاحظة.');
                      return;
                    }
                    Navigator.pop(ctx, true);
                  },
                  child: const Text('حفظ'),
                ),
              ],
            ),
          ),
        ),
      );
      if (ok != true || !mounted) return;
      final id = FinanceIds.next();
      final st = _state;
      final value = _v(amount)!;
      await saveConfirmedFinanceOperation(context, () => switch (kind) {
        'funding' => st.addExpense(category: portalFundingCategory, amount: value,
            fundingAccount: account, recordedDay: date, opId: id, note: note),
        'rebate' => st.addRebate(amount: value, forMonth: BaghdadTime.monthKey(date),
            recordedDay: date, account: account, opId: id, note: note),
        _ => st.addOwnerEntry(kind: kind, amount: value,
            date: BaghdadTime.dayKey(date), note: note, opId: id),
      });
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
      await _state.voidOwnerEntry('${e['id']}', reason.text);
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
      await _state.settleCreditCustomer('${c['id']}', amount);
    }
  }

  Future<void> _applyCorrection() async {
    final plan = _state.auditCorrectionPlan();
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
      await _state.applyAuditCorrections(confirmed: plan);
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

  Widget _line(String label, String value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 3),
    child: Row(children: [Expanded(child: Text(label)), Text(value)]),
  );

  Widget _section(String title, List<Widget> children) => Card(child: Padding(
    padding: const EdgeInsets.all(12),
    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text(title, style: const TextStyle(fontWeight: FontWeight.bold)),
      ...children,
    ]),
  ));

  String _time(Object? raw) {
    final at = BaghdadTime.parse(raw);
    return at == null ? '—' : DateFormat('yyyy-MM-dd HH:mm', 'en').format(at);
  }

  Future<void> _confirmExit() async {
    if (_saving || !_dirty) return;
    final leave = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: const Text('تعديلات غير محفوظة'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('متابعة التحرير')),
        TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('خروج دون حفظ')),
      ],
    ));
    if (leave == true && mounted) {
      setState(() => _dirty = false);
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _state, builder: (context, _) {
      final st = _state;
      final s = st.ownerSummary;
      final expected = st.ownerExpectedBalances;
      final history = st.ownerMatches;
      final last = history.firstOrNull;
      final actual = readBoxAmounts(last?['actual']);
      final liquidAccounts = BoxAccount.values.where((a) => a != BoxAccount.portal);
      final liquid = liquidAccounts.every(actual.containsKey)
          ? liquidAccounts.fold<double>(0, (sum, a) => sum + actual[a]!) : null;
      final portal = actual[BoxAccount.portal];
      final archived = <String, double>{};
      for (final period in st.closedPeriods) {
        if (period['legacy'] == true || period['isTest'] == true) continue;
        final rows = period['debtors'];
        if (rows is! List) continue;
        for (final row in rows.whereType<Map>()) {
          final id = '${row['id'] ?? ''}';
          if (id.isEmpty) continue;
          final amount = st.archiveAllowed(period, id);
          if (amount > (archived[id] ?? 0)) archived[id] = amount;
        }
      }
      final old = archived.values.fold<double>(0, (a, b) => a + b).clamp(0, st.totalDebt);
      final assets = liquid == null || portal == null ? null : liquid + portal + st.totalDebt;
      String money(num? n) => n == null ? 'غير مكتمل' : _m(n);
      return Directionality(textDirection: TextDirection.rtl, child: PopScope(
        canPop: !_dirty && !_saving,
        onPopInvokedWithResult: (popped, _) { if (!popped) _confirmExit(); },
        child: Scaffold(
          appBar: AppBar(title: const Text('MILANO Smart Finance')),
          body: ListView(
            padding: const EdgeInsets.all(8),
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            children: [
              _section('ملخص حساب المالك', [
                _line('رأس المال الداخل', _m(s.capitalIn)),
                _line('رأس المال المسترد', _m(s.capitalOut)),
                _line('رأس المال المتبقي', _m(s.capitalOutstanding)),
                _line('حصة المالك المسجّلة من الراجع', _m(s.rebateShare)),
                _line('المسحوبات والتسويات', _m(s.withdrawals + s.settlements)),
                _line('إجمالي المستحقات المسجّلة', _m(s.totalDue)),
              ]),
              Wrap(spacing: 8, children: [
                OutlinedButton(onPressed: _opening, child: const Text('إعداد الأرصدة الافتتاحية')),
                OutlinedButton.icon(onPressed: _add, icon: const Icon(Icons.add), label: const Text('إضافة حركة')),
              ]),
              _section('مطابقة الأرصدة', [
                Text(st.settings[ownerOpeningKey] == null
                  ? 'حدّد تاريخ البداية والافتتاحيات لحساب المتوقع. يمكنك حفظ الفعلي الآن.'
                  : 'تُحتسب الحركات من تاريخ البداية. قد يتعذر الحساب إذا كان مصدر حركة مجهولاً.'),
              ]),
              for (final a in BoxAccount.values) _balanceCard(context, a, expected[a], last),
              _section('ملخص الموجودات من آخر حفظ', [
                _line('النقد والأرصدة الإلكترونية', money(liquid)),
                _line('رصيد البوابة', money(portal)),
                _line('الديون الحالية', _m(st.totalDebt - old)),
                _line('الديون القديمة المستحقة', _m(old)),
                _line('إجمالي الموجودات', money(assets)),
                _line('مستحقات المالك المسجّلة', _m(s.totalDue)),
                _line('الموجودات ناقص المستحقات', money(assets == null ? null : assets - s.totalDue)),
                const Text('الفرق للمراجعة ويتأثر ببقية الالتزامات والأرباح.'),
              ]),
              ExpansionTile(title: Text('سجل المطابقات (${history.length})'), children: [
                for (final row in history) ExpansionTile(title: Text(_time(row['at'])), children: [
                  for (final a in BoxAccount.values)
                    _line(a.label, '${money(readBoxAmounts(row['actual'])[a])} / المتوقع ${money((row['expected'] as Map?)?[a.name] as num?)}'),
                ]),
              ]),
              ExpansionTile(title: const Text('سجل الحركات'), children: [
                for (final e in st.ownerEntries.reversed) ListTile(dense: true,
                  title: Text('${_kindLabels[ownerKindOf(e['kind'])] ?? e['kind']} — ${e['amount']}'),
                  subtitle: Text('${e['date']} ${e['note'] ?? ''}${e['voided'] == true ? ' · ملغاة' : ''}'),
                  trailing: e['voided'] == true ? null : IconButton(icon: const Icon(Icons.block), onPressed: () => _void(e))),
              ]),
              ExpansionTile(title: const Text('مراجعة الأرصدة الدائنة'), children: [
                if (st.auditCorrectionPlan().ok)
                  TextButton(onPressed: _applyCorrection, child: const Text('مراجعة تصحيح التدقيق')),
                for (final c in st.creditCustomers())
                  ListTile(title: Text('${c['name']}'), trailing: TextButton(
                    onPressed: () => _settle(c), child: const Text('تسوية مقترحة'))),
              ]),
            ],
          ),
          bottomNavigationBar: Padding(
            padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
            child: SafeArea(minimum: const EdgeInsets.fromLTRB(12, 4, 12, 8),
              child: Row(children: [
                if (MediaQuery.viewInsetsOf(context).bottom > 0)
                  TextButton(onPressed: () => FocusManager.instance.primaryFocus?.unfocus(), child: const Text('تم')),
                Expanded(child: FilledButton(onPressed: _saving ? null : _save,
                  child: Text(_saving ? 'جارٍ الحفظ…' : 'حفظ ومطابقة الأرصدة'))),
              ]),
            ),
          ),
        ),
      ));
    });

  Widget _balanceCard(BuildContext context, BoxAccount account,
      double? expected, Map<String, dynamic>? last) {
    final field = fields[account]!;
    final edited = _v(field.text);
    final diff = edited == null || expected == null ? null : edited - expected;
    final colors = Theme.of(context).colorScheme;
    final (status, color) = switch (diff) {
      null => ('المطابقة غير مكتملة', colors.onSurfaceVariant),
      0 => ('مطابق', Colors.green),
      < 0 => ('نقص', colors.error),
      _ => ('زيادة', Colors.orange),
    };
    return _section(account.label, [
      _line('المتوقع', expected == null ? 'غير متاح' : _m(expected)),
      TextField(controller: field, enabled: !_saving,
        decoration: const InputDecoration(labelText: 'الرصيد الفعلي', isDense: true),
        keyboardType: TextInputType.number,
        textInputAction: account == BoxAccount.portal ? TextInputAction.done : TextInputAction.next,
        onTapOutside: (_) => FocusManager.instance.primaryFocus?.unfocus(),
        onChanged: (_) => setState(() => _dirty = true)),
      Text(diff == null ? status : '$status · ${_m(diff)}', style: TextStyle(color: color)),
      Text(readBoxAmounts(last?['actual']).containsKey(account)
        ? 'آخر حفظ ${_time(last?['at'])} · بغداد' : 'لا مطابقة محفوظة',
        style: Theme.of(context).textTheme.bodySmall),
    ]);
  }
}
