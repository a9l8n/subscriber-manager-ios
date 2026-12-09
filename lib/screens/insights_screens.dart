import 'package:flutter/material.dart';
import '../core/i18n.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart' hide TextDirection;

import '../widgets/smart_amount_field.dart';
import '../services/app_state.dart';
import '../services/finance/finance_engine.dart';
import '../services/finance/finance_time.dart';
import 'finance_detail_screen.dart';
import 'received_screen.dart';
import '../core/semantic_colors.dart';

Map<String, dynamic> _m(Object? v) =>
    v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};

String _subId(Map<String, dynamic> row) => '${_m(row['self'])['id'] ?? ''}';

String _subName(Map<String, dynamic> row) =>
    '${_m(row['customer'])['displayValue'] ?? row['username'] ?? ''}';

String _money(num v) => NumberFormat('#,###', 'en').format(v);

double _amt(Object? v) => v is num ? v.toDouble() : double.tryParse('$v') ?? 0;

// ───────────────────────── خريطة الفاتات ─────────────────────────

class FatMapScreen extends StatefulWidget {
  const FatMapScreen({super.key});
  @override
  State<FatMapScreen> createState() => _FatMapScreenState();
}

class _FatGroup {
  final String zone;
  final String fat;
  final List<Map<String, dynamic>> online = [];
  final List<Map<String, dynamic>> offline = [];
  _FatGroup(this.zone, this.fat);
  int get total => online.length + offline.length;
}

class _FatMapScreenState extends State<FatMapScreen> {
  @override
  void initState() {
    super.initState();
    AppState.i.loadFats();
  }

  List<_FatGroup> _groups() {
    final s = AppState.i;
    final map = <String, _FatGroup>{};
    for (final row in s.subs) {
      if (row['status'] != 'Active') continue;
      final id = _subId(row);
      if (id.isEmpty) continue;
      final fat = s.fatFor(id);
      if (fat.isEmpty) continue;
      final zone = s.zoneFor(id);
      final g = map.putIfAbsent('$zone|$fat', () => _FatGroup(zone, fat));
      final online =
          row['hasActiveSession'] == true && !s.subscriptionSuspended(id);
      (online ? g.online : g.offline).add(row);
    }
    final list = map.values.toList()
      ..sort((a, b) {
        final z = a.zone.compareTo(b.zone);
        if (z != 0) return z;
        int n(String v) =>
            int.tryParse(v.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0;
        final c = n(a.fat).compareTo(n(b.fat));
        return c != 0 ? c : a.fat.compareTo(b.fat);
      });
    return list;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(Tr.t('خريطة الفاتات'))),
      body: ListenableBuilder(
        listenable: AppState.i,
        builder: (context, _) {
          final s = AppState.i;
          final groups = _groups();
          final t = s.settings['fatAlertThreshold'];
          final threshold = t is num ? t.toInt() : 3;
          return ListView(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 30),
            children: [
              if (s.fatLoading) ...[
                Text(Tr.p('دا يحمّل بيانات الفات: {0}/{1}', [s.fatDone, s.fatTotal]),
                    textAlign: TextAlign.center),
                const SizedBox(height: 6),
                LinearProgressIndicator(
                    value: s.fatTotal == 0 ? null : s.fatDone / s.fatTotal),
                const SizedBox(height: 10),
              ],
              if (groups.isEmpty && !s.fatLoading)
                Padding(
                  padding: EdgeInsets.all(30),
                  child: Text(Tr.t('ماكو بيانات فات بعد. اسحب للتحديث أو انتظر التحميل.'),
                      textAlign: TextAlign.center),
                ),
              for (var i = 0; i < groups.length; i++) ...[
                if (i == 0 || groups[i].zone != groups[i - 1].zone)
                  _zoneHeader(groups[i].zone,
                      groups.where((x) => x.zone == groups[i].zone).toList()),
                _tile(groups[i], threshold),
              ],
            ],
          );
        },
      ),
    );
  }

  Widget _nameList(String title, List<Map<String, dynamic>> rows, Color color) {
    if (rows.isEmpty) return const SizedBox.shrink();
    final names = rows.map(_subName).toList()
      ..sort((a, b) => a.compareTo(b));
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
                color: color.withOpacity(.12),
                borderRadius: BorderRadius.circular(10)),
            child: Text('$title (${names.length})',
                style: TextStyle(fontWeight: FontWeight.w900, color: color)),
          ),
          const SizedBox(height: 4),
          for (var i = 0; i < names.length; i++)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3, horizontal: 4),
              child: Row(children: [
                SizedBox(
                    width: 26,
                    child: Text('${i + 1}',
                        style: TextStyle(color: color, fontWeight: FontWeight.w800))),
                Expanded(child: Text(names[i])),
              ]),
            ),
        ],
      ),
    );
  }

  Widget _zoneHeader(String zone, List<_FatGroup> gs) {
    final cs = Theme.of(context).colorScheme;
    final on = gs.fold<int>(0, (a, g) => a + g.online.length);
    final off = gs.fold<int>(0, (a, g) => a + g.offline.length);
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 12, 4, 8),
      child: Row(children: [
        Icon(Icons.hub_rounded, color: cs.primary),
        const SizedBox(width: 8),
        Text(zone.isEmpty ? 'زون غير معروف' : Tr.p('زون {0}', [zone]),
            style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w900)),
        const Spacer(),
        Text(Tr.p('{0} متصل · {1} منقطع', [on, off]),
            style: TextStyle(color: cs.onSurfaceVariant, fontSize: 12)),
      ]),
    );
  }

  Widget _tile(_FatGroup g, int threshold) {
    final cs = Theme.of(context).colorScheme;
    final ratio = g.total == 0 ? 0.0 : g.offline.length / g.total;
    final bad = g.offline.length >= threshold && ratio >= .5;
    final warn = g.offline.length >= 2;
    final color = bad
        ? SemanticColors.of(context).bad
        : warn
            ? SemanticColors.of(context).warn
            : SemanticColors.of(context).ok;
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: color.withOpacity(.5)),
      ),
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          leading: CircleAvatar(
            backgroundColor: color.withOpacity(.15),
            child: Icon(
                bad ? Icons.warning_amber_rounded : Icons.cell_tower_rounded,
                color: color),
          ),
          title: Text(g.fat,
              style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 17)),
          subtitle: Text(
              Tr.p('{0} متصل · {1} منقطع · من {2}', [g.online.length, g.offline.length, g.total]),
              style: TextStyle(color: cs.onSurfaceVariant)),
          trailing: bad
              ? Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                      color: color, borderRadius: BorderRadius.circular(10)),
                  child: Text(Tr.t('احتمال عطل'),
                      style: TextStyle(
                          color: Colors.white,
                          fontSize: 11,
                          fontWeight: FontWeight.w800)),
                )
              : null,
          children: [
            _nameList('المنقطعون', g.offline, SemanticColors.of(context).bad),
            _nameList('المتصلون', g.online, SemanticColors.of(context).ok),
          ],
        ),
      ),
    );
  }
}

