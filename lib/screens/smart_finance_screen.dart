import 'package:flutter/material.dart';
import 'package:intl/intl.dart' hide TextDirection;

import '../services/app_state.dart';
import '../services/finance/finance_ids.dart';
import '../services/finance/inventory_review.dart';
import '../services/finance/finance_time.dart';
import '../services/finance/finance_engine.dart';
import '../services/finance/owner_reconciliation.dart';
import '../services/finance/smart_workflow.dart';
import '../widgets/smart_amount_field.dart';
import 'owner_ledger_screen.dart';

String _money(num? amount) => amount == null
    ? 'غير مسجّل'
    : '${NumberFormat('#,##0', 'en').format(amount)} د.ع';

class SmartFinanceScreen extends StatelessWidget {
  const SmartFinanceScreen({super.key, this.state});
  final AppState? state;

  @override
  Widget build(BuildContext context) {
    final app = state ?? AppState.i;
    return Scaffold(
      appBar: AppBar(title: const Text('MILANO Smart Finance 2.0')),
      body: ListenableBuilder(
        listenable: app,
        builder: (context, _) {
          final work = app.smartWorkflow;
          final now = BaghdadTime.monthKey(BaghdadTime.nowWall());
          final month = work.months[now];
          final lastCount =
              BaghdadTime.parse(app.ownerMatches.firstOrNull?['at']);
          final later = lastCount == null
              ? 0
              : app.finance.txs
                  .where((entry) => entry.wall?.isAfter(lastCount) == true)
                  .length;
          final last = app.ownerMatches.firstOrNull;
          final actual = readBoxAmounts(last?['actual']);
          final expected = app.ownerExpectedBalances;
          final actualLiquid = confirmedLiquidAssets(actual);
          final expectedLiquid = confirmedLiquidAssets(expected);
          final review = InventoryReview.build(
              match: last, finance: app.finance, workflow: work);
          final net = month?.complete == true ? month!.net : null;
          final cards = <Widget>[
            ExpansionTile(
              leading: const Icon(Icons.account_balance_wallet_outlined),
              title: const Text('الفلوس المتوفرة عندي'),
              subtitle: Text(
                  'آخر جرد ${_money(actualLiquid)} · المتوقع ${_money(expectedLiquid)}'),
              children: [
                _line('آخر جرد', '${last?['at'] ?? 'غير مسجّل'}'),
                if (lastCount != null)
                  ListTile(
                    dense: true,
                    title: Text('حركات بعد الجرد: $later'),
                    onTap: () =>
                        Navigator.of(context).push(MaterialPageRoute<void>(
                      builder: (_) => _WorkHistory(app,
                          after: lastCount,
                          onReverse: (context, id) =>
                              _add(context, app, reversal: id)),
                    )),
                  ),
                _line('نقد فعلي / متوقع',
                    '${_money(actual[BoxAccount.cash])} / ${_money(expected[BoxAccount.cash])}'),
                _line('إلكتروني فعلي / متوقع',
                    '${_money(actual[BoxAccount.electronic])} / ${_money(expected[BoxAccount.electronic])}'),
                _line('الفرق وقت الجرد', _money(review.variance)),
                if (review.clues.isNotEmpty)
                  _line('للمراجعة فقط', review.clues.map(_clueText).join('\n')),
              ],
            ),
            ExpansionTile(
              leading: const Icon(Icons.account_balance_outlined),
              title: const Text('المطلوب للمالك'),
              subtitle: Text(_money(app.ownerSummary.totalDue +
                  work.ownerCapitalDelta +
                  work.ownerRebateDue)),
              children: [
                _line('الدفتر السابق', _money(app.ownerSummary.totalDue)),
                _line('صافي رأس المال من الحركات الجديدة',
                    _money(work.ownerCapitalDelta)),
                _line('راجع المالك غير المسلّم من الحركات الجديدة',
                    _money(work.ownerRebateDue)),
              ],
            ),
            ExpansionTile(
              leading: const Icon(Icons.person_outline),
              title: const Text('فلوسي الشخصية'),
              subtitle: Text(_money(work.personalDue)),
              children: [
                _line('راتبي المتبقي', _money(work.salaryDue)),
                _line('أرباح النواعم المقبوضة', _money(work.profitReceived)),
                _line('الأرباح المستلمة', _money(work.profitPaid)),
                _line('التمويل القابل للاسترداد',
                    _money(work.personalRecoverable)),
              ],
            ),
            ExpansionTile(
              leading: const Icon(Icons.receipt_long_outlined),
              title: const Text('راجع الشركة واستقطاعاته'),
              subtitle: Text(net == null
                  ? 'سجّل الراجع وحدّد الراتب والإيجار والكهرباء، حتى لو كان أحدها صفراً'
                  : net < 0
                      ? 'عجز ${_money(-net)}'
                      : 'صافي المالك ${_money(net)}'),
              children: [
                _line('الشهر', now),
                _line(
                    'راجع مستلم ضمن السجل الجديد',
                    _money(month?.hasRebateReceipt == true
                        ? month?.rebate
                        : null)),
                _line('راتب مستحق / مستلم',
                    '${_money(month?.salaryPlan)} / ${_money(month?.salaryPaid)}'),
                _line('إيجار مستحق / مدفوع',
                    '${_money(month?.rentPlan)} / ${_money(month?.rentPaid)}'),
                _line('كهرباء مستحقة / مدفوعة',
                    '${_money(month?.powerPlan)} / ${_money(month?.powerPaid)}'),
                _line('مجموع الاستقطاعات', _money(month?.deductions)),
              ],
            ),
            _line('ديون الاشتراك', _money(app.totalDebt)),
            ExpansionTile(
              leading: const Icon(Icons.inventory_2_outlined),
              title: const Text('النواعم غير المسددة'),
              subtitle: Text(
                  'ديون ${_money(work.itemDebt)} · تكلفة غير مستردة ${_money(work.itemCostOutstanding)}'),
              children: [
                for (final item in work.items.values)
                  _line(
                      item.name,
                      item.price == null
                          ? 'سعر البيع غير محدد'
                          : 'متبقي ${_money(item.remaining)}'),
              ],
            ),
            _line('رصيد FTTH من البوابة', _money(app.balance)),
            _line('آخر تحديث للبوابة', '${app.lastRefreshAt ?? 'غير مسجّل'}'),
          ];
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Wrap(spacing: 10, runSpacing: 8, children: [
                FilledButton.icon(
                  onPressed: () => _add(context, app),
                  icon: const Icon(Icons.add),
                  label: const Text('إضافة حركة مالية'),
                ),
                OutlinedButton(
                  onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                          builder: (_) => OwnerLedgerScreen(state: app))),
                  child: const Text('جرد الفلوس'),
                ),
                OutlinedButton(
                  onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                          builder: (_) => _WorkHistory(app,
                              onReverse: (context, id) =>
                                  _add(context, app, reversal: id)))),
                  child: const Text('سجل الحركات'),
                ),
              ]),
              if (work.itemCostOutstanding > 0)
                ListTile(
                  dense: true,
                  leading: const Icon(Icons.inventory_2_outlined),
                  title: Text(
                      'تكلفة نواعم لم تستردها: ${_money(work.itemCostOutstanding)}'),
                  onTap: () =>
                      _add(context, app, initial: WorkKind.itemReceipt),
                ),
              if (work.personalRecoverable > 0)
                ListTile(
                  dense: true,
                  leading: const Icon(Icons.account_balance_wallet_outlined),
                  title: Text(
                      'تمويل شخصي قابل للاسترجاع: ${_money(work.personalRecoverable)}'),
                  onTap: () => _add(context, app, initial: WorkKind.refund),
                ),
              if (month != null && month.rent > month.rentPaid)
                ListTile(
                  dense: true,
                  leading: const Icon(Icons.event_available_outlined),
                  title: Text(
                      'باقي إيجار هذا الشهر: ${_money(month.rent - month.rentPaid)}'),
                  onTap: () => _add(context, app, initial: WorkKind.rent),
                ),
              const SizedBox(height: 12),
              LayoutBuilder(builder: (context, bounds) {
                final wide = bounds.maxWidth >= 740;
                final width =
                    wide ? (bounds.maxWidth - 12) / 2 : bounds.maxWidth;
                return Wrap(
                  runSpacing: 8,
                  spacing: 12,
                  children: [
                    for (final card in cards)
                      SizedBox(
                          width: width,
                          child: Card(
                            margin: EdgeInsets.zero,
                            clipBehavior: Clip.antiAlias,
                            child: card,
                          )),
                  ],
                );
              }),
            ],
          );
        },
      ),
    );
  }

  String _clueText(InventoryClue clue) => switch (clue) {
        InventoryClue.timing =>
          'أكو حركات بعد الجرد. قارن الموجود والمتوقع بنفس الوقت.',
        InventoryClue.portalFunding =>
          'راجع تعبئة البوابة المسجّلة ومصدر الدفع.',
        InventoryClue.expenses => 'راجع الصرفيات المسجّلة وطريقة دفعها.',
        InventoryClue.accessoryCost =>
          'أكو تكلفة نواعم بعدها ما رجعت. راجع توقيتها.',
        InventoryClue.financing =>
          'راجع تاريخ التمويل والمبالغ المستلمة فعلاً.',
        InventoryClue.possibleDuplicate =>
          'أكو حركات متشابهة بوقت قريب. راجعها قبل اعتبارها مكررة.',
        InventoryClue.unexplainedShortfall =>
          'إذا بقى نقص، راجع الصرفيات أو السحوبات التي قد تكون غير مسجّلة.',
        InventoryClue.unexplainedSurplus =>
          'إذا بقى فائض، راجع المقبوضات أو التمويل الذي قد يكون غير مسجّل.',
      };

  Widget _line(String title, String amount) =>
      ListTile(dense: true, title: Text(title), subtitle: Text(amount));
}

