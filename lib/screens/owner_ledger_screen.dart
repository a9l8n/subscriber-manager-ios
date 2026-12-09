import '../services/finance/finance_values.dart';
import '../core/i18n.dart';
import '../services/local_auth.dart';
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
import '../widgets/finance_surface.dart';

String _m(num v) => Tr.p('{0} د.ع', [NumberFormat('#,###', 'en').format(v)]);

const _kindLabels = <OwnerKind, String>{
  OwnerKind.openingCash: 'رصيد افتتاحي — نقد',
  OwnerKind.openingCard: 'رصيد افتتاحي — ماستر',
  OwnerKind.openingWallet: 'رصيد افتتاحي — بوابة المشروع الوطني',
  OwnerKind.openingZainCash: 'رصيد افتتاحي — زين كاش',
  OwnerKind.capitalIn: 'إضافة رأس مال من المالك',
  OwnerKind.capitalOut: 'إرجاع رأس مال للمالك',
  OwnerKind.rebateShare: 'تخصيص حصة المالك من الراجع',
  OwnerKind.settlement: 'تسوية من النقد',
  OwnerKind.paidOnBehalf: 'مصروف دفعه المالك من ماله',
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
  const OwnerLedgerScreen({super.key, this.state, this.countOnly = false});
  final AppState? state;
  final bool countOnly;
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
                e.value.amount ?? (throw StateError(Tr.p('تحقق من {0}', [e.key.label]))),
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
                  title: Text(Tr.t('إعداد الأرصدة الافتتاحية')),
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
                              Text(Tr.p('تاريخ البداية {0}', [BaghdadTime.dayKey(day)]))),
                      TextButton(
                          onPressed: () async {
                            final picked = await showTimePicker(
                                context: ctx, initialTime: time);
                            if (picked != null && ctx.mounted)
                              update(() => time = picked);
                          },
                          child: Text(Tr.p('{0} · بغداد', [time.format(ctx)]))),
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
                        child: Text(Tr.t('تأكيد الافتتاحيات')))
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

  bool _paying = false;

  /// تسديد حساب المالك: كامل أو جزئي، بتاريخ يحدده المستخدم، مع خيار تسجيل
  /// تسديد سابق خرج من الصندوق أصلاً. لا يحذف شيئاً ويُظهر المتبقي فوراً.
  Future<void> _payOwner() async {
    if (_paying) return;
    final due = _state.ownerSummary.totalDue;
    if (due <= 0) {
      _toast('لا يوجد مبلغ مستحق للمالك');
      return;
    }
    _paying = true;
    final amount = SmartAmountController(minimum: 1);
    final note = TextEditingController();
    final opId = FinanceIds.next();
    var full = true;
    var past = false;
    var date = BaghdadTime.nowWall();
    var saving = false;
    String? error;
    try {
      await showSmartAmountDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => StatefulBuilder(
            builder: (ctx, update) => PopScope(
                canPop: !saving,
                child: AlertDialog(
                  title: Text(Tr.t('تسديد حساب المالك')),
                  scrollable: true,
                  content: Column(mainAxisSize: MainAxisSize.min, children: [
                    Text(Tr.p('المستحق الحالي: {0}', [_m(due)])),
                    SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(Tr.t('تسديد كامل المبلغ')),
                        value: full,
                        onChanged:
                            saving ? null : (v) => update(() => full = v)),
                    if (!full)
                      SmartAmountField(
                          controller: amount,
                          enabled: !saving,
                          decoration: InputDecoration(
                              labelText: Tr.t('مبلغ التسديد الجزئي'))),
                    SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(Tr.t('تسديد سابق خرج من الصندوق أصلاً')),
                        subtitle: Text(Tr.t('يُسجَّل دون خصمه من الصندوق مرة ثانية')),
                        value: past,
                        onChanged:
                            saving ? null : (v) => update(() => past = v)),
                    TextButton(
                        onPressed: saving
                            ? null
                            : () async {
                                final picked = await showDatePicker(
                                    context: ctx,
                                    initialDate: date,
                                    firstDate: DateTime(1970),
                                    lastDate: BaghdadTime.nowWall());
                                if (picked != null && ctx.mounted) {
                                  update(() => date = picked);
                                }
                              },
                        child: Text(Tr.p('تاريخ التسديد: {0}', [BaghdadTime.dayKey(date)]))),
                    TextField(
                        controller: note,
                        enabled: !saving,
                        decoration: InputDecoration(
                            labelText: Tr.t('ملاحظة (اختيارية)'))),
                    if (error != null)
                      Text(error!,
                          style:
                              TextStyle(color: Theme.of(ctx).colorScheme.error)),
                  ]),
                  actions: [
                    TextButton(
                        onPressed: saving ? null : () => Navigator.pop(ctx),
                        child: Text(Tr.t('إلغاء'))),
                    FilledButton(
                        onPressed: saving
                            ? null
                            : () async {
                                final value = full ? due : amount.amount;
                                if (value == null || value <= 0) {
                                  update(() => error = 'أدخل مبلغاً صحيحاً');
                                  return;
                                }
                                if (value > due) {
                                  update(() =>
                                      error = 'المبلغ أكبر من المستحق للمالك');
                                  return;
                                }
                                update(() {
                                  saving = true;
                                  error = null;
                                });
                                try {
                                  final left = await _state.payOwnerAccount(
                                      amount: value,
                                      full: full,
                                      date: BaghdadTime.dayKey(date),
                                      recordedWall: DateTime.utc(date.year,
                                          date.month, date.day, 12),
                                      alreadyDeducted: past,
                                      note: note.text,
                                      opId: opId);
                                  if (ctx.mounted) Navigator.pop(ctx);
                                  if (mounted) {
                                    _toast(Tr.p('تم التسديد · المتبقي للمالك {0}', [_m(left)]));
                                  }
                                } catch (e) {
                                  if (ctx.mounted) {
                                    update(() {
                                      saving = false;
                                      error = e is StateError
                                          ? e.message
                                          : 'تعذّر حفظ التسديد. أعد المحاولة.';
                                    });
                                  }
                                }
                              },
                        child: Text(Tr.t('تسديد'))),
                  ],
                ))),
      );
    } finally {
      _paying = false;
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
                title: Text(Tr.t('إضافة حركة مالية')),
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
                          child: Text(Tr.p('{0} · بغداد', [time.format(ctx)]))),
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
                            Tr.p('الوجهة: {0}', [kind == 'funding' ? BoxAccount.portal.label : (account == FinanceAccount.cash ? FinanceAccount.electronic.label : FinanceAccount.cash.label)])),
                      SmartAmountField(
                          controller: amount,
                          focusNode: amountFocus,
                          enabled: !saving,
                          onChanged: (_) {
                            if (amountError != null)
                              update(() => amountError = null);
                          },
                          decoration: InputDecoration(
                              labelText: Tr.t('المبلغ (إلزامي)'),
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
                      child: Text(Tr.t('إلغاء'))),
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
                          : Text(Tr.t('حفظ'))),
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
          title: Text(Tr.t('إلغاء الحركة')),
          content: TextField(
              controller: reason,
              decoration:
                  InputDecoration(labelText: Tr.t('سبب الإلغاء (إلزامي)'))),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(Tr.t('رجوع'))),
            FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(Tr.t('تأكيد الإلغاء'))),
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
          title: Text(Tr.t('تأكيد التسوية')),
          content: Text(
              Tr.p('سيُضاف استحقاق {0} على «{1}» لأن قبضه سُجّل بلا استحقاق، فيصير رصيده صفراً. ', [_m(amount), c['name']]) +
              Tr.t('لا تؤكد إلا إذا كان القبض حقيقياً لتجديد/تفعيل فعلي. لا يمكن التراجع إلا بإلغاء الحركة يدوياً.')),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(Tr.t('لا تعدّل'))),
            FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(Tr.t('نعم، سجّل الاستحقاق'))),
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
          title: Text(Tr.t('تصحيح تدقيق (مرة واحدة)')),
          content: Text(plan.ok
              ? 'سيُؤخذ نسخة احتياطية أولاً ثم: استحقاق 35,000 لحامد وفاضل عبد حسن (بلا قبض جديد)، وإعادة تصنيف إسقاط فليحة 10,000 إلى قبض فعلي (دينها 35,000 يبقى). لا خصم من المنظومة.\n\n'
                  '${[
                  for (final id in plan.before.keys)
                    '$id: ${plan.before[id]} ← ${plan.after[id]}',
                ].join('\n')}'
              : Tr.p('لا يمكن التنفيذ: {0}', [plan.conflicts.join(' | ')])),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(Tr.t('إلغاء'))),
            if (plan.ok)
              FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: Text(Tr.t('نفّذ مرة واحدة'))),
          ],
        ),
      ),
    );
    if (ok != true) return;
    try {
      await _state.applyAuditCorrections(confirmed: plan);
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(Tr.t('تم التصحيح'))));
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
              title: Text(Tr.t('تعديلات غير محفوظة')),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(ctx, false),
                    child: Text(Tr.t('متابعة التحرير'))),
                TextButton(
                    onPressed: () => Navigator.pop(ctx, true),
                    child: Text(Tr.t('خروج دون حفظ'))),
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
      final snapshot = readFinanceSnapshot(last?['snapshot']);
      final observed = DateTime.tryParse(
        '${last?['measuredAt'] ?? last?['at']}',
      );
      final current = st.ownerComparisonInputs;
      final fresh =
          snapshot != null &&
          observed != null &&
          !observed.isAfter(DateTime.now()) &&
          DateTime.now().difference(observed) <= const Duration(hours: 24) &&
          snapshot.entries.every(
            (entry) => current?[entry.key] == entry.value,
          ) &&
          _sameBoxAmounts(
            expected,
            readBoxAmounts(last?['expected'], calculated: true),
          );
      if (widget.countOnly) {
        return _countWorkspace(context, expected, last, fresh: fresh);
      }
      final snapshotAssets = snapshot == null
          ? null
          : confirmedAssets(actual, snapshot['debt']!.toDouble());
      final assets = fresh ? snapshotAssets : null;
      final recordedDue = snapshot?['ownerDue'];
      final difference = assets != null && recordedDue != null
          ? assets - recordedDue
          : null;
      final status = switch ((snapshot, fresh, difference)) {
        (null, _, _) => 'البيانات غير مكتملة',
        (_, false, _) => 'الأرصدة تحتاج تحديثاً',
        (_, _, null) => 'المطابقة جزئية',
        (_, _, 0) => 'الأرصدة متطابقة',
        _ => 'فرق يحتاج مراجعة',
      };
      String money(num? n) => n == null ? 'غير مكتمل' : _m(n);
      final assetsSection = _section('الأموال والموجودات من آخر حفظ', [
        _line(BoxAccount.cash.label, money(actual[BoxAccount.cash])),
        _line(
          BoxAccount.electronic.label,
          money(actual[BoxAccount.electronic]),
        ),
        _line(
          'إجمالي الأموال المقاسة المتوفرة للدفع',
          money(last?['reset'] == true ? null : liquid),
        ),
        if (last?['reset'] == true)
          Text(Tr.t('هذه قيم ضبط محلية. احفظ قياساً فعلياً جديداً للمطابقة.')),
        _line(BoxAccount.portal.label, money(portal)),
        _line(
          'ديون المشتركين عند المطابقة',
          money(
            snapshot == null
                ? null
                : snapshot['debt']! - snapshot['archivedDebt']!,
          ),
        ),
        _line('الديون القديمة عند المطابقة', money(snapshot?['archivedDebt'])),
        _line('إجمالي الموجودات عند المطابقة', money(snapshotAssets)),
        _line('مستحقات المالك عند المطابقة', money(recordedDue)),
        _line('حالة المطابقة', status),
        if (fresh) _difference(context, difference),
        Text(
          Tr.p('وقت لقطة الأرصدة والديون ومستحقات المالك: {0} · بغداد', [_time(observed?.toIso8601String())]),
        ),
        const Text(
          'الفرق للمراجعة ويتأثر ببقية الالتزامات والأرباح. رصيد البوابة والديون خارج الأموال المتاحة للدفع.',
        ),
      ]);
      final ownerSection = _section('ملخص حساب المالك الحالي', [
        Text(Tr.p('وقت احتساب القيم الحالية: {0} · بغداد', [_time(DateTime.now().toUtc().toIso8601String())])),

        _explained(
          'رأس المال الذي دفعه المالك',
          s.capitalIn,
          'تمويل دفعه المالك للمكتب.',
        ),
        _explained(
          'رأس المال الذي استرده المالك',
          s.capitalOut,
          'المبلغ الذي أُعيد من رأس المال.',
        ),
        _explained(
          'رأس المال المتبقي للمالك',
          s.capitalOutstanding,
          'التمويل المدفوع بعد طرح ما استرده المالك.',
        ),
        _explained(
          'حصة المالك من راجع الشركة',
          s.rebateShare,
          'التخصيص المسجّل للمالك من الراجع.',
        ),
        _explained(
          'الأرباح التي استلمها المالك',
          s.withdrawals,
          'المبالغ المسلّمة والمسجّلة كمسحوبات.',
        ),
        _explained(
          'التسويات الموثقة',
          s.settlements,
          'التسويات المطروحة من المستحقات.',
        ),
        _explained(
          'إجمالي المبلغ المتبقي للمالك',
          s.totalDue,
          'رأس المال المتبقي وحصة الراجع بعد طرح المسحوبات والتسويات.',
        ),
      ]);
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
              key: const PageStorageKey('owner-finance-scroll-v2'),
              padding: const EdgeInsets.all(8),
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              children: [
                Wrap(
                  spacing: 8,
                  children: [
                    FilledButton.tonal(
                      onPressed: _saving ? null : _manageFinance,
                      child: Text(Tr.t('إدارة البيانات المالية')),
                    ),

                    OutlinedButton(
                      onPressed: _opening,
                      child: Text(Tr.t('إعداد الأرصدة الافتتاحية')),
                    ),
                    FilledButton.icon(
                      onPressed: _payOwner,
                      icon: const Icon(Icons.payments_outlined),
                      label: Text(Tr.t('تسديد حساب المالك')),
                    ),
                    OutlinedButton.icon(
                      onPressed: _add,
                      icon: const Icon(Icons.add),
                      label: Text(Tr.t('إضافة حركة')),
                    ),
                  ],
                ),
                LayoutBuilder(
                  builder: (context, constraints) {
                    if (constraints.maxWidth < 850) {
                      return Column(children: [assetsSection, ownerSection]);
                    }
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(child: assetsSection),
                        const SizedBox(width: 12),
                        Expanded(child: ownerSection),
                      ],
                    );
                  },
                ),
                _section('مطابقة الأرصدة', [
                  Text(
                    st.settings[ownerOpeningKey] == null
                        ? 'حدّد تاريخ البداية والافتتاحيات لحساب المتوقع. يمكنك حفظ الفعلي الآن.'
                        : 'تُحتسب الحركات من تاريخ البداية. قد يتعذر الحساب إذا كان مصدر حركة مجهولاً.',
                  ),
                ]),
                for (final a in visibleBoxAccounts)
                  _balanceCard(context, a, expected[a], last, fresh: fresh),
                ExpansionTile(
                  key: const PageStorageKey('owner-matching-expansion'),
                  title: Text(Tr.p('سجل المطابقات ({0})', [history.length])),
                  children: [
                    for (final (i, row) in history.indexed)
                      ExpansionTile(
                        key: PageStorageKey("owner-match-${row['id'] ?? 'legacy-$i'}"),
                        title: Text(_time(row['at'])),
                        children: [
                          for (final a in visibleBoxAccounts)
                            _line(
                              a.label,
                              Tr.p('{0} / المتوقع {1}', [money(readBoxAmounts(row['actual'])[a]), money(readBoxAmounts(row['expected'], calculated: true)[a])]),
                            ),
                        ],
                      ),
                  ],
                ),
                ExpansionTile(
                  key: const PageStorageKey('owner-entries-expansion'),
                  title: Text(Tr.t('سجل الحركات')),
                  children: [
                    for (final e in st.ownerEntries.reversed)
                      ListTile(
                        dense: true,
                        title: Text(
                          '${_kindLabels[ownerKindOf(e['kind'])] ?? e['kind']} — ${e['amount']}',
                        ),
                        subtitle: Text(
                          '${e['effectiveAt'] == null ? e['date'] : _time(e['effectiveAt'])} ${e['note'] ?? ''}${readFinanceFlag(e['voided']) == true ? ' · ملغاة' : ''}',
                        ),
                        trailing: readFinanceFlag(e['voided']) == true
                            ? null
                            : IconButton(
                                icon: const Icon(Icons.block),
                                onPressed: () => _void(e),
                              ),
                      ),
                  ],
                ),
                ExpansionTile(
                  key: const PageStorageKey('owner-cycles-expansion'),
                  title: Text(Tr.t('الدورات المالية المؤرشفة')),
                  children: [
                    for (final row in st.financeResetHistory.reversed)
                      ListTile(
                        title: Text(
                          row['archivedOwner'] is Map
                              ? Tr.p('دورة مغلقة — {0}', [_time(row['at'])])
                              : Tr.p('إعادة ضبط أو استعادة — {0}', [_time(row['at'])]),
                        ),
                        subtitle: row['archivedOwner'] is Map
                            ? Text(
                                (row['archivedOwner'] as Map).entries
                                    .map(
                                      (e) =>
                                          '${_archiveLabels[e.key] ?? e.key}: ${money(readWholeDinars(e.value, signed: true))}',
                                    )
                                    .join(' · '),
                              )
                            : null,
                      ),
                  ],
                ),
                ExpansionTile(
                  key: const PageStorageKey('owner-credits-expansion'),
                  title: Text(Tr.t('مراجعة الأرصدة الدائنة')),
                  children: [
                    if (st.auditCorrectionPlan().ok)
                      TextButton(
                        onPressed: _applyCorrection,
                        child: Text(Tr.t('مراجعة تصحيح التدقيق')),
                      ),
                    for (final c in st.creditCustomers())
                      ListTile(
                        title: Text('${c['name']}'),
                        trailing: TextButton(
                          onPressed: () => _settle(c),
                          child: Text(Tr.t('تسوية مقترحة')),
                        ),
                      ),
                  ],
                ),
              ],
            ),
            bottomNavigationBar: _saveBar(context),
          ),
        ),
      );
    },
  );

  static bool _sameBoxAmounts(
    Map<BoxAccount, double> a,
    Map<BoxAccount, double> b,
  ) =>
      a.length == b.length &&
      a.entries.every((entry) => b[entry.key] == entry.value);

  static const _archiveLabels = {
    'capitalIn': 'رأس المال المدفوع',
    'capitalOut': 'رأس المال المسترد',
    'capitalOutstanding': 'رأس المال المتبقي',
    'withdrawals': 'الأرباح المستلمة',
    'rebateShare': 'حصة المالك',
    'settlements': 'التسويات',
    'totalDue': 'المستحق',
    'debts': 'الديون',
  };

  Future<bool> _authorizeReset() async {
    final local = LocalAuthService.instance;
    if (await local.biometricAvailable()) return local.verifyBiometric();
    if (!mounted) return false;
    final password = TextEditingController();
    try {
      final entered = await showSmartAmountDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(Tr.t('تأكيد كلمة مرور التطبيق')),
          content: TextField(controller: password, obscureText: true),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(Tr.t('إلغاء')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, password.text),
              child: Text(Tr.t('تحقق')),
            ),
          ],
        ),
      );
      return entered != null && await local.verifyLocalPassword(entered);
    } finally {
      password.dispose();
    }
  }

  Future<void> _manageFinance() async {
    if (_saving || _dirty.value) {
      _toast('احفظ التعديلات الحالية أولاً.');
      return;
    }
    final state = _state;
    final revision = state.financeResetRevision;
    final actual = readBoxAmounts(state.ownerMatches.firstOrNull?['actual']);
    final summary = state.ownerSummary;
    final latest = state.financeResetHistory.lastOrNull;
    final zero = <BoxAccount>{};
    final carry = <BoxAccount>{};
    var opening = false, cycle = false, capital = false, due = false;
    final phrase = TextEditingController();
    try {
      final action = await showSmartAmountDialog<String>(
        context: context,
        builder: (_) => StatefulBuilder(
          builder: (ctx, update) {
            final full =
                zero.length == visibleBoxAccounts.length || (cycle && opening);
            Widget toggle(
              String label,
              bool checked,
              ValueChanged<bool?> onChange,
            ) => CheckboxListTile(
              dense: true,
              title: Text(label),
              value: checked,
              onChanged: onChange,
            );
            return AlertDialog(
              title: Text(Tr.t('إدارة البيانات المالية')),
              scrollable: true,
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    'تُؤرشف القيم السابقة. تبقى الديون والتسديدات وسجل المشتركين.',
                  ),
                  for (final a in visibleBoxAccounts)
                    toggle(
                      Tr.p('{0} · {1} ← صفر', [a.label, actual[a] == null ? Tr.t('غير مسجل') : _m(actual[a]!)]),
                      zero.contains(a),
                      (v) => update(() {
                        if (v == true) {
                          zero.add(a);
                          carry.remove(a);
                        } else {
                          zero.remove(a);
                        }
                      }),
                    ),
                  toggle(
                    'إعادة ضبط الأرصدة الافتتاحية إلى غير مسجلة',
                    opening,
                    (v) => update(() {
                      opening = v ?? false;
                      if (opening) carry.clear();
                    }),
                  ),
                  toggle(
                    Tr.p('أرشفة حساب المالك وبدء دورة جديدة · المستحق {0}', [_m(summary.totalDue)]),
                    cycle,
                    (v) => update(() => cycle = v ?? false),
                  ),
                  if (cycle) ...[
                    toggle(
                      Tr.p('ترحيل رأس المال المتبقي · {0}', [_m(summary.capitalOutstanding)]),
                      capital,
                      (v) => update(() => capital = v ?? false),
                    ),
                    toggle(
                      Tr.p('ترحيل بقية المستحق · {0}', [_m(summary.totalDue - summary.capitalOutstanding)]),
                      due,
                      (v) => update(() => due = v ?? false),
                    ),
                    if (!opening)
                      for (final a in visibleBoxAccounts.where(
                        (a) => actual.containsKey(a) && !zero.contains(a),
                      ))
                        toggle(
                          Tr.p('ترحيل افتتاحي {0}', [a.label]),
                          carry.contains(a),
                          (v) => update(() {
                            if (v == true) {
                              carry.add(a);
                            } else {
                              carry.remove(a);
                            }
                          }),
                        ),
                  ],
                  if (full)
                    TextField(
                      controller: phrase,
                      onChanged: (_) => update(() {}),
                      decoration: InputDecoration(
                        labelText: Tr.t('اكتب تصفير للتأكيد'),
                      ),
                    ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: Text(Tr.t('إلغاء')),
                ),
                if (latest != null && latest['restoreOf'] == null)
                  TextButton(
                    onPressed: () => Navigator.pop(ctx, 'restore'),
                    child: Text(Tr.t('استعادة آخر ضبط')),
                  ),
                FilledButton(
                  onPressed:
                      (zero.isEmpty && !opening && !cycle) ||
                          (full && phrase.text.trim() != 'تصفير')
                      ? null
                      : () => Navigator.pop(ctx, 'reset'),
                  child: Text(Tr.t('تأكيد إعادة الضبط')),
                ),
              ],
            );
          },
        ),
      );
      if (action == null || !mounted || _saving) return;
      setState(() => _saving = true);
      try {
        if (!await _authorizeReset() || !mounted) {
          if (mounted) _toast('لم يكتمل التحقق المحلي.');
          return;
        }
        final id = FinanceIds.next();
        if (action == 'restore') {
          await state.restoreLastOwnerReset('${latest!['id']}', id);
        } else {
          await state.resetOwnerFinance(
            id,
            revision: revision,
            zero: zero,
            clearOpening: opening,
            closeOwnerCycle: cycle,
            carryCapital: cycle && capital,
            carryOwnerDue: cycle && due,
            carryOpenings: cycle ? carry : const {},
          );
        }
        if (!mounted) return;
        final saved = readBoxAmounts(state.ownerMatches.firstOrNull?['actual']);
        for (final account in visibleBoxAccounts) {
          fields[account]!.setDinars(saved[account]);
        }
        _toast('حُفظت العملية في سجل التدقيق');
      } catch (error) {
        if (mounted)
          _toast(error is StateError ? error.message : 'تعذّر الحفظ.');
      } finally {
        if (mounted) setState(() => _saving = false);
      }
    } finally {
      phrase.dispose();
    }
  }

  Widget _saveBar(BuildContext context) => Padding(
    padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
    child: SafeArea(
      minimum: const EdgeInsets.fromLTRB(12, 4, 12, 8),
      child: Row(
        children: [
          if (MediaQuery.viewInsetsOf(context).bottom > 0)
            TextButton(
              onPressed: () => FocusManager.instance.primaryFocus?.unfocus(),
              child: Text(Tr.t('تم')),
            ),
          Expanded(
            child: FilledButton(
              onPressed: _saving ? null : _save,
              child: Text(_saving ? 'جارٍ الحفظ…' : 'حفظ ومطابقة الأرصدة'),
            ),
          ),
        ],
      ),
    ),
  );

  Widget _countWorkspace(
    BuildContext context,
    Map<BoxAccount, double> expected,
    Map<String, dynamic>? last, {
    required bool fresh,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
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
          appBar: AppBar(title: Text(Tr.t('جرد الفلوس'))),
          body: LayoutBuilder(
            builder: (context, constraints) {
              final wide = constraints.maxWidth >= 860;
              final boxes = [
                for (final account in visibleBoxAccounts)
                  _balanceCard(
                    context,
                    account,
                    expected[account],
                    last,
                    fresh: fresh,
                  ),
              ];
              return ListView(
                key: const PageStorageKey('smart-finance-count-scroll'),
                padding: EdgeInsets.fromLTRB(
                  wide ? 28 : 16,
                  8,
                  wide ? 28 : 16,
                  20,
                ),
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                children: [
                  Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 1140),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        spacing: 10,
                        children: [
                          FinanceSurface(
                            color: Color.alphaBlend(
                              scheme.primary.withValues(alpha: .10),
                              scheme.surface,
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  Icons.fact_check_outlined,
                                  color: scheme.primary,
                                  size: 22,
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        'الأرصدة الفعلية',
                                        style: theme.textTheme.titleSmall
                                            ?.copyWith(
                                              fontWeight: FontWeight.w700,
                                            ),
                                      ),
                                      Text(
                                        (last == null || last['reset'] == true)
                                            ? 'أدخل الموجود عندك واترك أي رصيد غير معروف فارغاً.'
                                            : Tr.p('آخر جرد · {0} · بغداد', [financeDateTime(BaghdadTime.parse(last['measuredAt'] ?? last['at']))]),
                                        style: theme.textTheme.bodySmall,
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Theme(
                            data: financeFormTheme(context),
                            child: wide
                                ? Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      for (final (index, box)
                                          in boxes.indexed) ...[
                                        if (index != 0)
                                          const SizedBox(width: 12),
                                        Expanded(child: box),
                                      ],
                                    ],
                                  )
                                : Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    spacing: 8,
                                    children: boxes,
                                  ),
                          ),
                          Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: Wrap(
                              spacing: 10,
                              children: [
                                TextButton.icon(
                                  onPressed: _saving ? null : _opening,
                                  icon: const Icon(Icons.tune, size: 17),
                                  label: Text(Tr.t('إعداد الأرصدة الافتتاحية')),
                                ),
                                TextButton.icon(
                                  onPressed: _saving
                                      ? null
                                      : () => Navigator.of(context).push(
                                          MaterialPageRoute<void>(
                                            builder: (_) => OwnerLedgerScreen(
                                              state: _state,
                                            ),
                                          ),
                                        ),
                                  icon: const Icon(Icons.history, size: 17),
                                  label: Text(Tr.t('دفتر المالك والمطابقات')),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
          bottomNavigationBar: Center(
            heightFactor: 1,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: _saveBar(context),
            ),
          ),
        ),
      ),
    );
  }

  void _markDirty() {
    _matchId = null;
    _dirty.value = true;
  }

  Widget _balanceCard(
    BuildContext context,
    BoxAccount account,
    double? expected,
    Map<String, dynamic>? last, {
    required bool fresh,
  }) {
    final field = fields[account]!;
    final content = <Widget>[
      _line(
        widget.countOnly ? 'المتوقع حالياً' : 'المحسوب من السجلات',
        expected == null
            ? (_state.settings[ownerOpeningKey] == null
                  ? 'لم يُسجل الرصيد الافتتاحي'
                  : 'افتتاحي ناقص أو حركة بلا حساب أو وقت مؤكد')
            : _m(expected),
      ),
      SmartAmountField(
        controller: field,
        enabled: !_saving,
        decoration: InputDecoration(
          labelText: Tr.t('الرصيد الفعلي'),
          isDense: true,
        ),
        textInputAction: account == BoxAccount.portal
            ? TextInputAction.done
            : TextInputAction.next,
        onChanged: (_) => _markDirty(),
      ),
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
            child: Text(Tr.t('لا يوجد رصيد إلكتروني متبقٍ')),
          ),
        ),
      ListenableBuilder(
        listenable: field,
        builder: (context, _) {
          final measured = readBoxAmounts(last?['actual'])[account];
          final recorded = readBoxAmounts(
            last?['expected'],
            calculated: true,
          )[account];
          final edited = field.amount;
          if (edited != measured) {
            return Text(Tr.t('احفظ القيمة لمطابقتها مع السجلات الحالية.'));
          }
          final comparable = widget.countOnly ? (last?['reset'] != true) : fresh;
          return _difference(
            context,
            comparable && measured != null && recorded != null
                ? measured - recorded
                : null,
            missing: measured == null
                ? 'لم يتم إدخال الرصيد الفعلي'
                : fresh
                ? 'المطابقة جزئية'
                : 'الأرصدة تحتاج تحديثاً',
            matched: 'الرصيد مطابق للسجل عند الحفظ',
          );
        },
      ),
      if (!widget.countOnly) Text(
        readBoxAmounts(last?['actual']).containsKey(account)
            ? Tr.p('آخر حفظ \u2066{0}\u2069 · بغداد', [_time(last?['at'])])
            : 'لا مطابقة محفوظة',
        style: Theme.of(context).textTheme.bodySmall,
      ),
    ];
    if (!widget.countOnly) return _section(account.label, content);
    return FinanceSurface(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 4,
        children: [
          Text(
            account.label,
            style: Theme.of(context).textTheme.titleSmall
                ?.copyWith(fontWeight: FontWeight.w700),
          ),
          ...content,
        ],
      ),
    );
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