// ───────────────────────── التقرير ─────────────────────────

enum _Period { today, week, cycle }

class ReportScreen extends StatefulWidget {
  const ReportScreen({super.key});
  @override
  State<ReportScreen> createState() => _ReportScreenState();
}

class _ReportScreenState extends State<ReportScreen> {
  _Period _period = _Period.today;

  FinRange get _range => switch (_period) {
        _Period.today => FinRange.inOpenCycle(FinRange.today()),
        _Period.week => FinRange.inOpenCycle(FinRange.week()),
        _Period.cycle => FinRange.cycle(),
      };

  FinPeriod get _finPeriod => switch (_period) {
        _Period.today => FinPeriod.today,
        _Period.week => FinPeriod.week,
        _Period.cycle => FinPeriod.cycle,
      };

  /// كل الأرقام من المحرك المالي الموحّد (المخزنان، توقيت بغداد، بلا احتساب مزدوج).
  ({double collected, double newDebt, double waived, double expenses, int ops})
      _stats() {
    final e = AppState.i.finance;
    final r = _range;
    final f = e.summarize(r);
    final ops = e
        .query(range: r, kinds: const {
          FinKind.payment,
          FinKind.cashActivation,
          FinKind.debtActivation,
          FinKind.charge,
          FinKind.waiver,
          FinKind.expense,
        })
        .length;
    return (
      collected: f.collected,
      newDebt: f.newCharges,
      waived: f.waived,
      expenses: f.expenses,
      ops: ops
    );
  }

  List<({String name, double debt})> _topDebtors() {
    final s = AppState.i;
    final list = <({String name, double debt})>[];
    for (final row in s.subs) {
      final d = s.debtFor(_subId(row), username: '${row['username'] ?? ''}');
      if (d > 0) list.add((name: _subName(row), debt: d));
    }
    list.sort((a, b) => b.debt.compareTo(a.debt));
    return list.take(5).toList();
  }