Future<void> _add(BuildContext context, AppState app,
        {String? reversal, WorkKind initial = WorkKind.expense}) =>
    showSmartAmountDialog<void>(
      context: context,
      builder: (_) => _WorkEditor(app, reversal: reversal, initial: initial),
    );

class _WorkEditor extends StatefulWidget {
  const _WorkEditor(this.app, {this.reversal, required this.initial});
  final AppState app;
  final String? reversal;
  final WorkKind initial;
  @override
  State<_WorkEditor> createState() => _WorkEditorState();
}

class _WorkEditorState extends State<_WorkEditor> {
  final amount = SmartAmountController(minimum: 0);
  final price = SmartAmountController(minimum: 1);
  final capital = SmartAmountController(minimum: 1);
  final note = TextEditingController();
  final item = TextEditingController();
  final month =
      TextEditingController(text: BaghdadTime.monthKey(BaghdadTime.nowWall()));
  final id = FinanceIds.next();
  late var kind = widget.reversal == null ? widget.initial : WorkKind.reversal;
  String? account, ref, subscriber, error;
  late var expenseCategory = widget.app.lastSmartExpenseCategory;
  bool busy = false;
  bool confirmSimilar = false;

  @override
  void dispose() {
    for (final controller in [amount, price, capital, note, item, month]) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    if (busy) return;
    final value = kind == WorkKind.reversal ? 0 : amount.amount;
    final sale = kind == WorkKind.itemBuy ? price.amount : null;
    if (value == null ||
        (kind == WorkKind.itemBuy &&
            price.text.trim().isNotEmpty &&
            sale == null)) {
      setState(() => error = 'راجع المبلغ');
      return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await widget.app.saveSmartWork(
        id: id,
        kind: kind,
        amount: value.toInt(),
        month: month.text.trim(),
        account: SmartWorkflow.needsAccount(kind) ? account : null,
        expenseCategory: kind.acceptsExpenseCategory ? expenseCategory : null,
        ref: widget.reversal ?? ref ?? '',
        item: item.text,
        salePrice: sale?.toInt(),
        capitalPart:
            kind == WorkKind.ownerSplit ? capital.amount?.toInt() : null,
        subscriber: subscriber ?? '',
        note: note.text,
        confirmSimilar: confirmSimilar,
      );
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted)
        setState(() {
          busy = false;
          error = e is StateError ? e.message : 'تعذّر حفظ الحركة';
        });
    }
  }

  @override
  Widget build(BuildContext context) {
    final related = kind == WorkKind.itemSale || kind == WorkKind.itemReceipt;
    final monthly = const {
      WorkKind.rebate,
      WorkKind.planSalary,
      WorkKind.planRent,
      WorkKind.planPower,
      WorkKind.salary,
      WorkKind.rent,
      WorkKind.power,
      WorkKind.extraDeduction,
      WorkKind.ownerRebate,
      WorkKind.ownerSplit,
    }.contains(kind);
    return AlertDialog(
      title: Text(widget.reversal == null ? 'إضافة حركة مالية' : 'إلغاء حركة'),
      scrollable: true,
      content: SizedBox(
          width: 430,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (widget.reversal == null)
                DropdownButtonFormField<WorkKind>(
                  initialValue: kind,
                  isExpanded: true,
                  items: [
                    for (final k in WorkKind.values)
                      if (k != WorkKind.reversal)
                        DropdownMenuItem(value: k, child: Text(k.label))
                  ],
                  onChanged: busy
                      ? null
                      : (value) => setState(() {
                            kind = value!;
                            confirmSimilar = false;
                            ref = null;
                            error = null;
                          }),
                ),
              if (related)
                DropdownButtonFormField<String>(
                  initialValue: ref,
                  isExpanded: true,
                  decoration:
                      const InputDecoration(labelText: 'عملية النواعم الأصلية'),
                  items: [
                    for (final p in widget.app.smartWorkflow.items.values)
                      DropdownMenuItem(value: p.id, child: Text(p.name))
                  ],
                  onChanged:
                      busy ? null : (value) => setState(() => ref = value),
                ),
              if (kind == WorkKind.itemBuy)
                TextField(
                    controller: item,
                    enabled: !busy,
                    decoration: const InputDecoration(labelText: 'اسم المادة')),
              if (kind == WorkKind.itemBuy || kind == WorkKind.itemSale)
                TextField(
                  enabled: !busy,
                  decoration: const InputDecoration(
                      labelText: 'معرّف المشترك (اختياري)'),
                  onChanged: (value) => subscriber = value.trim(),
                ),
              if (kind != WorkKind.reversal)
                SmartAmountField(
                    controller: amount,
                    enabled: !busy,
                    decoration: InputDecoration(
                        labelText: kind == WorkKind.itemSale
                            ? 'سعر البيع'
                            : 'المبلغ')),
              if (kind == WorkKind.itemBuy)
                SmartAmountField(
                    controller: price,
                    enabled: !busy,
                    decoration: const InputDecoration(
                        labelText: 'سعر البيع (اختياري)')),
              if (kind == WorkKind.ownerSplit)
                SmartAmountField(
                    controller: capital,
                    enabled: !busy,
                    decoration: const InputDecoration(
                        labelText: 'الجزء من رأس المال، والباقي من الراجع')),
              if (monthly)
                TextField(
                    controller: month,
                    enabled: !busy,
                    decoration: const InputDecoration(
                        labelText: 'شهر الراجع أو الاستقطاع (YYYY-MM)')),
              if (kind.acceptsExpenseCategory)
                DropdownButtonFormField<WorkExpenseCategory>(
                  initialValue: expenseCategory,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'تصنيف الصرفية'),
                  items: [
                    for (final entry in WorkExpenseCategory.values)
                      DropdownMenuItem(value: entry, child: Text(entry.label)),
                  ],
                  onChanged: busy
                      ? null
                      : (entry) => setState(() {
                            expenseCategory = entry!;
                            confirmSimilar = false;
                          }),
                ),
              if (SmartWorkflow.needsAccount(kind))
                DropdownButtonFormField<String>(
                  initialValue: account,
                  decoration:
                      const InputDecoration(labelText: 'طريقة الدفع أو القبض'),
                  items: const [
                    DropdownMenuItem(value: 'cash', child: Text('الكاش')),
                    DropdownMenuItem(
                        value: 'electronic', child: Text('إلكتروني')),
                  ],
                  onChanged:
                      busy ? null : (value) => setState(() => account = value),
                ),
              TextField(
                  controller: note,
                  enabled: !busy,
                  decoration: InputDecoration(
                      labelText: widget.reversal == null
                          ? 'ملاحظة (اختياري)'
                          : 'سبب الإلغاء')),
              const SizedBox(height: 8),
              Text(kind == WorkKind.reversal
                  ? 'تبقى الحركة في السجل مع مرجع الإلغاء.'
                  : kind.label),
              if (error?.contains('تشبه حركة') == true)
                CheckboxListTile(
                  value: confirmSimilar,
                  title: const Text('راجعت الحركة وأريد تسجيل حركة منفصلة'),
                  onChanged: busy
                      ? null
                      : (value) =>
                          setState(() => confirmSimilar = value ?? false),
                ),
              if (error != null)
                Text(error!,
                    style:
                        TextStyle(color: Theme.of(context).colorScheme.error)),
            ],
          )),
      actions: [
        TextButton(
            onPressed: busy ? null : () => Navigator.pop(context),
            child: const Text('رجوع')),
        FilledButton(onPressed: busy ? null : _save, child: const Text('حفظ')),
      ],
    );
  }
}

