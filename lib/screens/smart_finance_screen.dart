import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart' hide TextDirection;

import '../services/app_state.dart';
import '../services/finance/finance_ids.dart';
import '../services/finance/inventory_review.dart';
import '../services/finance/finance_time.dart';
import '../services/finance/finance_engine.dart';
import '../services/finance/owner_reconciliation.dart';
import '../services/finance/smart_workflow.dart';
import '../widgets/smart_amount_field.dart';
import '../widgets/finance_surface.dart';
import '../core/semantic_colors.dart';
import 'owner_ledger_screen.dart';

part 'smart_finance_history.dart';

String _money(num? amount) => amount == null
    ? 'غير مسجّل'
    : '${NumberFormat('#,##0', 'en').format(amount)} د.ع';

class SmartFinanceScreen extends StatelessWidget {
  const SmartFinanceScreen({super.key, this.state});
  final AppState? state;

  @override
  Widget build(BuildContext context) {
    final app = state ?? AppState.i;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('المالية'),
          titleTextStyle: theme.textTheme.titleLarge?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        body: SafeArea(
          top: false,
          child: ListenableBuilder(
            listenable: app,
            builder: (context, _) {
              final work = app.smartWorkflow;
              final now = BaghdadTime.monthKey(BaghdadTime.nowWall());
              final month = work.months[now];
              final saved = app.ownerMatches.firstOrNull;
              final last = saved?['reset'] == true ? null : saved;
              final lastCount =
                  BaghdadTime.parse(last?['measuredAt'] ?? last?['at']);
              final actual = readBoxAmounts(last?['actual']);
              final expected = app.ownerExpectedBalances;
              final review = InventoryReview.build(
                  match: last, finance: app.finance, workflow: work);
              final net = month?.complete == true ? month!.net : null;
              final shortage = review.variance;
              final varianceColor = switch (shortage) {
                final double value when value < 0 =>
                  SemanticColors.of(context).bad,
                final double value when value > 0 =>
                  SemanticColors.of(context).warn,
                0 => SemanticColors.of(context).ok,
                _ => null,
              };

              void history({DateTime? after}) {
                Navigator.of(context).push(MaterialPageRoute<void>(
                  builder: (_) => _WorkHistory(
                    app,
                    after: after,
                    onReverse: (context, id) =>
                        _add(context, app, reversal: id),
                  ),
                ));
              }

              final reviewDetails = () => _details(
                    context,
                    'تفاصيل الجرد',
                    Icons.fact_check_outlined,
                    children: [
                      _line('آخر جرد · بغداد', _date(lastCount)),
                      _line('نقد فعلي / متوقع',
                          '${_money(actual[BoxAccount.cash])} / ${_money(expected[BoxAccount.cash])}'),
                      _line('إلكتروني فعلي / متوقع',
                          '${_money(actual[BoxAccount.electronic])} / ${_money(expected[BoxAccount.electronic])}'),
                      _line('الفرق وقت الجرد', _varianceText(review.variance)),
                      if (review.clues.isNotEmpty)
                        ExpansionTile(
                          tilePadding: EdgeInsets.zero,
                          shape: const Border(),
                          collapsedShape: const Border(),
                          title: const Text('أسباب محتملة للمراجعة'),
                          children: [
                            for (final clue in review.clues)
                              ListTile(
                                dense: true,
                                contentPadding: EdgeInsets.zero,
                                leading:
                                    const Icon(Icons.info_outline, size: 16),
                                title: Text(_clueText(clue)),
                              ),
                          ],
                        ),
                      if (lastCount != null)
                        TextButton.icon(
                          onPressed: () => history(after: lastCount),
                          icon: const Icon(Icons.history, size: 18),
                          label: const Text('عرض الحركات بعد الجرد'),
                        ),
                    ],
                  );

              final summary = Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  FinanceSurface(
                    color: Color.alphaBlend(
                        scheme.primary.withValues(alpha: .13), scheme.surface),
                    onTap: reviewDetails,
                    padding: const EdgeInsets.fromLTRB(18, 15, 18, 17),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(children: [
                          _FinanceIcon(Icons.account_balance_wallet_outlined),
                          const SizedBox(width: 10),
                          Expanded(
                              child: Text('الفلوس المتوفرة عندي',
                                  style: theme.textTheme.titleSmall)),
                          const Icon(Icons.arrow_forward_ios, size: 12),
                        ]),
                        const SizedBox(height: 10),
                        _Amount(
                          confirmedLiquidAssets(actual),
                          style: theme.textTheme.headlineMedium?.copyWith(
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        Text(
                          lastCount == null
                              ? 'ماكو جرد محفوظ بعد'
                              : 'فعلي · ${_date(lastCount)} · بغداد',
                          style: theme.textTheme.bodySmall,
                        ),
                        Divider(
                            height: 22,
                            color: scheme.onSurface.withValues(alpha: .10)),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                                child:
                                    _Metric('الكاش', actual[BoxAccount.cash])),
                            const SizedBox(width: 8),
                            Expanded(
                                child: _Metric('الإلكتروني',
                                    actual[BoxAccount.electronic])),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                                child: _Metric('المتوقع حالياً',
                                    confirmedLiquidAssets(expected))),
                            const SizedBox(width: 8),
                            Expanded(
                                child: _Metric(
                                    switch (review.variance) {
                                      final double value when value < 0 =>
                                        'نقص وقت الجرد',
                                      final double value when value > 0 =>
                                        'زيادة وقت الجرد',
                                      _ => 'فرق الجرد',
                                    },
                                    review.variance?.abs(),
                                    color: varianceColor)),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                          child: _BalanceTile(
                        'مستحقاتي الشخصية',
                        work.personalDue,
                        Icons.person_outline,
                        onTap: () => _details(
                            context, 'مستحقاتي الشخصية', Icons.person_outline,
                            children: [
                              const Text(
                                  'هذه مستحقات لك، وقد تختلف عن الفلوس الموجودة بالصندوق.'),
                              _line(
                                  'الراتب المستحق',
                                  _money(work.months.values.fold<int>(0,
                                      (total, month) => total + month.salary))),
                              _line(
                                  'الراتب المدفوع',
                                  _money(work.months.values.fold<int>(
                                      0,
                                      (total, month) =>
                                          total + month.salaryPaid))),
                              _line('الراتب المتبقي', _money(work.salaryDue)),
                              _line('أرباح النواعم المقبوضة',
                                  _money(work.profitReceived)),
                              _line(
                                  'الأرباح المستلمة', _money(work.profitPaid)),
                              _line('التمويل القابل للاسترداد',
                                  _money(work.personalRecoverable)),
                            ]),
                      )),
                      const SizedBox(width: 10),
                      Expanded(
                          child: _BalanceTile(
                        'المطلوب للمالك',
                        app.ownerSummary.totalDue +
                            work.ownerCapitalDelta +
                            work.ownerRebateDue,
                        Icons.account_balance_outlined,
                        onTap: () => _details(context, 'المطلوب للمالك',
                            Icons.account_balance_outlined,
                            children: [
                              _line('الدفتر السابق',
                                  _money(app.ownerSummary.totalDue)),
                              _line('صافي رأس المال من الحركات الجديدة',
                                  _money(work.ownerCapitalDelta)),
                              _line(
                                  'راجع المالك غير المسلّم من الحركات الجديدة',
                                  _money(work.ownerRebateDue)),
                              TextButton(
                                onPressed: () => Navigator.of(context)
                                    .push(MaterialPageRoute<void>(
                                  builder: (_) => OwnerLedgerScreen(state: app),
                                )),
                                child: const Text('فتح دفتر المالك والصندوق'),
                              ),
                            ]),
                      )),
                    ],
                  ),
                ],
              );

