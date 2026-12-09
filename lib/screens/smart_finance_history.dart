part of 'smart_finance_screen.dart';

enum _Flow {
  incoming('مقبوض', Icons.south_west),
  outgoing('مدفوع', Icons.north_east),
  transfer('تحويل', Icons.swap_horiz),
  record('قيد', Icons.receipt_long_outlined),
  reversed('ملغاة', Icons.block);

  const _Flow(this.label, this.icon);
  final String label;
  final IconData icon;

  Color color(BuildContext context) => switch (this) {
        incoming => SemanticColors.of(context).ok,
        outgoing => SemanticColors.of(context).warn,
        transfer => Theme.of(context).colorScheme.primary,
        _ => Theme.of(context).colorScheme.onSurfaceVariant,
      };
}

_Flow _movementFlow(FinTx tx, {bool reversed = false}) {
  if (reversed) return _Flow.reversed;
  final kind = workflowKind(tx.raw);
  if (kind != null) {
    final (cash, electronic, portal) = SmartWorkflow.effect(tx.raw);
    if (kind == WorkKind.cashToElectronic ||
        kind == WorkKind.electronicToCash ||
        kind == WorkKind.topUp) {
      return _Flow.transfer;
    }
    if (cash + electronic > 0 || portal > 0) return _Flow.incoming;
    if (cash + electronic < 0) return _Flow.outgoing;
    return _Flow.record;
  }
  return switch (tx.kind) {
    FinKind.payment ||
    FinKind.cashActivation ||
    FinKind.archivedDebt ||
    FinKind.rebate =>
      _Flow.incoming,
    FinKind.expense || FinKind.activationCost => _Flow.outgoing,
    FinKind.portalFunding => _Flow.transfer,
    _ => _Flow.record,
  };
}

String _movementImpact(WorkKind kind, int? amount, String? account) {
  final source = switch (account) {
    'cash' => 'الكاش',
    'electronic' => 'الرصيد الإلكتروني',
    _ => 'الحساب الذي تختاره',
  };
  final effect = switch (kind) {
    WorkKind.reversal => 'تبقى الحركة في السجل مع مرجع الإلغاء.',
    WorkKind.planSalary ||
    WorkKind.planRent ||
    WorkKind.planPower =>
      'يسجّل الاستحقاق للشهر. يبقى رصيد الصندوق كما هو.',
    WorkKind.itemSale => 'يثبّت سعر البيع في سجل النواعم.',
    WorkKind.cashToElectronic => 'ينتقل المبلغ من الكاش إلى الإلكتروني.',
    WorkKind.electronicToCash => 'ينتقل المبلغ من الإلكتروني إلى الكاش.',
    WorkKind.topUp => Tr.p('ينتقل المبلغ من {0} إلى رصيد FTTH المتوقع.', [source]),
    WorkKind.ownerTopUp => 'يزيد رصيد FTTH المتوقع والتمويل المطلوب للمالك.',
    WorkKind.personalTopUp =>
      'يزيد رصيد FTTH المتوقع وتمويلك القابل للاسترداد.',
    WorkKind.ownerFunding ||
    WorkKind.personalFunding ||
    WorkKind.rebate ||
    WorkKind.itemReceipt =>
      Tr.p('يدخل المبلغ إلى {0}.', [source]),
    _ => Tr.p('يخرج المبلغ من {0}.', [source]),
  };
  return amount == null ? effect : '${_money(amount)} · $effect';
}

String _movementLabel(FinTx tx) =>
    workflowKind(tx.raw)?.label ?? finKindLabel(tx.kind);

String _movementNote(FinTx tx) =>
    [tx.name, tx.note].where((part) => part.trim().isNotEmpty).join(' · ');

enum _MovementSource {
  cash('كاش'),
  electronic('إلكتروني'),
  portal('بوابة FTTH'),
  owner('تمويل المالك'),
  personal('تمويل شخصي'),
  cashToElectronic('كاش ← إلكتروني'),
  electronicToCash('إلكتروني ← كاش'),
  unknown('غير مسجّل');

  const _MovementSource(this.label);
  final String label;
}

