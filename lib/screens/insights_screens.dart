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
            _nameList('المنقطعون', g.offline, const Color(0xFFE5484D)),
            _nameList('المتصلون', g.online, const Color(0xFF28C76F)),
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

  /// راجع الشركة: مشتركون مفعّلون بالشهر × مبلغ الراجع (يُحوَّل شهرياً لرصيد التفعيل)
  Widget _rebateCard() {
    final s = AppState.i;
    final now = DateTime.now();
    final prev = DateTime(now.year, now.month - 1, 1);
    final cur = AppState.monthKey(now);
    final old = AppState.monthKey(prev);
    final rate = s.rebatePerActivation;
    final nCur = s.activatedSubscribers(cur);
    final nOld = s.activatedSubscribers(old);
    Widget col(String label, int n) => Expanded(
          child: Column(children: [
            Text(label,
                style: const TextStyle(fontSize: 12, color: Colors.white70)),
            const SizedBox(height: 4),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text('${_money(n * rate)} د.ع',
                  style: const TextStyle(
                      color: Colors.white,
                      fontSize: 19,
                      fontWeight: FontWeight.w900)),
            ),
            Text('$n مشترك',
                style: const TextStyle(fontSize: 12, color: Colors.white70)),
          ]),
        );
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFF2F6AE8),
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(children: [
        Row(children: [
          const Icon(Icons.savings_rounded, color: Colors.white, size: 20),
          const SizedBox(width: 6),
          const Text('راجع الشركة (ربحك)',
              style: TextStyle(
                  color: Colors.white,
                  fontSize: 15,
                  fontWeight: FontWeight.w800)),
          const Spacer(),
          Text('${_money(rate)} لكل مفعّل',
              style: const TextStyle(color: Colors.white70, fontSize: 12)),
        ]),
        const SizedBox(height: 10),
        Row(children: [col('هذا الشهر', nCur), col('الشهر الماضي', nOld)]),
        if (s.rebateRecorded(cur) > 0 || s.rebateRecorded(old) > 0) ...[
          const Divider(color: Colors.white24, height: 18),
          Row(children: [
            const Icon(Icons.fact_check_outlined,
                color: Colors.white70, size: 16),
            const SizedBox(width: 6),
            const Text('المسجّل فعلياً من الشركة',
                style: TextStyle(color: Colors.white70, fontSize: 12)),
          ]),
          const SizedBox(height: 6),
          Row(children: [
            Expanded(
              child: Text('${_money(s.rebateRecorded(cur))} د.ع',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      color: Colors.white, fontWeight: FontWeight.w800)),
            ),
            Expanded(
              child: Text('${_money(s.rebateRecorded(old))} د.ع',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      color: Colors.white, fontWeight: FontWeight.w800)),
            ),
          ]),
        ],
      ]),
    );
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
              box('مفعّلون دافعون (بلا دين)', '${AppState.i.recordedCounts.paid}',
                  const Color(0xFF28C76F)),
              box('مفعّلون مدينون', '${AppState.i.recordedCounts.debtors}',
                  const Color(0xFFE5484D)),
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
