import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:url_launcher/url_launcher.dart';

import '../services/app_state.dart';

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
      appBar: AppBar(title: const Text('خريطة الفاتات')),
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
                Text('جاري تحميل بيانات الفات: ${s.fatDone}/${s.fatTotal}',
                    textAlign: TextAlign.center),
                const SizedBox(height: 6),
                LinearProgressIndicator(
                    value: s.fatTotal == 0 ? null : s.fatDone / s.fatTotal),
                const SizedBox(height: 10),
              ],
              if (groups.isEmpty && !s.fatLoading)
                const Padding(
                  padding: EdgeInsets.all(30),
                  child: Text('لا توجد بيانات فات بعد. اسحب للتحديث أو انتظر التحميل.',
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

  Widget _zoneHeader(String zone, List<_FatGroup> gs) {
    final cs = Theme.of(context).colorScheme;
    final on = gs.fold<int>(0, (a, g) => a + g.online.length);
    final off = gs.fold<int>(0, (a, g) => a + g.offline.length);
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 12, 4, 8),
      child: Row(children: [
        Icon(Icons.hub_rounded, color: cs.primary),
        const SizedBox(width: 8),
        Text(zone.isEmpty ? 'زون غير معروف' : 'زون $zone',
            style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w900)),
        const Spacer(),
        Text('$on متصل · $off منقطع',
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
        ? const Color(0xFFE5484D)
        : warn
            ? const Color(0xFFF2A116)
            : const Color(0xFF28C76F);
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
              '${g.online.length} متصل · ${g.offline.length} منقطع · من ${g.total}',
              style: TextStyle(color: cs.onSurfaceVariant)),
          trailing: bad
              ? Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                      color: color, borderRadius: BorderRadius.circular(10)),
                  child: const Text('احتمال عطل',
                      style: TextStyle(
                          color: Colors.white,
                          fontSize: 11,
                          fontWeight: FontWeight.w800)),
                )
              : null,
          children: [
            if (g.offline.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('المنقطعون',
                          style: TextStyle(fontWeight: FontWeight.w800)),
                      for (final r in g.offline)
                        Padding(
                          padding: const EdgeInsets.only(top: 3),
                          child: Text('• ${_subName(r)}',
                              style: const TextStyle(color: Color(0xFFE5484D))),
                        ),
                    ],
                  ),
                ),
              ),
            if (g.online.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Text('المتصلون: ${g.online.length}',
                      style: TextStyle(color: cs.onSurfaceVariant)),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

// ───────────────────────── التقرير ─────────────────────────

enum _Period { today, week, month }

class ReportScreen extends StatefulWidget {
  const ReportScreen({super.key});
  @override
  State<ReportScreen> createState() => _ReportScreenState();
}

class _ReportScreenState extends State<ReportScreen> {
  _Period _period = _Period.today;

  DateTime get _from {
    final n = DateTime.now();
    final today = DateTime(n.year, n.month, n.day);
    return switch (_period) {
      _Period.today => today,
      _Period.week => today.subtract(const Duration(days: 6)),
      _Period.month => DateTime(n.year, n.month, 1),
    };
  }

  String get _periodLabel => switch (_period) {
        _Period.today => 'اليوم',
        _Period.week => 'آخر 7 أيام',
        _Period.month => 'هذا الشهر',
      };

  ({double collected, double newDebt, double waived, double expenses, int ops})
      _stats() {
    var collected = 0.0, newDebt = 0.0, waived = 0.0, expenses = 0.0;
    var ops = 0;
    final from = _from;
    for (final t in AppState.i.transactions) {
      final d = DateTime.tryParse('${t['createdAt'] ?? ''}')?.toLocal();
      if (d == null || d.isBefore(from)) continue;
      final a = _amt(t['amount']);
      switch ('${t['type']}') {
        case 'income':
        case 'activation_paid':
          collected += a;
          ops++;
        case 'activation_debt':
        case 'charge':
          newDebt += a;
          ops++;
        case 'waiver':
          waived += a;
          ops++;
        case 'expense':
          expenses += a;
          ops++;
      }
    }
    return (
      collected: collected,
      newDebt: newDebt,
      waived: waived,
      expenses: expenses,
      ops: ops
    );
  }

  /// عدد عمليات التفعيل/التسديد (مدفوع) والدين خلال الفترة، أو الكل إذا [all]
  ({int paid, int debt}) _activations({bool all = false}) {
    var paid = 0, debt = 0;
    final from = _from;
    final hist = AppState.i.settings['ftthHistory'];
    final recs = <Map>[
      ...AppState.i.transactions,
      if (hist is List) ...hist.whereType<Map>(),
    ];
    for (final t in recs) {
      final ty = '${t['type']}';
      final isPaid = ty == 'activation_paid' || ty == 'income';
      final isDebt = ty == 'activation_debt' || ty == 'charge';
      if (!isPaid && !isDebt) continue;
      if (!all) {
        final d = DateTime.tryParse('${t['createdAt'] ?? ''}')?.toLocal();
        if (d == null || d.isBefore(from)) continue;
      }
      isPaid ? paid++ : debt++;
    }
    return (paid: paid, debt: debt);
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

  String _text() {
    final s = AppState.i;
    final st = _stats();
    final df = DateFormat('yyyy/MM/dd', 'en').format(DateTime.now());
    final b = StringBuffer()
      ..writeln('تقرير $_periodLabel — $df')
      ..writeln('')
      ..writeln('المقبوض: ${_money(st.collected)} د.ع')
      ..writeln('ديون جديدة: ${_money(st.newDebt)} د.ع')
      ..writeln('ديون مُسقطة: ${_money(st.waived)} د.ع');
    if (st.expenses > 0) b.writeln('المصاريف: ${_money(st.expenses)} د.ع');
    b
      ..writeln('')
      ..writeln('المشتركون: ${s.total}')
      ..writeln('المتصلون: ${s.connected} · غير المتصلين: ${s.disconnected}')
      ..writeln('منتهي الاشتراك: ${s.expired} · قرب الانتهاء: ${s.nearEnd}')
      ..writeln('إجمالي الديون: ${_money(s.totalDebt)} د.ع (${s.debtorsCount} مدين)');
    final top = _topDebtors();
    if (top.isNotEmpty) {
      b
        ..writeln('')
        ..writeln('أعلى الديون:');
      for (final e in top) {
        b.writeln('• ${e.name}: ${_money(e.debt)}');
      }
    }
    return b.toString().trim();
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: _text()));
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('تم نسخ التقرير')));
  }

  Future<void> _whatsapp() async {
    final uri = Uri.https('wa.me', '/', {'text': _text()});
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } else if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('تعذر فتح واتساب على هذا الجهاز')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final s = AppState.i;
    final st = _stats();
    Widget box(String label, String value, Color color) => Expanded(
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
              const SizedBox(height: 4),
              Text(label,
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
            ]),
          ),
        );
    return Scaffold(
      appBar: AppBar(title: const Text('التقرير')),
      body: ListenableBuilder(
        listenable: s,
        builder: (context, _) => ListView(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 30),
          children: [
            SegmentedButton<_Period>(
              segments: const [
                ButtonSegment(value: _Period.today, label: Text('اليوم')),
                ButtonSegment(value: _Period.week, label: Text('7 أيام')),
                ButtonSegment(value: _Period.month, label: Text('الشهر')),
              ],
              selected: {_period},
              onSelectionChanged: (v) => setState(() => _period = v.first),
            ),
            const SizedBox(height: 12),
            Row(children: [
              box('المقبوض', _money(st.collected), const Color(0xFF28C76F)),
              box('ديون جديدة', _money(st.newDebt), const Color(0xFFE5484D)),
            ]),
            Row(children: [
              box('ديون مُسقطة', _money(st.waived), const Color(0xFFF2A116)),
              box('المصاريف', _money(st.expenses), const Color(0xFF6C6CF0)),
            ]),
            Row(children: [
              box('تفعيل مدفوع', '${_activations().paid}',
                  const Color(0xFF28C76F)),
              box('تفعيل دين', '${_activations().debt}',
                  const Color(0xFFE5484D)),
            ]),
            Center(
              child: Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                    'إجمالي كل الفترات: ${_activations(all: true).paid} مدفوع · ${_activations(all: true).debt} دين',
                    style: TextStyle(
                        color: Theme.of(context).colorScheme.onSurfaceVariant)),
              ),
            ),
            const SizedBox(height: 10),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('الوضع الحالي',
                          style: TextStyle(
                              fontSize: 17, fontWeight: FontWeight.w900)),
                      const SizedBox(height: 8),
                      Text('المشتركون: ${s.total}'),
                      Text(
                          'المتصلون: ${s.connected} · غير المتصلين: ${s.disconnected}'),
                      Text(
                          'منتهي: ${s.expired} · قرب الانتهاء: ${s.nearEnd}'),
                      Text(
                          'إجمالي الديون: ${_money(s.totalDebt)} د.ع (${s.debtorsCount} مدين)'),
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
                      const Text('أعلى الديون',
                          style: TextStyle(
                              fontSize: 17, fontWeight: FontWeight.w900)),
                      const SizedBox(height: 8),
                      if (_topDebtors().isEmpty) const Text('لا توجد ديون'),
                      for (final e in _topDebtors())
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 3),
                          child: Row(children: [
                            Expanded(child: Text(e.name)),
                            Text(_money(e.debt),
                                style: const TextStyle(
                                    fontWeight: FontWeight.w800,
                                    color: Color(0xFFE5484D))),
                          ]),
                        ),
                    ]),
              ),
            ),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _copy,
                  icon: const Icon(Icons.copy_rounded),
                  label: const Text('نسخ'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: FilledButton.icon(
                  onPressed: _whatsapp,
                  icon: const Icon(Icons.chat_rounded),
                  label: const Text('واتساب'),
                ),
              ),
            ]),
          ],
        ),
      ),
    );
  }
}
