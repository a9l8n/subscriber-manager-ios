import 'package:flutter/material.dart';
import '../core/i18n.dart';
import 'package:intl/intl.dart';

import '../services/app_state.dart';
import '../services/finance/finance_engine.dart';
import '../services/finance/finance_time.dart';
import 'finance_audit_screen.dart';

enum FinPeriod { today, week, cycle, month, pick, all }

String finPeriodLabel(FinPeriod p) => switch (p) {
      FinPeriod.today => 'اليوم',
      FinPeriod.week => '7 أيام',
      FinPeriod.cycle => 'الدورة',
      FinPeriod.month => 'الشهر',
      FinPeriod.pick => 'دورة محددة',
      FinPeriod.all => 'الكل',
    };

FinRange finRangeOf(FinPeriod p) => switch (p) {
      FinPeriod.today => FinRange.inOpenCycle(FinRange.today()),
      FinPeriod.week => FinRange.inOpenCycle(FinRange.week()),
      FinPeriod.cycle => FinRange.cycle(),
      FinPeriod.month => FinRange.inOpenCycle(FinRange.month()),
      FinPeriod.pick => FinRange.cycle(), // يُستبدل بالدورة المختارة داخل الشاشة
      FinPeriod.all => FinRange.all,
    };

/// أنواع جاهزة للمبالغ الشائعة.
const Set<FinKind> finIncomeKinds = {FinKind.payment, FinKind.cashActivation};

/// يلفّ أي مبلغ بحيث يفتح ضغطه الحركات التي تكوّنه (من المحرك الموحّد نفسه).
class FinanceTap extends StatelessWidget {
  const FinanceTap({
    super.key,
    required this.child,
    required this.title,
    this.period = FinPeriod.month,
    this.kinds,
    this.subject,
    this.cycleId,
  });
  final Widget child;
  final String title;
  final FinPeriod period;
  final Set<FinKind>? kinds;
  final String? subject;
  final String? cycleId;

  @override
  Widget build(BuildContext context) => InkWell(
        onTap: () => FinanceDetailScreen.open(context,
            title: title,
            period: period,
            kinds: kinds,
            subject: subject,
            cycleId: cycleId),
        child: child,
      );
}

/// عرض الحركات المكوّنة لأي رقم مالي، مع تصفية بالفترة والنوع والمشترك.
class FinanceDetailScreen extends StatefulWidget {
  const FinanceDetailScreen({
    super.key,
    required this.title,
    this.period = FinPeriod.month,
    this.kinds,
    this.subject,
    this.subjects,
    this.cycleId,
  });
  final String title;
  final FinPeriod period;
  final Set<FinKind>? kinds;
  final String? subject;
  final Set<String>? subjects; // أكثر من مفتاح لنفس المشترك (بوابة + عميل محلي)
  final String? cycleId; // يفتح على دورة محددة (مقفولة أو مفتوحة)

  static void open(BuildContext context,
      {required String title,
      FinPeriod period = FinPeriod.month,
      Set<FinKind>? kinds,
      String? subject,
      Set<String>? subjects,
      String? cycleId}) {
    Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => FinanceDetailScreen(
            title: title,
            period: period,
            kinds: kinds,
            subject: subject,
            subjects: subjects,
            cycleId: cycleId)));
  }

  @override
  State<FinanceDetailScreen> createState() => _FinanceDetailScreenState();
}

class _FinanceDetailScreenState extends State<FinanceDetailScreen> {
  late FinPeriod _period =
      widget.cycleId != null ? FinPeriod.pick : widget.period;
  late Set<FinKind> _kinds = widget.kinds == null
      ? FinKind.values.where((k) => k != FinKind.other).toSet()
      : {...widget.kinds!};
  String _q = '';
  late String? _cycleSel = widget.cycleId; // بداية الدورة المختارة (ISO)؛ null = الحالية المفتوحة

  static final NumberFormat _nf = NumberFormat('#,##0', 'en');
  static final DateFormat _df = DateFormat('yyyy/MM/dd  h:mm a', 'en');

  String _cycleLabel(FinRange r) {
    String f(DateTime t) => FinRange.startsAtOrigin(FinRange(t, t)) ? 'البداية' : '${t.day}/${t.month}';
    return FinRange.isOpenCycle(r)
        ? Tr.p('{0} ← هسه (مفتوحة)', [f(r.from)])
        : Tr.p('{0} ← {1} (مقفولة)', [f(r.from), f(r.to)]);
  }