  /// أسماء المشتركين المحسوبين في الشهر (حتى تقارنها مع حساب الشركة)
  void _showCounted(String month) {
    final all = AppState.i.activatedList(month);
    final df = DateFormat('MM/dd · h:mm a', 'en');
    var query = '';
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheet) => StatefulBuilder(
        builder: (sheet, setS) {
          final list = query.isEmpty
              ? all
              : all.where((e) => e.name.contains(query)).toList();
          return Padding(
            padding: EdgeInsets.only(
                bottom: MediaQuery.of(sheet).viewInsets.bottom),
            child: SafeArea(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                    maxHeight: MediaQuery.of(sheet).size.height * .8),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                    child: Row(children: [
                      Text(Tr.p('المحسوبون · {0}', [month]),
                          style: const TextStyle(
                              fontSize: 17, fontWeight: FontWeight.w800)),
                      const Spacer(),
                      Text(
                          query.isEmpty
                              ? Tr.p('{0} مشترك', [all.length])
                              : Tr.p('{0} من {1}', [list.length, all.length]),
                          style: const TextStyle(fontWeight: FontWeight.w700)),
                    ]),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: TextField(
                      onChanged: (v) => setS(() => query = v.trim()),
                      decoration: InputDecoration(
                        hintText: Tr.t('ابحث بالاسم…'),
                        prefixIcon: const Icon(Icons.search_rounded),
                        isDense: true,
                        border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(14)),
                      ),
                    ),
                  ),
                  Flexible(
                    child: list.isEmpty
                        ? Padding(
                            padding: EdgeInsets.all(24),
                            child: Text(Tr.t('ماكو نتائج')))
                        : ListView.separated(
                            shrinkWrap: true,
                            itemCount: list.length,
                            separatorBuilder: (_, __) =>
                                const Divider(height: 1),
                            itemBuilder: (_, i) {
                              final e = list[i];
                              return ListTile(
                                dense: true,
                                leading: Text('${i + 1}',
                                    style:
                                        const TextStyle(color: Colors.grey)),
                                title: Text(e.name),
                                subtitle: Text(
                                    e.when == null ? '' : df.format(e.when!)),
                                trailing: Text(
                                    e.fromApp ? 'التطبيق' : 'البوابة',
                                    style: TextStyle(
                                        fontSize: 12,
                                        color: e.fromApp
                                            ? SemanticColors.of(context).ok
                                            : SemanticColors.of(context).warn)),
                              );
                            },
                          ),
                  ),
                ]),
              ),
            ),
          );
        },
      ),
    );
  }

  /// تسجيل راجع الشركة المستلم عن شهر
  Future<void> _recordRebate(String defaultMonth) async {
    final now = DateTime.now();
    final months = [
      for (var i = 0; i < 4; i++)
        AppState.monthKey(DateTime(now.year, now.month - i, 1)),
    ];
    var month = defaultMonth;
    final c = SmartAmountController(minimum: 1);
    final ok = await showSmartAmountDialog<bool>(
      context: context,
      builder: (dctx) => StatefulBuilder(
        builder: (dctx, setS) => AlertDialog(
          title: Text(Tr.t('تسجيل راجع الشركة')),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            SmartAmountField(
              controller: c,
              textAlign: TextAlign.right,
              decoration: InputDecoration(
                  labelText: Tr.t('المبلغ المستلم'), border: OutlineInputBorder()),
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              value: month,
              decoration: InputDecoration(
                  labelText: Tr.t('عن شهر'), border: OutlineInputBorder()),
              items: [
                for (final m in months) DropdownMenuItem(value: m, child: Text(m))
              ],
              onChanged: (v) => setS(() => month = v ?? month),
            ),
          ]),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(dctx, false),
                child: Text(Tr.t('إلغاء'))),
            FilledButton(
                onPressed: () {
                  if (c.amount != null) Navigator.pop(dctx, true);
                },
                child: Text(Tr.t('حفظ'))),
          ],
        ),
      ),
    );
    final v = c.amount;
    c.dispose();
    if (ok != true) return;
    if (v == null || v <= 0) return;
    await AppState.i.addRebate(amount: v, forMonth: month);
  }

  /// راجع الشركة: مشتركون مفعّلون بالشهر × مبلغ الراجع، مقابل المستلم فعلياً
  Widget _rebateCard() {
    final s = AppState.i;
    final now = DateTime.now();
    final cur = AppState.monthKey(now);
    final old = AppState.monthKey(DateTime(now.year, now.month - 1, 1));
    final rate = s.rebatePerActivation;
    Widget block(String label, String month) {
      final n = s.activatedSubscribers(month);
      final expected = n * rate;
      final got = s.rebateRecorded(month);
      final diff = got - expected;
      final diffText = got <= 0
          ? 'لم يُسجَّل'
          : diff == 0
              ? 'مطابق'
              : diff > 0
                  ? Tr.p('زيادة {0}', [_money(diff)])
                  : Tr.p('ناقص {0}', [_money(-diff)]);
      final diffColor = got <= 0
          ? Theme.of(context).colorScheme.onPrimary.withOpacity(.75)
          : diff == 0
              ? const Color(0xFF8DF0B8)
              : diff > 0
                  ? const Color(0xFFFFE08A)
                  : const Color(0xFFFFA3A3);
      return Container(
        margin: const EdgeInsets.only(top: 8),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.onPrimary.withOpacity(.14),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Column(children: [
          Row(children: [
            Text('$label · $month',
                style: TextStyle(
                    color: Theme.of(context).colorScheme.onPrimary, fontWeight: FontWeight.w800)),
            const Spacer(),
            Text(diffText,
                style: TextStyle(
                    color: diffColor,
                    fontWeight: FontWeight.w800,
                    fontSize: 12.5)),
          ]),
          const SizedBox(height: 6),
          Row(children: [
            Expanded(
              child: Text(Tr.p('المتوقع: {0}\n({1} مشترك)', [_money(expected), n]),
                  style: TextStyle(color: Theme.of(context).colorScheme.onPrimary.withOpacity(.75), fontSize: 12)),
            ),
            Expanded(
              child: Text(Tr.p('المستلم: {0}', [got <= 0 ? '—' : _money(got)]),
                  textAlign: TextAlign.left,
                  style: TextStyle(
                      color: Theme.of(context).colorScheme.onPrimary,
                      fontSize: 14,
                      fontWeight: FontWeight.w800)),
            ),
          ]),
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                foregroundColor: Theme.of(context).colorScheme.onPrimary,
                side: BorderSide(color: Theme.of(context).colorScheme.onPrimary.withOpacity(.55)),
                padding: const EdgeInsets.symmetric(vertical: 8),
              ),
              onPressed: () => _showCounted(month),
              icon: const Icon(Icons.list_alt_rounded, size: 18),
              label: Text(Tr.p('شنو المحسوب؟ ({0} مشترك)', [n])),
            ),
          ),
        ]),
      );
    }

    final needPrev = now.day <= 10 && s.rebateRecorded(old) <= 0;
    final entries = s.rebateEntries();
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.primary,
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(children: [
        Row(children: [
          Icon(Icons.savings_rounded, color: Theme.of(context).colorScheme.onPrimary, size: 20),
          const SizedBox(width: 6),
          Text(Tr.t('راجع الشركة (ربحك)'),
              style: TextStyle(
                  color: Theme.of(context).colorScheme.onPrimary,
                  fontSize: 15,
                  fontWeight: FontWeight.w800)),
          const Spacer(),
          Text(Tr.p('{0} لكل مفعّل', [_money(rate)]),
              style: TextStyle(color: Theme.of(context).colorScheme.onPrimary.withOpacity(.75), fontSize: 12)),
        ]),
        if (needPrev)
          Container(
            margin: const EdgeInsets.only(top: 8),
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: SemanticColors.of(context).warn.withOpacity(.35),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(children: [
              Icon(Icons.notifications_active_rounded,
                  color: Colors.white, size: 16),
              SizedBox(width: 6),
              Expanded(
                child: Text(Tr.t('لم تسجّل راجع الشهر الماضي بعد'),
                    style: TextStyle(color: Colors.white, fontSize: 12.5)),
              ),
            ]),
          ),
        block('الشهر الماضي', old),
        block('هذا الشهر', cur),
        const SizedBox(height: 10),
        SizedBox(
          width: double.infinity,
          child: FilledButton.icon(
            style: FilledButton.styleFrom(
                backgroundColor: Theme.of(context).colorScheme.onPrimary,
                foregroundColor: Theme.of(context).colorScheme.primary),
            onPressed: () => _recordRebate(old),
            icon: const Icon(Icons.add_rounded),
            label: Text(Tr.t('سجّل راجع الشركة')),
          ),
        ),
        for (final e in entries.take(3))
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Row(children: [
              Expanded(
                child: Text(Tr.p('{0} · {1} د.ع', [e['rebateMonth'], _money(_amt(e['amount']))]),
                    style: TextStyle(color: Theme.of(context).colorScheme.onPrimary.withOpacity(.75), fontSize: 12)),
              ),
              InkWell(
                onTap: () => AppState.i.deleteRebate('${e['id']}'),
                child: Icon(Icons.delete_outline,
                    color: Theme.of(context).colorScheme.onPrimary.withOpacity(.75), size: 18),
              ),
            ]),
          ),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final s = AppState.i;
    final st = _stats();
    Widget box(String label, String value, Color color, [VoidCallback? onTap]) => Expanded(
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: onTap,
            child: Container(
            margin: const EdgeInsets.all(4),
            padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 8),
            decoration: BoxDecoration(
              color: color.withOpacity(.1),
              borderRadius: BorderRadius.circular(16),
            ),
            child: Column(children: [
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(value,
                    style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w900,
                        color: color)),
              ),
              SizedBox(height: 4),
              Text(label,
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
            ]),
          )),
        );
    final monthFin = s.finance.summarize(FinRange.cycle());
    final debtors = s.debtorsCount;
    return Scaffold(
      appBar: AppBar(title: Text(Tr.t('التقرير'))),
      body: ListenableBuilder(
        listenable: s,
        builder: (context, _) => ListView(
          padding: EdgeInsets.fromLTRB(14, 10, 14, 30),
          children: [
            SegmentedButton<_Period>(
              segments: [
                ButtonSegment(value: _Period.today, label: Text(Tr.t('اليوم'))),
                ButtonSegment(value: _Period.week, label: Text(Tr.t('7 أيام'))),
                ButtonSegment(value: _Period.cycle, label: Text(Tr.t('الدورة'))),
              ],
              selected: {_period},
              onSelectionChanged: (v) => setState(() => _period = v.first),
            ),
            const SizedBox(height: 12),
            Row(children: [
              box('المقبوض', _money(st.collected), SemanticColors.of(context).ok,
                  () => FinanceDetailScreen.open(context,
                      title: Tr.t('المقبوض'), period: _finPeriod, kinds: finIncomeKinds)),
              box('ديون جديدة', _money(st.newDebt), SemanticColors.of(context).bad,
                  () => FinanceDetailScreen.open(context,
                      title: Tr.t('ديون جديدة'),
                      period: _finPeriod,
                      kinds: const {FinKind.charge})),
            ]),
            Row(children: [
              box('ديون مُسقطة', _money(st.waived), SemanticColors.of(context).warn,
                  () => FinanceDetailScreen.open(context,
                      title: Tr.t('ديون مُسقطة'),
                      period: _finPeriod,
                      kinds: const {FinKind.waiver})),
              box('المصاريف', _money(st.expenses), const Color(0xFF6C6CF0),
                  () => FinanceDetailScreen.open(context,
                      title: Tr.t('المصاريف'),
                      period: _finPeriod,
                      kinds: const {FinKind.expense})),
            ]),
            // مفاهيم منفصلة: من سدّد فعلاً هذا الشهر ≠ من لا دين عليه الآن ≠ المدينون.
            Row(children: [
              box('سدّدوا خلال الدورة', '${monthFin.payers}', SemanticColors.of(context).ok,
                  () => Navigator.of(context).push(MaterialPageRoute<void>(
                      builder: (_) => const ReceivedScreen()))),
              box('مشتركون بلا دين هسه', '${s.total - debtors}',
                  const Color(0xFF2D91E8)),
              box('مشتركون مدينون', '$debtors', SemanticColors.of(context).bad),
            ]),
            const SizedBox(height: 10),
            _rebateCard(),
            const SizedBox(height: 4),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(Tr.t('الوضع الحالي'),
                          style: TextStyle(
                              fontSize: 17, fontWeight: FontWeight.w900)),
                      const SizedBox(height: 8),
                      Text(Tr.p('المشتركون: {0}', [s.total])),
                      Text(
                          Tr.p('المتصلون: {0} · غير المتصلين: {1}', [s.connected, s.disconnected])),
                      Text(
                          Tr.p('منتهي: {0} · قرب الانتهاء: {1}', [s.expired, s.nearEnd])),
                      Text(
                          Tr.p('إجمالي الديون: {0} د.ع ({1} مدين)', [_money(s.totalDebt), s.debtorsCount])),
                    ]),
              ),
            ),
            const SizedBox(height: 4),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(Tr.t('أعلى الديون'),
                          style: TextStyle(
                              fontSize: 17, fontWeight: FontWeight.w900)),
                      const SizedBox(height: 8),
                      if (_topDebtors().isEmpty) Text(Tr.t('ماكو ديون')),
                      for (final e in _topDebtors())
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 3),
                          child: Row(children: [
                            Expanded(child: Text(e.name)),
                            Text(_money(e.debt),
                                style: TextStyle(
                                    fontWeight: FontWeight.w800,
                                    color: SemanticColors.of(context).bad)),
                          ]),
                        ),
                    ]),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