              final actions = Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  FilledButton.icon(
                    onPressed: () => _add(context, app),
                    icon: const Icon(Icons.add, size: 20),
                    label: const Text('إضافة حركة مالية'),
                    style:
                        FilledButton.styleFrom(minimumSize: const Size(0, 48)),
                  ),
                  const SizedBox(height: 7),
                  Row(children: [
                    Expanded(
                        child: FilledButton.tonalIcon(
                      onPressed: () =>
                          Navigator.of(context).push(MaterialPageRoute<void>(
                        builder: (_) =>
                            OwnerLedgerScreen(state: app, countOnly: true),
                      )),
                      icon: const Icon(Icons.fact_check_outlined, size: 17),
                      label: const Text('جرد الفلوس'),
                    )),
                    const SizedBox(width: 8),
                    Expanded(
                        child: FilledButton.tonalIcon(
                      onPressed: history,
                      icon: const Icon(Icons.history, size: 17),
                      label: const Text('سجل الحركات'),
                    )),
                  ]),
                ],
              );

              final breakdown = Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('الحسابات',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      )),
                  const SizedBox(height: 7),
                  FinanceSurface(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                    child: Column(children: [
                      _SummaryRow(
                        'صافي راجع الشركة',
                        Icons.receipt_long_outlined,
                        net == null
                            ? 'غير مكتمل'
                            : net < 0
                                ? 'عجز ${_money(-net)}'
                                : _money(net),
                        onTap: () => _details(
                            context,
                            'راجع الشركة واستقطاعاته',
                            Icons.receipt_long_outlined,
                            children: [
                              if (net == null)
                                const Text(
                                    'سجّل الراجع وحدّد الراتب والإيجار والكهرباء، حتى لو كان أحدها صفراً'),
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
                              _line('مجموع الاستقطاعات',
                                  _money(month?.deductions)),
                            ]),
                      ),
                      _SummaryRow(
                        'ديون الاشتراك',
                        Icons.groups_outlined,
                        _money(app.totalDebt),
                        onTap: () => _details(
                          context,
                          'ديون الاشتراك',
                          Icons.groups_outlined,
                          children: [
                            _line('إجمالي الدين غير المسدّد',
                                _money(app.totalDebt)),
                            _line('منه ديون مؤرشفة متبقية',
                                _money(app.ownerArchivedDebt)),
                          ],
                        ),
                      ),
                      _SummaryRow(
                        'النواعم غير المسددة',
                        Icons.inventory_2_outlined,
                        _money(work.itemDebt),
                        onTap: () => _details(context, 'النواعم غير المسددة',
                            Icons.inventory_2_outlined,
                            children: [
                              _line('تكلفة غير مستردة',
                                  _money(work.itemCostOutstanding)),
                              for (final item in work.items.values)
                                _line(
                                    item.name,
                                    item.price == null
                                        ? 'سعر البيع غير محدد'
                                        : 'متبقي ${_money(item.remaining)}'),
                            ]),
                      ),
                      _SummaryRow(
                        'رصيد FTTH',
                        Icons.router_outlined,
                        _money(app.balance),
                        onTap: () => _details(
                            context, 'رصيد FTTH', Icons.router_outlined,
                            children: [
                              _line('الرصيد من البوابة', _money(app.balance)),
                              _line(
                                  'آخر تحديث للبوابة',
                                  _date(app.lastRefreshAt == null
                                      ? null
                                      : BaghdadTime.fromInstant(
                                          app.lastRefreshAt!))),
                            ]),
                      ),
                    ]),
                  ),
                ],
              );
              final alerts = <(String, VoidCallback)>[
                if (review.variance != null && review.variance != 0)
                  ('فرق في آخر جرد يحتاج مراجعة', reviewDetails),
                if (work.itemCostOutstanding > 0)
                  (
                    'تكلفة نواعم لم تستردها: ${_money(work.itemCostOutstanding)}',
                    () => _add(context, app, initial: WorkKind.itemReceipt)
                  ),
                if (work.personalRecoverable > 0)
                  (
                    'تمويل شخصي قابل للاسترجاع: ${_money(work.personalRecoverable)}',
                    () => _add(context, app, initial: WorkKind.refund)
                  ),
                if (month != null && month.rent > month.rentPaid)
                  (
                    'باقي إيجار هذا الشهر: ${_money(month.rent - month.rentPaid)}',
                    () => _add(context, app, initial: WorkKind.rent)
                  ),
              ];
              final attention = alerts.isEmpty
                  ? null
                  : FinanceSurface(
                      color: Color.alphaBlend(
                          scheme.primary.withValues(alpha: .07),
                          scheme.surface),
                      padding: EdgeInsets.zero,
                      child: _SummaryRow(
                        alerts.first.$1,
                        Icons.notifications_none_outlined,
                        alerts.length == 1 ? '' : '${alerts.length}',
                        onTap: alerts.length == 1
                            ? alerts.first.$2
                            : () => _details(
                                  context,
                                  'تنبيهات مالية',
                                  Icons.notifications_none_outlined,
                                  children: [
                                    for (final (label, open) in alerts)
                                      ListTile(
                                        contentPadding: EdgeInsets.zero,
                                        title: Text(label),
                                        trailing: const Icon(
                                            Icons.arrow_forward_ios,
                                            size: 12),
                                        onTap: open,
                                      ),
                                  ],
                                ),
                      ),
                    );
              return LayoutBuilder(builder: (context, constraints) {
                final wide = constraints.maxWidth >= 820;
                return ListView(
                  key: const PageStorageKey('smart-finance-overview-scroll'),
                  padding: EdgeInsets.fromLTRB(
                      wide ? 28 : 16, 8, wide ? 28 : 16, 24),
                  children: [
                    Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 1140),
                        child: wide
                            ? Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                    Expanded(
                                      flex: 6,
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.stretch,
                                        children: [
                                          summary,
                                          const SizedBox(height: 12),
                                          breakdown
                                        ],
                                      ),
                                    ),
                                    const SizedBox(width: 20),
                                    Expanded(
                                        flex: 5,
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.stretch,
                                          children: [
                                            actions,
                                            const SizedBox(height: 12),
                                            _recentMovements(app,
                                                onOpen: history),
                                            if (attention != null) ...[
                                              const SizedBox(height: 12),
                                              attention
                                            ],
                                          ],
                                        )),
                                  ])
                            : Column(children: [
                                summary,
                                const SizedBox(height: 10),
                                actions,
                                if (attention != null) ...[
                                  const SizedBox(height: 8),
                                  attention
                                ],
                                const SizedBox(height: 13),
                                breakdown,
                              ]),
                      ),
                    ),
                  ],
                );
              });
            },
          ),
        ),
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

  Widget _line(String title, String amount) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 7),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: Text(title)),
            const SizedBox(width: 10),
            Flexible(
                child: Text(amount,
                    style: const TextStyle(fontWeight: FontWeight.w700))),
          ],
        ),
      );
}

