import 'package:flutter/material.dart';
import 'package:intl/intl.dart' hide TextDirection;

import '../services/app_state.dart';
import '../services/finance/owner_reconciliation.dart';
import '../services/finance/finance_engine.dart';
import '../services/finance/finance_ids.dart';
import '../services/finance/finance_time.dart';
import '../services/finance/owner_ledger.dart';
import '../core/semantic_colors.dart';
import '../widgets/smart_amount_field.dart';

String _m(num v) => '${NumberFormat('#,###', 'en').format(v)} د.ع';

const _kindLabels = <OwnerKind, String>{
  OwnerKind.openingCash: 'رصيد افتتاحي — نقد',
  OwnerKind.openingCard: 'رصيد افتتاحي — ماستر',
  OwnerKind.openingWallet: 'رصيد افتتاحي — بوابة المشروع الوطني',
  OwnerKind.openingZainCash: 'رصيد افتتاحي — زين كاش',
  OwnerKind.capitalIn: 'إضافة رأس مال من المالك',
  OwnerKind.capitalOut: 'إرجاع رأس مال للمالك',
  OwnerKind.rebateShare: 'تخصيص حصة المالك من الراجع',
  OwnerKind.settlement: 'تسوية من النقد',
  OwnerKind.withdrawal: 'تسليم مبلغ من الأرباح للمالك',
  OwnerKind.cashToElectronic: 'تحويل من النقد إلى الرصيد الإلكتروني',
  OwnerKind.electronicToCash: 'تحويل من الرصيد الإلكتروني إلى النقد',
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
  final fields = {
    for (final a in visibleBoxAccounts) a: SmartAmountController()
  };
  bool _adding = false, _saving = false;
  final _dirty = ValueNotifier(false);
  String? _matchId;

  @override
  void initState() {
    super.initState();
    final stored = _state.ownerMatches.firstOrNull;
    for (final e in readBoxAmounts(stored?['actual']).entries) {
      fields[e.key]?.setDinars(e.value);
    }
  }

  @override
  void dispose() {
    for (final field in fields.values) {
      field.dispose();
    }
    _dirty.dispose();
    super.dispose();
  }

  Map<BoxAccount, double> _amounts(
          Map<BoxAccount, SmartAmountController> values) =>
      {
        for (final e in values.entries)
          if (e.value.text.trim().isNotEmpty)
            e.key:
                e.value.amount ?? (throw StateError('تحقق من ${e.key.label}')),
      };

  void _toast(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  Future<void> _save() async {
    if (_saving) return;
    setState(() => _saving = true);
    FocusManager.instance.primaryFocus?.unfocus();
    try {
      final amounts = _amounts(fields);
      await _state.saveOwnerMatch(_matchId ??= FinanceIds.next(), amounts);
      _matchId = null;
      if (!mounted) return;
      _dirty.value = false;
      _toast('تم حفظ الأرصدة والمطابقة');
    } catch (e) {
      if (mounted)
        _toast(e is StateError ? e.message : 'تعذّر الحفظ. أعد المحاولة.');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _opening() async {
    final st = _state;
    final saved = st.settings[ownerOpeningKey];
    final original = readBoxAmounts(saved is Map ? saved['amounts'] : null);
    final values = {
      for (final account in visibleBoxAccounts)
        account: SmartAmountController(dinars: original[account]),
    };
    final today = BaghdadTime.nowWall();
    var day =
        saved is Map ? DateTime.tryParse('${saved['date']}') ?? today : today;
    final oldTime =
        saved is Map ? '${saved['time'] ?? '00:00'}'.split(':') : ['00', '00'];
    var time = TimeOfDay(
        hour: (int.tryParse(oldTime.first) ?? 0).clamp(0, 23),
        minute:
            (int.tryParse(oldTime.elementAtOrNull(1) ?? '') ?? 0).clamp(0, 59));
    final confirmed = await showSmartAmountDialog<Map<BoxAccount, double>>(
        context: context,
        builder: (context) => StatefulBuilder(
            builder: (ctx, update) => AlertDialog(
                  title: const Text('إعداد الأرصدة الافتتاحية'),
                  scrollable: true,
                  content: Column(mainAxisSize: MainAxisSize.min, children: [
                    const Text(
                        'الرصيد الافتتاحي هو المبلغ الموجود عند بداية الفترة التي تريد مراجعة حساباتها. أدخل الأرصدة قبل حركات اللحظة المحددة. اترك الرصيد المجهول فارغاً.'),
                    Wrap(children: [
                      TextButton(
                          onPressed: () async {
                            final picked = await showDatePicker(
                                context: ctx,
                                initialDate: day,
                                firstDate: DateTime(1970),
                                lastDate: today);
                            if (picked != null && ctx.mounted)
                              update(() => day = picked);
                          },
                          child:
                              Text('تاريخ البداية ${BaghdadTime.dayKey(day)}')),
                      TextButton(
                          onPressed: () async {
                            final picked = await showTimePicker(
                                context: ctx, initialTime: time);
                            if (picked != null && ctx.mounted)
                              update(() => time = picked);
                          },
                          child: Text('${time.format(ctx)} · بغداد')),
                    ]),
                    for (final a in visibleBoxAccounts)
                      SmartAmountField(
                        controller: values[a]!,
                        textInputAction: TextInputAction.next,
                        decoration: InputDecoration(labelText: a.label),
                      ),
                  ]),
                  actions: [
                    FilledButton(
                        onPressed: () {
                          try {
                            final amounts = _amounts(values);
                            if (amounts.isEmpty)
                              throw StateError(
                                  'أدخل افتتاحياً واحداً على الأقل');
                            Navigator.pop(ctx, amounts);
                          } on StateError catch (e) {
                            if (mounted) _toast(e.message);
                          }
                        },
                        child: const Text('تأكيد الافتتاحيات'))
                  ],
                )));
    for (final value in values.values) {
      value.dispose();
    }
    if (confirmed == null || !mounted) return;
    try {
      await st.saveOwnerOpening(
          DateTime.utc(day.year, day.month, day.day, time.hour, time.minute),
          confirmed,
          includeTime: true);
      if (mounted) {
        setState(() {});
        _toast('تم حفظ الافتتاحيات');
      }
    } catch (e) {
      if (mounted)
        _toast(e is StateError ? e.message : 'تعذّر حفظ الافتتاحيات');
    }
  }

  Future<void> _add() async {
    if (_adding) return;
    _adding = true;
    final amount = SmartAmountController(minimum: 1);
    final note = TextEditingController();
    final amountFocus = FocusNode();
    final noteFocus = FocusNode();
    final form = GlobalKey<FormState>();
    final id = FinanceIds.next();
    const kinds = {
      'capitalIn': 'يضيف تمويلاً للصندوق ويزيد رأس المال المستحق.',
      'capitalOut': 'يخفض الصندوق ورأس المال المتبقي.',
      'withdrawal': 'يخفض الصندوق والأرباح المتبقية للمالك.',
      'rebateShare':
          'يثبت حق المالك من الراجع دون حركة نقدية. راجع التخصيصات السابقة قبل الحفظ.',
      'transfer': 'ينقل المبلغ بين النقد والرصيد الإلكتروني.',
      'funding':
          'ينقل المبلغ إلى البوابة. تظهر تكلفة التفعيل عند استهلاك الرصيد.',
      'rebate': 'يثبت فقط المبلغ الذي تم استلامه من الشركة.',
      'settlement': 'يخفض الصندوق والمستحقات بموجب توثيق التسوية.',
    };
    try {
      var kind = OwnerKind.capitalIn.name;
      FinanceAccount? account;
      var date = BaghdadTime.nowWall();
      var saving = false;
      String? error;
      String? amountError;
      var time = TimeOfDay.fromDateTime(date);
      await showSmartAmountDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => StatefulBuilder(builder: (ctx, update) {
          final documented = kind == 'settlement' || kind == 'rebateShare';
          final selectAccount =
              ['transfer', 'funding', 'rebate'].contains(kind);
          return PopScope(
              canPop: !saving,
              child: AlertDialog(
                title: const Text('إضافة حركة مالية'),
                scrollable: true,
                content: Form(
                    key: form,
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      DropdownButton<String>(
                          isExpanded: true,
                          value: kind,
                          items: [
                            for (final k in kinds.keys)
                              DropdownMenuItem(
                                  value: k,
                                  child: Text(switch (k) {
                                    'funding' => 'تعبئة رصيد بوابة FTTH',
                                    'rebate' => 'استلام راجع الشركة',
                                    'transfer' => 'تحويل بين الحسابات',
                                    _ => _kindLabels[ownerKindOf(k)]!,
                                  })),
                          ],
                          onChanged: saving
                              ? null
                              : (v) => update(() {
                                    kind = v!;
                                    account = null;
                                  })),
                      Text(kinds[kind]!),
                      TextButton(
                          onPressed: saving
                              ? null
                              : () async {
                                  final picked = await showDatePicker(
                                      context: ctx,
                                      initialDate: date,
                                      firstDate: DateTime(1970),
                                      lastDate: BaghdadTime.nowWall());
                                  if (picked != null && ctx.mounted)
                                    update(() => date = picked);
                                },
                          child: Text(BaghdadTime.dayKey(date))),
                      TextButton(
                          onPressed: saving
                              ? null
                              : () async {
                                  final picked = await showTimePicker(
                                      context: ctx, initialTime: time);
                                  if (picked != null && ctx.mounted)
                                    update(() => time = picked);
                                },
                          child: Text('${time.format(ctx)} · بغداد')),
                      if (selectAccount)
                        Row(children: [
                          Expanded(
                              child: Text(kind == 'rebate'
                                  ? 'وجهة القبض'
                                  : 'المصدر (إلزامي)')),
                          DropdownButton<FinanceAccount>(
                              value: account,
                              items: [
                                for (final a in [
                                  FinanceAccount.cash,
                                  FinanceAccount.electronic
                                ])
                                  DropdownMenuItem(
                                      value: a, child: Text(a.label))
                              ],
                              onChanged: saving
                                  ? null
                                  : (v) => update(() => account = v!)),
                        ]),
                      if (kind == 'funding' ||
                          (kind == 'transfer' && account != null))
                        Text(
                            'الوجهة: ${kind == 'funding' ? BoxAccount.portal.label : (account == FinanceAccount.cash ? FinanceAccount.electronic.label : FinanceAccount.cash.label)}'),
                      SmartAmountField(
                          controller: amount,
                          focusNode: amountFocus,
                          enabled: !saving,
                          onChanged: (_) {
                            if (amountError != null)
                              update(() => amountError = null);
                          },
                          decoration: InputDecoration(
                              labelText: 'المبلغ (إلزامي)',
                              errorText: amountError)),
                      TextFormField(
                          controller: note,
                          focusNode: noteFocus,
                          enabled: !saving,
                          validator: (v) =>
                              documented && (v ?? '').trim().isEmpty
                                  ? 'أدخل سبب الحركة ومرجعها'
                                  : null,
                          decoration: InputDecoration(
                              labelText: documented
                                  ? 'الملاحظة (إلزامية)'
                                  : 'ملاحظة (اختيارية)')),
                      if (error != null)
                        Text(error!,
                            style: TextStyle(
                                color: Theme.of(ctx).colorScheme.error)),
                    ])),
                actions: [
                  TextButton(
                      onPressed: saving ? null : () => Navigator.pop(ctx),
                      child: const Text('إلغاء')),
                  FilledButton(
                      onPressed: saving
                          ? null
                          : () async {
                              final value = amount.amount;
                              final validNote = form.currentState!.validate();
                              if (value == null) {
                                update(() => amountError =
                                    'أدخل مبلغاً صحيحاً أكبر من صفر');
                                amountFocus.requestFocus();
                                return;
                              }
                              if (selectAccount && account == null) {
                                update(() => error = 'حدد حساب الحركة لحفظها');
                                return;
                              }
                              if (!validNote) {
                                noteFocus.requestFocus();
                                return;
                              }
                              final movement = DateTime.utc(date.year,
                                  date.month, date.day, time.hour, time.minute);
                              if (movement.isAfter(BaghdadTime.nowWall())) {
                                update(() => error =
                                    'وقت الحركة يجب أن يكون الآن أو أقدم');
                                return;
                              }
                              update(() {
                                saving = true;
                                error = null;
                              });
                              FocusManager.instance.primaryFocus?.unfocus();
                              try {
                                final st = _state;
                                await switch (kind) {
                                  'funding' => st.addExpense(
                                      category: portalFundingCategory,
                                      amount: value,
                                      fundingAccount: account!,
                                      recordedWall: movement,
                                      opId: id,
                                      note: note.text),
                                  'rebate' => st.addRebate(
                                      amount: value,
                                      forMonth: BaghdadTime.monthKey(date),
                                      recordedWall: movement,
                                      account: account,
                                      opId: id,
                                      note: note.text),
                                  _ => st.addOwnerEntry(
                                      kind: kind == 'transfer'
                                          ? (account == FinanceAccount.cash
                                              ? OwnerKind.cashToElectronic.name
                                              : OwnerKind.electronicToCash.name)
                                          : kind,
                                      amount: value,
                                      date: BaghdadTime.dayKey(date),
                                      recordedWall: movement,
                                      note: note.text,
                                      opId: id),
                                };
                                if (ctx.mounted) Navigator.pop(ctx);
                                if (mounted) _toast('تم حفظ الحركة');
                              } catch (e) {
                                if (ctx.mounted)
                                  update(() {
                                    saving = false;
                                    error = e is StateError
                                        ? e.message
                                        : 'تعذّر حفظ الحركة. أعد المحاولة.';
                                  });
                              }
                            },
                      child: saving
                          ? const SizedBox.square(
                              dimension: 18,
                              child: CircularProgressIndicator(strokeWidth: 2))
                          : const Text('حفظ')),
                ],
              ));
        }),
      );
    } finally {
      _adding = false;
      amount.dispose();
      note.dispose();
      amountFocus.dispose();
      noteFocus.dispose();
    }
  }

  Future<void> _void(Map<String, dynamic> e) async {
    final reason = TextEditingController();
    final ok = await showSmartAmountDialog<bool>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: const Text('إلغاء الحركة'),
          content: TextField(
              controller: reason,
              decoration:
                  const InputDecoration(labelText: 'سبب الإلغاء (إلزامي)')),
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

  Widget _section(String title, List<Widget> children) => Card(
          child: Padding(
        padding: const EdgeInsets.all(12),
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(title, style: const TextStyle(fontWeight: FontWeight.bold)),
          ...children,
        ]),
      ));

  String _time(Object? raw) {
    final at = BaghdadTime.parse(raw);
    return at == null ? '—' : DateFormat('yyyy-MM-dd HH:mm', 'en').format(at);
  }

  Future<void> _confirmExit() async {
    if (_saving || !_dirty.value) return;
    final leave = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
              title: const Text('تعديلات غير محفوظة'),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(ctx, false),
                    child: const Text('متابعة التحرير')),
                TextButton(
                    onPressed: () => Navigator.pop(ctx, true),
                    child: const Text('خروج دون حفظ')),
              ],
            ));
    if (leave == true && mounted) {
      _dirty.value = false;
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
      listenable: _state,
      builder: (context, _) {
        final st = _state;
        final s = st.ownerSummary;
        final expected = st.ownerExpectedBalances;
        final history = st.ownerMatches;
        final last = history.firstOrNull;
        final actual = readBoxAmounts(last?['actual']);
        final liquid = confirmedLiquidAssets(actual);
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
        final old = archived.values
            .fold<double>(0, (a, b) => a + b)
            .clamp(0, st.totalDebt);
        final assets = confirmedAssets(actual, st.totalDebt);
        final knownAssets = assets == null
            ? assetsBeforeElectronicBalance(actual, st.totalDebt)
            : null;
        String money(num? n) => n == null ? 'غير مكتمل' : _m(n);
        return Directionality(
            textDirection: TextDirection.rtl,
            child: ValueListenableBuilder<bool>(
              valueListenable: _dirty,
              builder: (context, dirty, child) => PopScope(
                canPop: !dirty && !_saving,
                onPopInvokedWithResult: (popped, _) {
                  if (!popped) _confirmExit();
                },
                child: child!,
              ),
              child: Scaffold(
                appBar: AppBar(title: const Text('MILANO Smart Finance')),
                body: ListView(
                  key: const PageStorageKey('owner-finance'),
                  padding: const EdgeInsets.all(8),
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  children: [
                    Wrap(spacing: 8, children: [
                      OutlinedButton(
                          onPressed: _opening,
                          child: const Text('إعداد الأرصدة الافتتاحية')),
                      OutlinedButton.icon(
                          onPressed: _add,
                          icon: const Icon(Icons.add),
                          label: const Text('إضافة حركة')),
                    ]),
                    _section('الأموال والموجودات من آخر حفظ', [
                      _line(BoxAccount.cash.label,
                          money(actual[BoxAccount.cash])),
                      _line(BoxAccount.electronic.label,
                          money(actual[BoxAccount.electronic])),
                      _line('إجمالي الأموال المتوفرة للدفع', money(liquid)),
                      _line(BoxAccount.portal.label, money(portal)),
                      _line('ديون المشتركين الحالية', _m(st.totalDebt - old)),
                      _line('الديون القديمة المتبقية', _m(old)),
                      _line('إجمالي الموجودات', money(assets)),
                      _difference(
                          context, assets == null ? null : assets - s.totalDue),
                      if (knownAssets != null)
                        _line(
                            'فرق الموجودات المعروفة قبل تحديد الرصيد الإلكتروني',
                            _m(knownAssets - s.totalDue)),
                      Text('آخر تحديث للأرصدة: ${_time(last?['at'])} · بغداد'),
                      const Text(
                          'الأرصدة الفعلية من آخر حفظ والديون من السجل الحالي. الفرق للمراجعة ويتأثر ببقية الالتزامات والأرباح.'),
                    ]),
                    _section('ملخص حساب المالك', [
                      _explained('رأس المال الذي دفعه المالك', s.capitalIn,
                          'تمويل دفعه المالك للمكتب.'),
                      _explained('رأس المال الذي استرده المالك', s.capitalOut,
                          'المبلغ الذي أُعيد من رأس المال.'),
                      _explained(
                          'رأس المال المتبقي للمالك',
                          s.capitalOutstanding,
                          'التمويل المدفوع بعد طرح ما استرده المالك.'),
                      _explained('حصة المالك من راجع الشركة', s.rebateShare,
                          'التخصيص المسجّل للمالك من الراجع.'),
                      _explained('الأرباح التي استلمها المالك', s.withdrawals,
                          'المبالغ المسلّمة والمسجّلة كمسحوبات.'),
                      _explained('التسويات الموثقة', s.settlements,
                          'التسويات المطروحة من المستحقات.'),
                      _explained('إجمالي المبلغ المتبقي للمالك', s.totalDue,
                          'رأس المال المتبقي وحصة الراجع بعد طرح المسحوبات والتسويات.'),
                    ]),
                    _section('مطابقة الأرصدة', [
                      Text(st.settings[ownerOpeningKey] == null
                          ? 'حدّد تاريخ البداية والافتتاحيات لحساب المتوقع. يمكنك حفظ الفعلي الآن.'
                          : 'تُحتسب الحركات من تاريخ البداية. قد يتعذر الحساب إذا كان مصدر حركة مجهولاً.'),
                    ]),
                    for (final a in visibleBoxAccounts)
                      _balanceCard(context, a, expected[a], last),
                    ExpansionTile(
                        title: Text('سجل المطابقات (${history.length})'),
                        children: [
                          for (final row in history)
                            ExpansionTile(
                                title: Text(_time(row['at'])),
                                children: [
                                  for (final a in visibleBoxAccounts)
                                    _line(a.label,
                                        '${money(readBoxAmounts(row['actual'])[a])} / المتوقع ${money(readBoxAmounts(row['expected'], calculated: true)[a])}'),
                                ]),
                        ]),
                    ExpansionTile(title: const Text('سجل الحركات'), children: [
                      for (final e in st.ownerEntries.reversed)
                        ListTile(
                            dense: true,
                            title: Text(
                                '${_kindLabels[ownerKindOf(e['kind'])] ?? e['kind']} — ${e['amount']}'),
                            subtitle: Text(
                                '${e['effectiveAt'] == null ? e['date'] : _time(e['effectiveAt'])} ${e['note'] ?? ''}${e['voided'] == true ? ' · ملغاة' : ''}'),
                            trailing: e['voided'] == true
                                ? null
                                : IconButton(
                                    icon: const Icon(Icons.block),
                                    onPressed: () => _void(e))),
                    ]),
                    ExpansionTile(
                        title: const Text('مراجعة الأرصدة الدائنة'),
                        children: [
                          if (st.auditCorrectionPlan().ok)
                            TextButton(
                                onPressed: _applyCorrection,
                                child: const Text('مراجعة تصحيح التدقيق')),
                          for (final c in st.creditCustomers())
                            ListTile(
                                title: Text('${c['name']}'),
                                trailing: TextButton(
                                    onPressed: () => _settle(c),
                                    child: const Text('تسوية مقترحة'))),
                        ]),
                  ],
                ),
                bottomNavigationBar: Padding(
                  padding: EdgeInsets.only(
                      bottom: MediaQuery.viewInsetsOf(context).bottom),
                  child: SafeArea(
                    minimum: const EdgeInsets.fromLTRB(12, 4, 12, 8),
                    child: Row(children: [
                      if (MediaQuery.viewInsetsOf(context).bottom > 0)
                        TextButton(
                            onPressed: () =>
                                FocusManager.instance.primaryFocus?.unfocus(),
                            child: const Text('تم')),
                      Expanded(
                          child: FilledButton(
                              onPressed: _saving ? null : _save,
                              child: Text(_saving
                                  ? 'جارٍ الحفظ…'
                                  : 'حفظ ومطابقة الأرصدة'))),
                    ]),
                  ),
                ),
              ),
            ));
      });

  void _markDirty() {
    _matchId = null;
    _dirty.value = true;
  }

  Widget _balanceCard(BuildContext context, BoxAccount account,
      double? expected, Map<String, dynamic>? last) {
    final field = fields[account]!;
    return _section(account.label, [
      _line(
          'المحسوب من السجلات',
          expected == null
              ? (_state.settings[ownerOpeningKey] == null
                  ? 'لم يُسجل الرصيد الافتتاحي'
                  : 'افتتاحي ناقص أو حركة بلا حساب أو وقت مؤكد')
              : _m(expected)),
      SmartAmountField(
          controller: field,
          enabled: !_saving,
          decoration:
              const InputDecoration(labelText: 'الرصيد الفعلي', isDense: true),
          textInputAction: account == BoxAccount.portal
              ? TextInputAction.done
              : TextInputAction.next,
          onChanged: (_) => _markDirty()),
      if (account == BoxAccount.electronic)
        Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton(
              onPressed: _saving
                  ? null
                  : () {
                      field.setDinars(0);
                      _markDirty();
                    },
              child: const Text('لا يوجد رصيد إلكتروني متبقٍ'),
            )),
      ListenableBuilder(
          listenable: field,
          builder: (context, _) {
            final edited = field.amount;
            return _difference(context,
                edited == null || expected == null ? null : edited - expected,
                missing: edited == null
                    ? 'لم يتم إدخال الرصيد الفعلي'
                    : 'المطابقة جزئية',
                matched: 'الرصيد مطابق للسجل');
          }),
      Text(
          readBoxAmounts(last?['actual']).containsKey(account)
              ? 'آخر حفظ ${_time(last?['at'])} · بغداد'
              : 'لا مطابقة محفوظة',
          style: Theme.of(context).textTheme.bodySmall),
    ]);
  }

  Widget _explained(String title, num amount, String help) => Row(children: [
        Expanded(child: Text(title)),
        Tooltip(
            message: help,
            triggerMode: TooltipTriggerMode.tap,
            child: const Padding(
                padding: EdgeInsets.all(6),
                child: Icon(Icons.info_outline, size: 16))),
        Text(_m(amount), textDirection: TextDirection.ltr),
      ]);

  Widget _difference(
    BuildContext context,
    double? diff, {
    String missing = 'المعلومات غير مكتملة',
    String matched = 'الموجودات تساوي مستحقات المالك',
  }) {
    final semantic = SemanticColors.of(context);
    final (label, color) = switch (diff) {
      null => (missing, Theme.of(context).colorScheme.onSurfaceVariant),
      0 => (matched, semantic.ok),
      < 0 => ('فرق ناقص يحتاج مراجعة', semantic.bad),
      _ => ('فرق زائد يحتاج مراجعة', semantic.warn),
    };
    return Text(
        diff == null || diff == 0 ? label : '$label · ${_m(diff.abs())}',
        style: TextStyle(color: color));
  }
}