_MovementSource _movementSource(FinTx tx) => switch (workflowKind(tx.raw)) {
      WorkKind.cashToElectronic => _MovementSource.cashToElectronic,
      WorkKind.electronicToCash => _MovementSource.electronicToCash,
      WorkKind.ownerTopUp => _MovementSource.owner,
      WorkKind.personalTopUp => _MovementSource.personal,
      _ => switch (tx.raw['fundingAccount']) {
          'cash' => _MovementSource.cash,
          'electronic' || 'card' || 'zainCash' => _MovementSource.electronic,
          _ => tx.kind == FinKind.activationCost
              ? _MovementSource.portal
              : _MovementSource.unknown,
        },
    };

String _searchNumbers(String text) => text.replaceAllMapped(
      RegExp('[٠-٩۰-۹]'),
      (match) {
        final code = match[0]!.codeUnitAt(0);
        return (code - (code >= 0x06f0 ? 0x06f0 : 0x0660)).toString();
      },
    ).replaceAll(RegExp('[,٬]'), '');

class _MovementTile extends StatelessWidget {
  const _MovementTile(
      {required this.tx, required this.onTap, this.reversed = false});
  final FinTx tx;
  final VoidCallback onTap;
  final bool reversed;

  @override
  Widget build(BuildContext context) {
    final flow = _movementFlow(tx, reversed: reversed);
    final theme = Theme.of(context);
    return ListTile(
      dense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 6),
      leading: Tooltip(
        message: flow.label,
        child: Icon(flow.icon, size: 18, color: flow.color(context)),
      ),
      title: Text(_movementLabel(tx)),
      subtitle: Text(
          '${flow.label} · ${_movementSource(tx).label} · ${_date(tx.wall)}',
          maxLines: 2,
          overflow: TextOverflow.ellipsis),
      trailing: _Amount(tx.amount,
          style: theme.textTheme.labelLarge?.copyWith(
            color: flow.color(context),
            fontWeight: FontWeight.w700,
          )),
      onTap: onTap,
    );
  }
}

enum _HistoryColumn {
  date('التاريخ', 156),
  kind('نوع الحركة', 180),
  note('البيان', 150),
  source('المصدر', 104),
  amount('المبلغ', 115),
  details('التفاصيل', 80);

  const _HistoryColumn(this.label, this.width);
  final String label;
  final double width;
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
  final horizontal = ScrollController();
  final searchFocus = FocusNode();
  String query = '';
  String? type;
  _MovementSource? source;
  int? days;
  String? selected;
  var columns = _HistoryColumn.values.toList();
  final widths = <_HistoryColumn, double>{};
  var sort = _HistoryColumn.date;
  var ascending = false;

  (FinanceEngine, _HistoryColumn, bool)? _sortKey;
  var _sorted = <FinTx>[];

  List<FinTx> _orderedEntries(FinanceEngine engine, Set<String> reversed) {
    final key = (engine, sort, ascending);
    if (key != _sortKey) {
      _sorted = [
        ...engine.txs,
        ...engine.excluded.where((tx) => reversed.contains(tx.rawId)),
      ]..sort((a, b) => ascending ? _compare(a, b) : _compare(b, a));
      _sortKey = key;
    }
    return _sorted;
  }

  @override
  void dispose() {
    horizontal.dispose();
    searchFocus.dispose();
    super.dispose();
  }

  int _compare(FinTx a, FinTx b) => switch (sort) {
        _HistoryColumn.date =>
          (a.wall ?? DateTime(1970)).compareTo(b.wall ?? DateTime(1970)),
        _HistoryColumn.kind => _movementLabel(a).compareTo(_movementLabel(b)),
        _HistoryColumn.note => _movementNote(a).compareTo(_movementNote(b)),
        _HistoryColumn.source =>
          _movementSource(a).label.compareTo(_movementSource(b).label),
        _HistoryColumn.amount => a.amount.compareTo(b.amount),
        _HistoryColumn.details => 0,
      };