String _date(DateTime? at) => financeDateTime(at);

String _varianceText(num? amount) => switch (amount) {
      final num value when value < 0 => 'نقص · ${_money(-value)}',
      final num value when value > 0 => 'زيادة · ${_money(value)}',
      0 => 'متطابق',
      _ => 'غير مكتمل',
    };

Widget _recentMovements(AppState app, {required VoidCallback onOpen}) {
  final latest = <FinTx>[];
  for (final tx in app.finance.txs) {
    if (tx.wall == null) continue;
    final position =
        latest.indexWhere((entry) => !tx.wall!.isBefore(entry.wall!));
    if (position >= 0) {
      latest.insert(position, tx);
    } else if (latest.length < 3) {
      latest.add(tx);
    }
    if (latest.length > 3) latest.removeLast();
  }
  return FinanceSurface(
    padding: const EdgeInsets.fromLTRB(10, 4, 10, 6),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListTile(
          dense: true,
          title: const Text('آخر الحركات'),
          trailing: const Icon(Icons.arrow_forward_ios, size: 12),
          onTap: onOpen,
        ),
        if (latest.isEmpty)
          const Padding(
            padding: EdgeInsets.all(10),
            child: Text('ماكو حركات مسجّلة'),
          )
        else
          for (final tx in latest) _MovementTile(tx: tx, onTap: onOpen),
      ],
    ),
  );
}