class _WorkHistory extends StatefulWidget {
  const _WorkHistory(this.app, {required this.onReverse, this.after});
  final AppState app;
  final Future<void> Function(BuildContext, String) onReverse;
  final DateTime? after;
  @override
  State<_WorkHistory> createState() => _WorkHistoryState();
}

class _WorkHistoryState extends State<_WorkHistory> {
  String query = '';
  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('سجل الحركات')),
        body: ListenableBuilder(
          listenable: widget.app,
          builder: (context, _) {
            final engine = widget.app.finance;
            final reversed = widget.app.smartWorkflow.reversed;
            final entries = [
              ...engine.query(),
              ...engine.excluded.where((tx) => reversed.contains(tx.rawId)),
            ].where((tx) {
              if (widget.after != null &&
                  tx.wall?.isAfter(widget.after!) != true) return false;
              final label =
                  workflowKind(tx.raw)?.label ?? finKindLabel(tx.kind);
              return '$label ${tx.month ?? ''} ${tx.name} ${tx.note}'
                  .contains(query);
            }).toList()
              ..sort((a, b) => (b.wall ??
                      DateTime.fromMillisecondsSinceEpoch(0))
                  .compareTo(a.wall ?? DateTime.fromMillisecondsSinceEpoch(0)));
            return Column(children: [
              TextField(
                  onChanged: (value) => setState(() => query = value.trim()),
                  decoration: const InputDecoration(
                      prefixIcon: Icon(Icons.search),
                      hintText: 'الاسم أو النوع أو الشهر')),
              Expanded(
                  child: ListView.builder(
                      itemCount: entries.length,
                      itemBuilder: (context, index) {
                        final tx = entries[index];
                        final kind = workflowKind(tx.raw);
                        return ListTile(
                          title: Text(
                              '${kind?.label ?? finKindLabel(tx.kind)}${reversed.contains(tx.rawId) ? ' · ملغاة' : ''}'),
                          subtitle: Text(
                              '${tx.month ?? 'تاريخ غير معروف'} · ${tx.raw['fundingAccount'] ?? '—'} · ${tx.note}'),
                          trailing:
                              Row(mainAxisSize: MainAxisSize.min, children: [
                            Text(_money(tx.amount)),
                            if (kind != null &&
                                kind != WorkKind.reversal &&
                                !reversed.contains(tx.rawId))
                              IconButton(
                                  tooltip: 'إلغاء موثق',
                                  icon: const Icon(Icons.undo),
                                  onPressed: () =>
                                      widget.onReverse(context, tx.rawId)),
                          ]),
                        );
                      })),
            ]);
          },
        ),
      );
}