  void _stepCycle(int d) {
    final all = FinRange.allCycles();
    final cur = FinRange.cycleById(_cycleSel ?? '') ?? all.last;
    final i = all.indexWhere((c) => FinRange.cycleId(c) == FinRange.cycleId(cur));
    final n = (i + d).clamp(0, all.length - 1);
    setState(() => _cycleSel = FinRange.cycleId(all[n]));
  }

  void _toggle(FinKind k) => setState(() {
        if (_kinds.contains(k)) {
          if (_kinds.length > 1) _kinds = {..._kinds}..remove(k);
        } else {
          _kinds = {..._kinds, k};
        }
      });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: Text(widget.title), actions: [
        IconButton(
          tooltip: Tr.t('تدقيق ومطابقة'),
          icon: const Icon(Icons.fact_check_outlined),
          onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
              builder: (_) => FinanceAuditScreen(
                  initialCycle: _period == FinPeriod.pick ? _cycleSel : null))),
        ),
      ]),
      body: ListenableBuilder(
        listenable: AppState.i,
        builder: (context, _) {
          final e = AppState.i.finance;
          final range =
              _period == FinPeriod.pick
                  ? (FinRange.cycleById(_cycleSel ?? '') ?? FinRange.cycle())
                  : finRangeOf(_period);
          final keys = widget.subjects ??
              (widget.subject == null ? null : {widget.subject!});
          List<FinTx> rows;
          if (keys == null) {
            rows = e.query(
                range: _period == FinPeriod.all ? null : range, kinds: _kinds);
          } else {
            final seen = <String>{};
            rows = [
              for (final k in keys)
                for (final t in e.query(
                    range: _period == FinPeriod.all ? null : range,
                    kinds: _kinds,
                    subject: k))
                  if (seen.add(t.uid)) t
            ];
            rows.sort((a, b) {
              final x = a.wall, y = b.wall;
              if (x == null || y == null) return x == null ? 1 : -1;
              return y.compareTo(x);
            });
          }
          // عمليات وصلت بعد إقفال هذه الدورة (غير موجودة بلقطتها): تُعلَّم للمراجعة
          final viewCycle = _period == FinPeriod.pick
              ? (FinRange.cycleById(_cycleSel ?? '') ?? FinRange.cycle())
              : null;
          final snapUids = (viewCycle != null && !FinRange.isOpenCycle(viewCycle))
              ? AppState.i.closedUids(FinRange.cycleId(viewCycle))
              : null;
          final lateSet = <String>{
            if (snapUids != null)
              for (final t in rows)
                if (!snapUids.contains(t.uid)) t.uid
          };
          final q = _q.trim();
          if (q.isNotEmpty) {
            rows = [
              for (final t in rows)
                if (t.name.contains(q) || t.note.contains(q) || t.subject.contains(q)) t
            ];
          }
          double sum(bool Function(FinKind) f) => rows
              .where((t) => f(t.kind))
              .fold<double>(0, (a, t) => a + t.amount);
          final inSum = sum(finIncomeKinds.contains);
          final inRows = rows.where((t) => finIncomeKinds.contains(t.kind));
          final inOps = inRows.length;
          final inPayers = {
            for (final t in inRows) t.subject.isEmpty ? 'tx:${t.uid}' : t.subject
          }.length;
          final outSum = sum((k) => k == FinKind.expense);
          final funding = sum((k) => k == FinKind.portalFunding);
          final activationCosts = sum((k) => k == FinKind.activationCost);
          return Column(children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
              child: SegmentedButton<FinPeriod>(
                segments: [
                  for (final p in FinPeriod.values.where(
                      (p) => p != FinPeriod.month || _period == FinPeriod.month))
                    ButtonSegment(value: p, label: Text(finPeriodLabel(p)))
                ],
                showSelectedIcon: false,
                selected: {_period},
                onSelectionChanged: (v) => setState(() => _period = v.first),
              ),
            ),
            if (_period == FinPeriod.pick)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                  IconButton(
                      tooltip: Tr.t('الدورة السابقة'),
                      icon: const Icon(Icons.chevron_right_rounded),
                      onPressed: () => _stepCycle(-1)),
                  Text(
                      _cycleLabel(FinRange.cycleById(_cycleSel ?? '') ??
                          FinRange.cycle()),
                      style: const TextStyle(
                          fontSize: 15, fontWeight: FontWeight.w900)),
                  IconButton(
                      tooltip: Tr.t('الدورة التالية'),
                      icon: const Icon(Icons.chevron_left_rounded),
                      onPressed: () => _stepCycle(1)),
                ]),
              ),
            SizedBox(
              height: 46,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                children: [
                  for (final k in FinKind.values.where((k) => k != FinKind.other))
                    Padding(
                      padding: const EdgeInsetsDirectional.only(end: 6),
                      child: FilterChip(
                        label: Text(finKindLabel(k)),
                        selected: _kinds.contains(k),
                        onSelected: (_) => _toggle(k),
                      ),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
              child: TextField(
                decoration: InputDecoration(
                    isDense: true,
                    prefixIcon: Icon(Icons.search, size: 20),
                    hintText: Tr.t('بحث باسم المشترك أو الملاحظة'),
                    border: OutlineInputBorder()),
                onChanged: (v) => setState(() => _q = v),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 6),
              child: Wrap(spacing: 14, runSpacing: 2, children: [
                Text(Tr.p('{0} حركة', [rows.length]),
                    style: TextStyle(color: cs.onSurfaceVariant)),
                if (inOps > 0)
                  Text(Tr.p('{0} مشترك سدّد · {1} عملية قبض', [inPayers, inOps]),
                      style: TextStyle(color: cs.onSurfaceVariant)),
                Text(Tr.p('مقبوض: {0} د.ع', [_nf.format(inSum)]),
                    style: const TextStyle(
                        fontWeight: FontWeight.w800, color: Color(0xFF1F9D61))),
                if (outSum > 0)
                  Text(Tr.p('مصروف: {0} د.ع', [_nf.format(outSum)]),
                      style: const TextStyle(
                          fontWeight: FontWeight.w800, color: Color(0xFFD64545))),
                if (funding > 0)
                  Text(Tr.p('تعبئة: {0} د.ع', [_nf.format(funding)])),
                if (activationCosts > 0)
                  Text(Tr.p('استهلاك: {0} د.ع', [_nf.format(activationCosts)])),
              ]),
            ),
            const Divider(height: 1),
            Expanded(
              child: rows.isEmpty
                  ? Center(child: Text(Tr.t('ماكو حركات بهذه التصفية')))
                  : ListView.separated(
                      itemCount: rows.length,
                      separatorBuilder: (_, __) => const Divider(height: 1),
                      itemBuilder: (_, i) => _row(rows[i], cs, lateIds: lateSet),
                    ),
            ),
          ]);
        },
      ),
    );
  }

  Widget _row(FinTx t, ColorScheme cs, {Set<String> lateIds = const {}}) {
    final good = finIncomeKinds.contains(t.kind) ||
        t.kind == FinKind.rebate ||
        t.kind == FinKind.archivedDebt;
    final bad = t.kind == FinKind.expense ||
        t.kind == FinKind.charge ||
        t.kind == FinKind.activationCost;
    final color = good
        ? const Color(0xFF1F9D61)
        : bad
            ? const Color(0xFFD64545)
            : cs.onSurfaceVariant;
    final when = t.wall == null ? 'بلا تاريخ' : _df.format(t.wall!);
    final who = t.name.isNotEmpty
        ? t.name
        : (t.kind == FinKind.expense
            ? (t.category.isNotEmpty ? t.category : 'مصروف')
            : t.kind == FinKind.portalFunding
                ? Tr.p('من {0}', [t.fundingAccount.label])
                : (t.subject.isEmpty ? 'غير محدَّد' : t.subject));
    return ListTile(
      dense: true,
      title: Text(who, maxLines: 2),
      subtitle: Text(
          '${lateIds.contains(t.uid) ? '⚠ وصلت بعد الإقفال — تحتاج مراجعة · ' : ''}${finKindLabel(t.kind)} · $when · ${t.source == FinSource.portal ? 'سجل البوابة' : 'محلي'}${t.note.isEmpty ? '' : '\n${t.note}'}',
          maxLines: 3),
      trailing: Text(Tr.p('{0} د.ع', [_nf.format(t.amount)]),
          style: TextStyle(fontWeight: FontWeight.w800, color: color)),
    );
  }
}