class _FinanceIcon extends StatelessWidget {
  const _FinanceIcon(this.icon);
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: scheme.primary.withValues(alpha: .11),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Padding(
        padding: const EdgeInsets.all(7),
        child: Icon(icon, size: 17, color: scheme.primary),
      ),
    );
  }
}

class _Amount extends StatelessWidget {
  const _Amount(this.amount, {this.style});
  final num? amount;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) => Text(
        _money(amount),
        style:
            style?.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
        textDirection: amount == null ? TextDirection.rtl : TextDirection.ltr,
      );
}

class _Metric extends StatelessWidget {
  const _Metric(this.label, this.amount, {this.color});
  final String label;
  final num? amount;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: theme.textTheme.bodySmall),
        _Amount(amount,
            style: theme.textTheme.titleSmall?.copyWith(
              color: color,
              fontWeight: FontWeight.w700,
            )),
      ],
    );
  }
}

class _BalanceTile extends StatelessWidget {
  const _BalanceTile(this.title, this.amount, this.icon, {required this.onTap});
  final String title;
  final num amount;
  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => FinanceSurface(
        onTap: onTap,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
        child: Row(
          children: [
            _FinanceIcon(icon),
            const SizedBox(width: 8),
            Expanded(child: _Metric(title, amount)),
          ],
        ),
      );
}