  Future<void> _configureColumns() async {
    final order = columns.toList();
    final draft = {...widths};
    final apply = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, change) => AlertDialog(
          title: Text(Tr.t('أعمدة سجل الحركات')),
          scrollable: true,
          content: SizedBox(
            width: 490,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final (index, column) in order.indexed)
                  Row(children: [
                    SizedBox(width: 84, child: Text(column.label)),
                    Expanded(
                        child: Slider(
                      min: 76,
                      max: 276,
                      divisions: 50,
                      value: (draft[column] ?? column.width).clamp(76, 276),
                      label: (draft[column] ?? column.width).round().toString(),
                      semanticFormatterCallback: (value) =>
                          '${column.label} · ${value.round()}',
                      onChanged: (value) => change(() => draft[column] = value),
                    )),
                    IconButton(
                      tooltip: Tr.p('تقديم {0}', [column.label]),
                      onPressed: index == 0
                          ? null
                          : () => change(() {
                                order.removeAt(index);
                                order.insert(index - 1, column);
                              }),
                      icon: const Icon(Icons.arrow_upward, size: 17),
                    ),
                    IconButton(
                      tooltip: Tr.p('تأخير {0}', [column.label]),
                      onPressed: index == order.length - 1
                          ? null
                          : () => change(() {
                                order.removeAt(index);
                                order.insert(index + 1, column);
                              }),
                      icon: const Icon(Icons.arrow_downward, size: 17),
                    ),
                  ]),
              ],
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: Text(Tr.t('إلغاء'))),
            TextButton(
                onPressed: () => change(() {
                      order
                        ..clear()
                        ..addAll(_HistoryColumn.values);
                      draft.clear();
                    }),
                child: Text(Tr.t('استعادة الافتراضي'))),
            FilledButton(
                onPressed: () => Navigator.of(context).pop(true),
                child: Text(Tr.t('تطبيق'))),
          ],
        ),
      ),
    );
    if (apply != true || !mounted) return;
    setState(() {
      columns = order;
      widths
        ..clear()
        ..addAll(draft);
    });
  }

  List<Widget> _detailsContent(FinTx tx, {required bool reversed}) {
    final flow = _movementFlow(tx, reversed: reversed);
    final kind = workflowKind(tx.raw);
    return [
      _Amount(tx.amount, style: Theme.of(context).textTheme.headlineSmall),
      Text('${flow.label} · ${_movementSource(tx).label}'),
      Text(Tr.p('{0} · بغداد', [_date(tx.wall)])),
      if (tx.name.isNotEmpty) Text(tx.name),
      if (tx.note.isNotEmpty) Text(tx.note),
      if (tx.category.isNotEmpty) Text(tx.category),
      if (kind != null && kind != WorkKind.reversal && !reversed)
        TextButton.icon(
          onPressed: () => widget.onReverse(context, tx.rawId),
          icon: const Icon(Icons.undo, size: 17),
          label: Text(Tr.t('إلغاء موثق')),
        ),
    ];
  }

  void _openDetails(FinTx tx, {required bool reversed, required bool panel}) {
    if (panel) {
      setState(() => selected = tx.uid);
    } else {
      _details(context, _movementLabel(tx), Icons.receipt_long_outlined,
          children: _detailsContent(tx, reversed: reversed));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Directionality(
      textDirection: TextDirection.rtl,
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.keyF, control: true):
              searchFocus.requestFocus,
        },
        child: Scaffold(
          appBar: AppBar(title: Text(Tr.t('سجل الحركات'))),
          body: SafeArea(
            top: false,
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1580),
                child: ListenableBuilder(
                  listenable: widget.app,
                  builder: (context, _) {
                    final finance = widget.app.finance;
                    final reversed = widget.app.smartWorkflow.reversed;
                    bool cancelled(FinTx entry) =>
                        reversed.contains(entry.rawId);
                    final cutoff = days == null
                        ? null
                        : BaghdadTime.startOfDay(BaghdadTime.nowWall())
                            .subtract(Duration(days: days! - 1));
                    final needle = _searchNumbers(query.trim().toLowerCase());
                    final entries =
                        _orderedEntries(finance, reversed).where((tx) {
                      final date = tx.wall;
                      if (widget.after != null &&
                          date?.isAfter(widget.after!) != true) return false;
                      if (cutoff != null &&
                          (date == null || date.isBefore(cutoff))) return false;
                      if (type != null &&
                          _movementFlow(tx, reversed: cancelled(tx)).name !=
                              type &&
                          _movementLabel(tx) != type) return false;
                      if (source != null && _movementSource(tx) != source)
                        return false;
                      if (needle.isEmpty) return true;
                      return _searchNumbers(
                        '${_movementLabel(tx)} ${tx.name} ${tx.note} ${tx.month ?? ''} ${tx.amount.toStringAsFixed(0)}'
                            .toLowerCase(),
                      ).contains(needle);
                    }).toList();
                    return LayoutBuilder(builder: (context, size) {
                      final table = theme.platform == TargetPlatform.windows &&
                          size.maxWidth >= 740;
                      final panel = table && size.maxWidth >= 1000;
                      final current =
                          entries.where((tx) => tx.uid == selected).firstOrNull;
                      return Padding(
                        padding: const EdgeInsets.fromLTRB(14, 6, 14, 14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Theme(
                              data: financeFormTheme(context),
                              child: TextField(
                                focusNode: searchFocus,
                                onChanged: (value) =>
                                    setState(() => query = value),
                                decoration: InputDecoration(
                                  prefixIcon: Icon(Icons.search, size: 19),
                                  hintText: Tr.t('اسم المشترك أو الحركة أو المبلغ'),
                                ),
                              ),
                            ),
                            const SizedBox(height: 5),
                            Wrap(
                              spacing: 7,
                              runSpacing: 2,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                _filter<String>(
                                    'النوع',
                                    type,
                                    {
                                      for (final entry in _Flow.values)
                                        entry.name: entry.label,
                                      for (final entry in WorkKind.values)
                                        entry.label: entry.label,
                                      for (final entry in FinKind.values)
                                        finKindLabel(entry):
                                            finKindLabel(entry),
                                    },
                                    (value) => setState(() => type = value)),
                                _filter<int>(
                                    'التاريخ',
                                    days,
                                    {
                                      7: 'آخر 7 أيام',
                                      30: 'آخر 30 يوماً',
                                      90: 'آخر 90 يوماً'
                                    },
                                    (value) => setState(() => days = value)),
                                _filter<_MovementSource>(
                                    'المصدر',
                                    source,
                                    {
                                      for (final entry
                                          in _MovementSource.values)
                                        entry: entry.label,
                                    },
                                    (value) => setState(() => source = value)),
                                if (table)
                                  TextButton.icon(
                                    onPressed: _configureColumns,
                                    icon: const Icon(Icons.view_column_outlined,
                                        size: 17),
                                    label: Text(Tr.t('الأعمدة')),
                                  ),
                              ],
                            ),
                            if (entries.isEmpty)
                              Expanded(
                                  child:
                                      Center(child: Text(Tr.t('ماكو حركات مطابقة'))))
                            else if (table)
                              Expanded(
                                  child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Expanded(
                                      child: _table(entries, cancelled, panel)),
                                  if (panel) ...[
                                    const SizedBox(width: 12),
                                    SizedBox(
                                      width: 240,
                                      child: SingleChildScrollView(
                                        child: FinanceSurface(
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            spacing: 8,
                                            children: [
                                              Text(Tr.t('تفاصيل الحركة'),
                                                  style: theme
                                                      .textTheme.titleMedium),
                                              if (current == null)
                                                const Text(
                                                    'حدّد حركة من الجدول.')
                                              else ...[
                                                Text(_movementLabel(current)),
                                                ..._detailsContent(current,
                                                    reversed:
                                                        cancelled(current)),
                                              ],
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              ))
                            else
                              Expanded(
                                child: Material(
                                  color: theme.colorScheme.surface,
                                  borderRadius: BorderRadius.circular(16),
                                  clipBehavior: Clip.antiAlias,
                                  child: ListView.separated(
                                    keyboardDismissBehavior:
                                        ScrollViewKeyboardDismissBehavior
                                            .onDrag,
                                    itemCount: entries.length,
                                    separatorBuilder: (_, index) =>
                                        const Divider(
                                            height: 1,
                                            indent: 10,
                                            endIndent: 10),
                                    itemBuilder: (context, index) {
                                      final tx = entries[index];
                                      return _MovementTile(
                                        tx: tx,
                                        reversed: cancelled(tx),
                                        onTap: () => _openDetails(tx,
                                            reversed: cancelled(tx),
                                            panel: false),
                                      );
                                    },
                                  ),
                                ),
                              ),
                          ],
                        ),
                      );
                    });
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _filter<T>(String label, T? value, Map<T, String> options,
          ValueChanged<T?> change) =>
      PopupMenuButton<int>(
        tooltip: label,
        onSelected: (index) =>
            change(index == 0 ? null : options.keys.elementAt(index - 1)),
        itemBuilder: (_) => [
          PopupMenuItem(value: 0, child: Text(Tr.t('الكل'))),
          for (final (index, item) in options.values.indexed)
            PopupMenuItem(value: index + 1, child: Text(item)),
        ],
        child: Chip(
          label: Text(value == null ? label : options[value]!),
          avatar: const Icon(Icons.expand_more, size: 16),
          side: BorderSide.none,
          visualDensity: VisualDensity.compact,
        ),
      );

  Widget _table(
      List<FinTx> entries, bool Function(FinTx) cancelled, bool panel) {
    final theme = Theme.of(context);
    return LayoutBuilder(builder: (context, bounds) {
      final total = columns.fold<double>(
          0, (sum, column) => sum + (widths[column] ?? column.width));
      final extra = ((bounds.maxWidth - total) / columns.length)
          .clamp(0.0, double.infinity);
      Widget cell(_HistoryColumn column, Widget child) => SizedBox(
            width: (widths[column] ?? column.width) + extra,
            child: Padding(
              padding: const EdgeInsetsDirectional.only(start: 8, end: 4),
              child: child,
            ),
          );
      return Material(
        color: theme.colorScheme.surface,
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: Scrollbar(
          controller: horizontal,
          thumbVisibility: total > bounds.maxWidth,
          child: SingleChildScrollView(
            controller: horizontal,
            scrollDirection: Axis.horizontal,
            child: SizedBox(
              width: total + extra * columns.length,
              child: Column(
                children: [
                  SizedBox(
                    height: 46,
                    child: Row(children: [
                      for (final column in columns)
                        cell(
                          column,
                          column == _HistoryColumn.details
                              ? Text(column.label,
                                  style: theme.textTheme.labelMedium)
                              : TextButton(
                                  style: TextButton.styleFrom(
                                      padding: const EdgeInsets.all(4),
                                      alignment:
                                          AlignmentDirectional.centerStart),
                                  onPressed: () => setState(() {
                                    ascending =
                                        sort == column ? !ascending : true;
                                    sort = column;
                                  }),
                                  child: Row(children: [
                                    Expanded(
                                        child: Text(column.label,
                                            overflow: TextOverflow.ellipsis)),
                                    if (sort == column)
                                      Icon(
                                          ascending
                                              ? Icons.arrow_upward
                                              : Icons.arrow_downward,
                                          size: 13),
                                  ]),
                                ),
                        ),
                    ]),
                  ),
                  const Divider(height: 1),
                  Expanded(
                    child: ListView.separated(
                      primary: false,
                      itemCount: entries.length,
                      separatorBuilder: (_, index) =>
                          const Divider(height: 1, indent: 8, endIndent: 8),
                      itemBuilder: (context, index) {
                        final tx = entries[index];
                        final flow = _movementFlow(tx, reversed: cancelled(tx));
                        void open() => _openDetails(tx,
                            reversed: cancelled(tx), panel: panel);
                        return InkWell(
                          key: ValueKey(tx.uid),
                          onTap: open,
                          child: Ink(
                            color: tx.uid == selected
                                ? theme.colorScheme.primary
                                    .withValues(alpha: .10)
                                : null,
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(minHeight: 44),
                              child: Row(children: [
                                for (final column in columns)
                                  cell(
                                      column,
                                      switch (column) {
                                        _HistoryColumn.date => Text(
                                            _date(tx.wall),
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis),
                                        _HistoryColumn.kind => Row(children: [
                                            Tooltip(
                                                message: flow.label,
                                                child: Icon(flow.icon,
                                                    size: 15,
                                                    color:
                                                        flow.color(context))),
                                            const SizedBox(width: 4),
                                            Expanded(
                                                child: Text(_movementLabel(tx),
                                                    maxLines: 2,
                                                    overflow:
                                                        TextOverflow.ellipsis)),
                                          ]),
                                        _HistoryColumn.note => Text(
                                            _movementNote(tx).isEmpty
                                                ? '—'
                                                : _movementNote(tx),
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis),
                                        _HistoryColumn.source => Text(
                                            _movementSource(tx).label,
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis),
                                        _HistoryColumn.amount => _Amount(
                                            tx.amount,
                                            style: theme.textTheme.labelLarge
                                                ?.copyWith(
                                              color: flow.color(context),
                                            )),
                                        _HistoryColumn.details => IconButton(
                                            tooltip: Tr.t('عرض التفاصيل'),
                                            onPressed: open,
                                            icon: const Icon(
                                                Icons.arrow_forward_ios,
                                                size: 14)),
                                      }),
                              ]),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    });
  }
}