class _SummaryRow extends StatelessWidget {
  const _SummaryRow(this.label, this.icon, this.value, {this.onTap});
  final String label, value;
  final IconData icon;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListTile(
      dense: true,
      minLeadingWidth: 32,
      minVerticalPadding: 6,
      contentPadding: const EdgeInsets.symmetric(horizontal: 10),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      leading: _FinanceIcon(icon),
      title: Text(label, style: theme.textTheme.bodyMedium),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (value.isNotEmpty)
            Text(value,
                textDirection: value.codeUnitAt(0) <= 57
                    ? TextDirection.ltr
                    : TextDirection.rtl,
                style: theme.textTheme.labelLarge?.copyWith(
                  fontWeight: FontWeight.w700,
                )),
          const SizedBox(width: 8),
          if (onTap != null)
            const Icon(Icons.arrow_forward_ios, size: 12)
          else
            const SizedBox(width: 12),
        ],
      ),
      onTap: onTap,
    );
  }
}

Future<void> _details(
  BuildContext context,
  String title,
  IconData icon, {
  required List<Widget> children,
}) =>
    showSmartAmountDialog<void>(
      context: context,
      builder: (context) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          insetPadding:
              const EdgeInsets.symmetric(horizontal: 18, vertical: 24),
          title: Row(children: [
            _FinanceIcon(icon),
            const SizedBox(width: 10),
            Expanded(child: Text(title)),
          ]),
          scrollable: true,
          content: SizedBox(
            width: 430,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: children,
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('تم'),
            ),
          ],
        ),
      ),
    );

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
    final theme = Theme.of(context);
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Theme(
        data: financeFormTheme(context),
        child: AlertDialog(
          insetPadding:
              const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
          titlePadding: const EdgeInsets.fromLTRB(20, 19, 20, 12),
          contentPadding: const EdgeInsets.symmetric(horizontal: 20),
          actionsPadding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
          title: Row(children: [
            _FinanceIcon(widget.reversal == null ? Icons.add : Icons.undo),
            const SizedBox(width: 10),
            Expanded(
                child: Text(widget.reversal == null
                    ? 'إضافة حركة مالية'
                    : 'إلغاء حركة')),
          ]),
          scrollable: true,
          content: SizedBox(
              width: 470,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 7,
                children: [
                  if (widget.reversal == null)
                    DropdownButtonFormField<WorkKind>(
                      initialValue: kind,
                      isExpanded: true,
                      decoration:
                          const InputDecoration(labelText: 'نوع الحركة'),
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
                      decoration: const InputDecoration(
                          labelText: 'عملية النواعم الأصلية'),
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
                        decoration:
                            const InputDecoration(labelText: 'اسم المادة')),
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
                            labelText:
                                'الجزء من رأس المال، والباقي من الراجع')),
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
                      decoration:
                          const InputDecoration(labelText: 'تصنيف الصرفية'),
                      items: [
                        for (final entry in WorkExpenseCategory.values)
                          DropdownMenuItem(
                              value: entry, child: Text(entry.label)),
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
                      decoration: const InputDecoration(
                          labelText: 'طريقة الدفع أو القبض'),
                      items: const [
                        DropdownMenuItem(value: 'cash', child: Text('الكاش')),
                        DropdownMenuItem(
                            value: 'electronic', child: Text('إلكتروني')),
                      ],
                      onChanged: busy
                          ? null
                          : (value) => setState(() => account = value),
                    ),
                  TextField(
                      controller: note,
                      enabled: !busy,
                      decoration: InputDecoration(
                          labelText: widget.reversal == null
                              ? 'ملاحظة (اختياري)'
                              : 'سبب الإلغاء')),
                  ListenableBuilder(
                    listenable: amount,
                    builder: (context, _) {
                      final value = amount.dinars;
                      final impact = _movementImpact(kind, value, account);
                      return FinanceSurface(
                        color: theme.colorScheme.primary.withValues(alpha: .08),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 7),
                        child: Text(impact, style: theme.textTheme.bodySmall),
                      );
                    },
                  ),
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
                        style: TextStyle(color: theme.colorScheme.error)),
                ],
              )),
          actions: [
            TextButton(
                onPressed: busy ? null : () => Navigator.pop(context),
                child: const Text('رجوع')),
            FilledButton.icon(
              onPressed: busy ? null : _save,
              icon: const Icon(Icons.check, size: 16),
              label: Text(busy ? 'جارٍ الحفظ…' : 'حفظ'),
            ),
          ],
        ),
      ),
    );
  }
}
