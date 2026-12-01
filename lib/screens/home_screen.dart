import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../models/subscriber.dart';
import '../services/app_state.dart';
import '../services/ftth_api.dart';
import '../widgets/fx.dart';
import '../widgets/anim_icon.dart';
import 'sync_progress_screen.dart';
import 'external_activations_screen.dart';
import 'insights_screens.dart';
import 'link_panel_screen.dart';
import 'ops_log_screen.dart';
import 'tickets_screen.dart';
import 'shell.dart';
import 'subscribers_screen.dart';

class HomeScreen extends StatefulWidget {
  final void Function(bool debtsOnly, String filter, String sort)
      onOpenSubscribers;
  const HomeScreen({super.key, required this.onOpenSubscribers});
  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  String _ringSel = 'online';
  int _chartDays = 7;
  int? _pingMs;
  Timer? _pingTimer;
  bool _hideBalances = false;
  int _waitingTickets = 0;
  dynamic _brief; // ملخص اليوم يُحسب مرة واحدة لكل رسم

  @override
  void initState() {
    super.initState();
    Future.delayed(const Duration(seconds: 4), () {
      if (mounted) _loadWaitingTickets();
    });
    _measurePing();
    _pingTimer =
        Timer.periodic(const Duration(seconds: 45), (_) => _measurePing());
  }

  @override
  void dispose() {
    _pingTimer?.cancel();
    super.dispose();
  }

  Future<void> _measurePing() async {
    final sw = Stopwatch()..start();
    try {
      final sock = await Socket.connect('1.1.1.1', 443,
          timeout: const Duration(seconds: 3));
      sock.destroy();
      if (mounted) setState(() => _pingMs = sw.elapsedMilliseconds);
    } catch (_) {
      if (mounted) setState(() => _pingMs = null);
    }
  }

  Future<void> _loadWaitingTickets() async {
    try {
      final r = await AppState.i.api.tickets(tab: 0, pageSize: 30);
      var n = 0;
      for (final raw in r.items) {
        final t = raw['model'] is Map ? raw['model'] as Map : raw;
        if ('${t['status'] ?? ''}'.toLowerCase() == 'waiting for response') n++;
      }
      if (mounted) setState(() => _waitingTickets = n);
    } catch (_) {}
  }

  Color get _blue => Theme.of(context).colorScheme.primary;
  Color get _deep {
    var h = HSLColor.fromColor(Theme.of(context).colorScheme.primary);
    for (var i = 0; i < 40; i++) {
      final c = h.toColor();
      final l = c.computeLuminance();
      if (1.05 / (l + .05) >= 4.5) break;
      h = h.withLightness((h.lightness - .02).clamp(0.0, 1.0));
    }
    return h.toColor();
  }

  Color get _on => Theme.of(context).colorScheme.onPrimary;

  String _greeting() {
    final h = DateTime.now().hour;
    return h < 12 ? 'صباح الخير' : 'مساء الخير';
  }

  String _updatedAgo(AppState state) {
    if (state.loading) return 'جارٍ التحديث…';
    final t = state.lastRefreshAt;
    if (t == null) return 'لم يُحدَّث بعد';
    final m = DateTime.now().difference(t).inMinutes;
    if (m < 1) return 'محدّث الآن';
    if (m == 1) return 'محدّث قبل دقيقة';
    if (m == 2) return 'محدّث قبل دقيقتين';
    if (m < 11) return 'محدّث قبل $m دقائق';
    if (m < 60) return 'محدّث قبل $m دقيقة';
    final h = m ~/ 60;
    if (h == 1) return 'محدّث قبل ساعة';
    if (h == 2) return 'محدّث قبل ساعتين';
    if (h < 11) return 'محدّث قبل $h ساعات';
    if (h < 24) return 'محدّث قبل $h ساعة';
    return 'محدّث قبل ${h ~/ 24} يوم';
  }

  Widget _greetingHeader() {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 2, 4, 12),
      child: Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(_greeting(),
                style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant)),
            const SizedBox(height: 2),
            const Text('إدارة المشتركين',
                style: TextStyle(fontSize: 22, fontWeight: FontWeight.w900)),
            const SizedBox(height: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: (_pingMs == null
                        ? const Color(0xFFD64545)
                        : const Color(0xFF1E9E6A))
                    .withOpacity(.14),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(Icons.circle,
                    size: 8,
                    color: _pingMs == null
                        ? const Color(0xFFD64545)
                        : const Color(0xFF1E9E6A)),
                const SizedBox(width: 6),
                Text(
                    _pingMs == null
                        ? 'لا يوجد اتصال'
                        : 'الشبكة متصلة · ${_pingMs}ms',
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: _pingMs == null
                            ? const Color(0xFFD64545)
                            : const Color(0xFF1E9E6A))),
              ]),
            ),
          ]),
        ),
        IconButton(
          tooltip: 'مزامنة',
          onPressed: () => Navigator.of(context).push(MaterialPageRoute(
              builder: (_) => const SyncProgressScreen())),
          icon: Icon(Icons.sync_rounded, color: cs.primary),
        ),
      ]),
    );
  }

  String _money(num v) => NumberFormat('#,###', 'en').format(v);

  void _push(Widget w) =>
      Navigator.of(context).push(MaterialPageRoute(builder: (_) => w));

  Widget _statusRing(AppState state) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: cs.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: cs.outlineVariant.withOpacity(.6)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Text('حالة المشتركين',
              style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant)),
          const Spacer(),
          Text('${state.total} مشترك',
              style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
        ]),
        const SizedBox(height: 10),
        Builder(builder: (_) {
          final list = state.subs
              .map((row) => Subscriber.fromPortal(
                    row,
                    suspended: state.subscriptionSuspended(
                        '${(row['self'] as Map?)?['id'] ?? ''}'),
                  ))
              .toList();
          int on = 0, off = 0, near = 0, exp = 0;
          for (final e in list) {
            if (e.status == SubStatus.expired) {
              exp++;
            } else if (e.status == SubStatus.nearEnd) {
              near++;
            } else if (e.connected && !e.suspended) {
              on++;
            } else {
              off++;
            }
          }
          final segs = <_RingSeg>[
            _RingSeg('online', 'أونلاين', on, const Color(0xFF1E9E6A)),
            _RingSeg('offline', 'أوفلاين', off, const Color(0xFF8A8F98)),
            _RingSeg('nearEnd', 'قريب الانتهاء', near,
                const Color(0xFFE9A200)),
            _RingSeg('expired', 'منتهي', exp, const Color(0xFFD64545)),
          ];
          final sel = segs.firstWhere((x) => x.key == _ringSel,
              orElse: () => segs.first);
          return Row(children: [
            GestureDetector(
              onTap: () => _openSubscribers(
                  filter: sel.key,
                  sort: sel.key == 'expired' ? 'expired' : 'name'),
              child: SizedBox(
                width: 132,
                height: 132,
                child: Stack(alignment: Alignment.center, children: [
                  CustomPaint(
                    size: const Size(132, 132),
                    painter: _RingPainter(
                        segs, _ringSel, cs.outlineVariant.withOpacity(.5)),
                  ),
                  Column(mainAxisSize: MainAxisSize.min, children: [
                    Text('${sel.count}',
                        style: const TextStyle(
                            fontSize: 28, fontWeight: FontWeight.w800)),
                    Text(sel.label,
                        style: TextStyle(
                            fontSize: 11.5, color: cs.onSurfaceVariant)),
                  ]),
                ]),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(children: [
                for (final g in segs)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(10),
                      onTap: () {
                        if (_ringSel == g.key) {
                          _openSubscribers(
                              filter: g.key,
                              sort: g.key == 'expired' ? 'expired' : 'name');
                        } else {
                          setState(() => _ringSel = g.key);
                        }
                      },
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 7),
                        decoration: BoxDecoration(
                          color: g.color.withOpacity(
                              _ringSel == g.key ? .22 : .10),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                              color: _ringSel == g.key
                                  ? g.color
                                  : Colors.transparent),
                        ),
                        child: Row(children: [
                          Text(g.label,
                              style: TextStyle(
                                  fontSize: 12.5, color: g.color)),
                          const Spacer(),
                          Text('${g.count}',
                              style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w800,
                                  color: g.color)),
                        ]),
                      ),
                    ),
                  ),
              ]),
            ),
          ]);
        }),
      ]),
    );
  }

  Widget _weekChart() {
    final cs = Theme.of(context).colorScheme;
    final days = _chartDays;
    final data = revenueByDay(days);
    final maxV = data.fold<double>(0, (m, v) => v > m ? v : m);
    final total = data.fold<double>(0, (a, v) => a + v);
    const names = ['إث', 'ثل', 'أر', 'خم', 'جم', 'سب', 'أح'];
    final today = DateTime.now();
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: cs.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: cs.outlineVariant.withOpacity(.6)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Text('الدخل · آخر $days يوم',
              style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant)),
          const Spacer(),
          for (final d in const [7, 14, 30])
            Padding(
              padding: const EdgeInsets.only(right: 4),
              child: InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: () => setState(() => _chartDays = d),
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                  decoration: BoxDecoration(
                    color: _chartDays == d
                        ? cs.primary.withOpacity(.16)
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text('$d',
                      style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: _chartDays == d
                              ? cs.primary
                              : cs.onSurfaceVariant)),
                ),
              ),
            ),
        ]),
        const SizedBox(height: 4),
        Text(_hideBalances ? '—' : '${_money(total)} د.ع',
            style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
        const SizedBox(height: 12),
        SizedBox(
          height: 96,
          child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
            for (var i = 0; i < data.length; i++)
              Expanded(
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: days > 14 ? 1 : 3),
                  child: Column(mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                    Flexible(
                      child: FractionallySizedBox(
                        heightFactor: maxV <= 0
                            ? .04
                            : (data[i] / maxV).clamp(.04, 1.0),
                        child: Container(
                          decoration: BoxDecoration(
                            color: i == data.length - 1
                                ? cs.primary
                                : cs.primary.withOpacity(.35),
                            borderRadius: BorderRadius.circular(5),
                          ),
                        ),
                      ),
                    ),
                    if (days <= 7) ...[
                      const SizedBox(height: 4),
                      Text(
                          names[today
                                  .subtract(Duration(days: days - 1 - i))
                                  .weekday -
                              1],
                          style: TextStyle(
                              fontSize: 10.5, color: cs.onSurfaceVariant)),
                    ],
                  ]),
                ),
              ),
          ]),
        ),
      ]),
    );
  }

  Widget _todayCard(AppState state) {
    final cs = Theme.of(context).colorScheme;
    final b = _brief ?? homeBriefing();
    Widget cell(String label, String value, Color color, VoidCallback onTap) =>
        Expanded(
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: onTap,
            child: Container(
              margin: const EdgeInsets.symmetric(horizontal: 4),
              padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 10),
              decoration: BoxDecoration(
                color: cs.surfaceContainerHighest.withOpacity(.55),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(label,
                    style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
                const SizedBox(height: 2),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(value,
                      style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w800,
                          color: color)),
                ),
              ]),
            ),
          ),
        );
    final bal = _hideBalances || state.balance == null
        ? '—'
        : _money(state.balance!);
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: cs.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: cs.outlineVariant.withOpacity(.6)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Text('المقبوض اليوم',
              style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant)),
          const Spacer(),
          Text(_updatedAgo(state),
              style: TextStyle(
                  fontSize: 11.5,
                  color: state.error != null
                      ? const Color(0xFFD64545)
                      : const Color(0xFF1E9E6A))),
          const SizedBox(width: 10),
          InkWell(
            onTap: () => setState(() => _hideBalances = !_hideBalances),
            child: Icon(
                _hideBalances
                    ? Icons.visibility_off_outlined
                    : Icons.visibility_outlined,
                size: 20,
                color: cs.onSurfaceVariant),
          ),
        ]),
        const SizedBox(height: 4),
        InkWell(
          onTap: () => _push(const OpsLogScreen()),
          child: Row(crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                if (_hideBalances)
                  const Text('—',
                      style:
                          TextStyle(fontSize: 28, fontWeight: FontWeight.w800))
                else
                  CountUp(
                      value: b.collected,
                      style: const TextStyle(
                          fontSize: 28, fontWeight: FontWeight.w800)),
                const SizedBox(width: 6),
                Text('د.ع',
                    style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant)),
              ]),
        ),
        const SizedBox(height: 6),
        Builder(builder: (_) {
          final m = monthRevenue();
          final pct = m.last <= 0
              ? null
              : ((m.current - m.last) / m.last * 100).round();
          final up = (pct ?? 0) >= 0;
          final c = up ? const Color(0xFF1E9E6A) : const Color(0xFFD64545);
          return Row(children: [
            Text(
                _hideBalances
                    ? 'دخل الشهر —'
                    : 'دخل الشهر ${_money(m.current)} د.ع',
                style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
            if (pct != null) ...[
              const SizedBox(width: 8),
              Icon(up ? Icons.trending_up_rounded : Icons.trending_down_rounded,
                  size: 16, color: c),
              const SizedBox(width: 3),
              Text('${pct.abs()}% عن الشهر الماضي',
                  style: TextStyle(
                      fontSize: 12, fontWeight: FontWeight.w700, color: c)),
            ],
          ]);
        }),
        const SizedBox(height: 10),
        Row(children: [
          cell('رصيد المحفظة', bal, cs.primary, () {}),
          cell('الديون', _hideBalances ? '—' : _money(b.debt),
              const Color(0xFFE9A200), () => _openSubscribers(debtsOnly: true)),
        ]),
      ]),
    );
  }

  /// عداد تسديد الديون: يمشي من 0 حتى يتصفّر الدين كله.
  Widget _debtRing() {
    final cs = Theme.of(context).colorScheme;
    final b = _brief ?? homeBriefing();
    final r = AppState.i.debtRing(b.debt);
    final finished = b.debt <= 0.5 && r.base > 0;
    if (r.base <= 0 && b.debt <= 0.5) return const SizedBox.shrink();
    final color = finished ? const Color(0xFF22A06B) : const Color(0xFFE9A200);
    final hide = _hideBalances;
    return PressScale(
      onTap: () => _openSubscribers(debtsOnly: true),
      child: Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: cs.surface,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: cs.outlineVariant.withOpacity(.6)),
        ),
        child: Row(children: [
          SizedBox(
            width: 84,
            height: 84,
            child: TweenAnimationBuilder<double>(
              tween: Tween<double>(begin: 0, end: r.frac),
              duration: const Duration(milliseconds: 900),
              curve: Curves.easeOutCubic,
              builder: (_, v, __) => Stack(alignment: Alignment.center, children: [
                SizedBox(
                  width: 84,
                  height: 84,
                  child: CircularProgressIndicator(
                    value: v,
                    strokeWidth: 9,
                    backgroundColor: cs.outlineVariant.withOpacity(.5),
                    color: color,
                  ),
                ),
                finished
                    ? Icon(Icons.check_rounded, color: color, size: 38)
                    : Text('${(v * 100).round()}%',
                        style: const TextStyle(
                            fontSize: 20, fontWeight: FontWeight.w900)),
              ]),
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(finished ? 'الديون كلها صُفّرت' : 'تسديد الديون',
                  style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant)),
              const SizedBox(height: 2),
              if (hide)
                const Text('—',
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.w900))
              else
                Row(crossAxisAlignment: CrossAxisAlignment.baseline,
                    textBaseline: TextBaseline.alphabetic,
                    children: [
                      CountUp(
                          value: r.paid,
                          style: const TextStyle(
                              fontSize: 20, fontWeight: FontWeight.w900)),
                      Text('  من ${_money(r.base)}',
                          style: TextStyle(
                              fontSize: 12.5, color: cs.onSurfaceVariant)),
                    ]),
              const SizedBox(height: 2),
              Text(
                  finished
                      ? 'ماكو دين عليك أي مشترك'
                      : (hide ? 'باقي —' : 'باقي ${_money(b.debt)} د.ع'),
                  style: TextStyle(
                      fontSize: 12.5,
                      color: finished ? color : cs.onSurfaceVariant)),
            ]),
          ),
          Icon(Icons.chevron_left_rounded, color: cs.onSurfaceVariant),
        ]),
      ),
    );
  }

  Widget _actionsRow() {
    final cs = Theme.of(context).colorScheme;
    Widget small(IconData icon, String label, VoidCallback onTap) => Expanded(
          flex: 10,
          child: PressScale(
            onTap: onTap,
            child: Container(
              margin: const EdgeInsets.symmetric(horizontal: 3),
              padding: const EdgeInsets.symmetric(vertical: 12),
              decoration: BoxDecoration(
                color: cs.surface,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: cs.outlineVariant.withOpacity(.6)),
              ),
              child: Column(children: [
                Icon(icon, size: 22, color: cs.primary),
                const SizedBox(height: 4),
                Text(label,
                    style: const TextStyle(
                        fontSize: 12, fontWeight: FontWeight.w700)),
              ]),
            ),
          ),
        );
    final st = AppState.i;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(children: [
        PressScale(
          onTap: () => _push(const DebtorsScreen(mode: DebtorsMode.payment)),
          child: Container(
            width: double.infinity,
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.symmetric(vertical: 16),
            decoration: BoxDecoration(
              color: _deep,
              borderRadius: BorderRadius.circular(16),
            ),
            child: const Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              Icon(Icons.south_rounded, color: Colors.white, size: 24),
              SizedBox(width: 8),
              Text('تسجيل واصل',
                  style: TextStyle(
                      color: Colors.white,
                      fontSize: 16,
                      fontWeight: FontWeight.w800)),
            ]),
          ),
        ),
        Row(children: [
          small(Icons.payments_outlined, 'المقبوض',
              () => _openFullList(st, paid: true)),
          small(Icons.receipt_long_rounded, 'المديونون',
              () => _openFullList(st, paid: false)),
          small(Icons.chat_rounded, 'واتساب',
              () => _push(const ReminderSectionsScreen())),
          small(Icons.assessment_rounded, 'التقرير',
              () => _push(const ReportScreen())),
        ]),
      ]),
    );
  }

  Widget _subsSummary(AppState state) {
    final cs = Theme.of(context).colorScheme;
    Widget n(int v, String l, Color c) => Padding(
          padding: const EdgeInsets.only(left: 18),
          child: Column(children: [
            CountUp(
                value: v,
                style: TextStyle(
                    fontSize: 17, fontWeight: FontWeight.w800, color: c)),
            Text(l, style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
          ]),
        );
    return PressScale(
      onTap: () => _openSubscribers(),
      child: Container(
        margin: const EdgeInsets.only(bottom: 16),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: cs.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: cs.outlineVariant.withOpacity(.6)),
        ),
        child: Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('المشتركون',
                  style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
              CountUp(
                  value: state.total,
                  style: const TextStyle(
                      fontSize: 22, fontWeight: FontWeight.w900)),
            ]),
          ),
          n(state.total - state.expired, 'فعّال', const Color(0xFF1E9E6A)),
          n(state.expired, 'منتهي', const Color(0xFFD64545)),
          Icon(Icons.chevron_left_rounded, color: cs.onSurfaceVariant),
        ]),
      ),
    );
  }

  Widget _rebateBanner() {
    final now = DateTime.now();
    if (now.day < 17) return const SizedBox.shrink();
    if (AppState.i.rebateHandledThisMonth()) return const SizedBox.shrink();
    final cs = Theme.of(context).colorScheme;
    return PressScale(
      onTap: () => _push(const ReportScreen()),
      child: Container(
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: cs.primary.withOpacity(.12),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: cs.primary.withOpacity(.4)),
        ),
        child: Row(children: [
          Icon(Icons.savings_rounded, color: cs.primary),
          const SizedBox(width: 10),
          Expanded(
              child: Text('نزل راجع الشركة؟ سجّله وقارنه بالمفعّلين',
                  style: TextStyle(
                      color: cs.onSurface, fontWeight: FontWeight.w700))),
          Icon(Icons.chevron_left_rounded, color: cs.primary),
        ]),
      ),
    );
  }

  Widget _registerButton() => PressScale(
        onTap: () => _push(const DebtorsScreen(mode: DebtorsMode.payment)),
        child: Container(
          margin: const EdgeInsets.only(bottom: 10),
          padding: const EdgeInsets.symmetric(vertical: 15),
          decoration: BoxDecoration(
            color: _blue,
            borderRadius: BorderRadius.circular(18),
          ),
          child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            Icon(Icons.south_rounded, color: _on, size: 24),
            const SizedBox(width: 10),
            Text('تسجيل واصل',
                style: TextStyle(
                    color: _on,
                    fontSize: 17,
                    fontWeight: FontWeight.w800)),
          ]),
        ),
      );

  Widget _toolsRow() {
    final cs = Theme.of(context).colorScheme;
    Widget tool(IconData icon, String label, VoidCallback onTap) => Expanded(
          child: PressScale(
            onTap: onTap,
            child: Container(
              margin: const EdgeInsets.symmetric(horizontal: 3),
              padding: const EdgeInsets.symmetric(vertical: 11),
              decoration: BoxDecoration(
                color: cs.surface,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: cs.outlineVariant.withOpacity(.6)),
              ),
              child: Column(children: [
                Icon(icon, size: 24, color: _blue),
                const SizedBox(height: 5),
                Text(label,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                        fontSize: 11.5, fontWeight: FontWeight.w700)),
              ]),
            ),
          ),
        );
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Row(children: [
        tool(Icons.chat_rounded, 'واتساب',
            () => _push(const ReminderSectionsScreen())),
        tool(Icons.cell_tower_rounded, 'الفاتات',
            () => _push(const FatMapScreen())),
        tool(Icons.assessment_rounded, 'التقرير',
            () => _push(const ReportScreen())),
        tool(Icons.build_circle_outlined, 'الصيانة',
            () => _push(const TicketsScreen())),
      ]),
    );
  }

  int get _overdueDays {
    final v = AppState.i.settings['debtOverdueDays'];
    return v is int && (v == 7 || v == 10 || v == 15) ? v : 10;
  }

  /// مديونون مربوطون بالبوابة، غير معلّقين، مرّ على دينهم عدد الأيام المحدد.
  List<Map<String, dynamic>> _overdueRows(AppState state) {
    final now = DateTime.now();
    final n = _overdueDays;
    return _recentRows(state, paid: false, limit: 0).where((r) {
      final pid = '${r['portalId']}';
      if (pid.isEmpty || state.subscriptionSuspended(pid)) return false;
      return now.difference(r['date'] as DateTime).inDays >= n;
    }).toList();
  }

  Widget _attentionSection() {
    final cs = Theme.of(context).colorScheme;
    final b = _brief ?? homeBriefing();
    Widget row(IconData icon, Color tint, String title, String sub,
            VoidCallback onTap, {Widget? trailing, bool pulse = false}) =>
        PressScale(
          onTap: onTap,
          child: Container(
          margin: const EdgeInsets.only(bottom: 8),
          decoration: BoxDecoration(
            color: cs.surface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: cs.outlineVariant.withOpacity(.6)),
          ),
          child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Row(children: [
                Stack(clipBehavior: Clip.none, children: [
                  Container(
                    width: 38,
                    height: 38,
                    decoration: BoxDecoration(
                        color: tint.withOpacity(.14),
                        borderRadius: BorderRadius.circular(11)),
                    child: Icon(icon, color: tint, size: 21),
                  ),
                  if (pulse)
                    const Positioned(top: -3, left: -3, child: PulseDot()),
                ]),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(title,
                        style: const TextStyle(
                            fontSize: 14, fontWeight: FontWeight.w800)),
                    if (sub.isNotEmpty)
                      Text(sub,
                          style: TextStyle(
                              fontSize: 12, color: cs.onSurfaceVariant)),
                  ]),
                ),
                trailing ??
                    Icon(Icons.chevron_left_rounded, color: cs.onSurfaceVariant),
              ]),
            ),
          ),
        );
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    var promisesDue = 0;
    AppState.i.debtPromises.forEach((k, v) {
      if (v is Map) {
        final d = DateTime.tryParse('${v['d']}');
        if (d != null && !DateTime(d.year, d.month, d.day).isAfter(today)) {
          promisesDue++;
        }
      }
    });
    var noPromise = 0;
    final promises = AppState.i.debtPromises;
    for (final item in AppState.i.subs) {
      final self = item['self'];
      final id = '${self is Map ? self['id'] ?? '' : ''}';
      if (id.isEmpty || promises.containsKey(id)) continue;
      if (AppState.i.debtFor(id, username: '${item['username'] ?? ''}') > 0) {
        noPromise++;
      }
    }
    final od = _overdueDays;
    final overdue = _overdueRows(AppState.i);
    final rebateDue = now.day >= 17 && !AppState.i.rebateHandledThisMonth();
    final pend = AppState.i.pendingExternal.length;
    final rows = <Widget>[
      if (b.soon > 0)
        row(Icons.schedule_rounded, const Color(0xFFE9A200),
            '${b.soon} اشتراكات تنتهي اليوم أو غداً', 'أرسل التذكير من واتساب',
            () => _push(const ReminderSectionsScreen()), pulse: true),
      if (b.expiredDebt > 0)
        row(Icons.event_busy_rounded, const Color(0xFFD64545),
            '${b.expiredDebt} منتهي وعليه دين', 'يحتاج تجديد أو تسديد',
            () => _push(const ReminderSectionsScreen()), pulse: true),
      if (promisesDue > 0)
        row(Icons.event_available_rounded, _blue,
            '$promisesDue وعد تسديد حان موعده', 'ذكّرهم أو سجّل واصلهم',
            () => _openSubscribers(debtsOnly: true)),
      if (overdue.isNotEmpty)
        row(Icons.hourglass_bottom_rounded, const Color(0xFFD64545),
            '${overdue.length} مرّ على دينهم $od أيام ولم يسدّدوا',
            'اضغط لتعليقهم أو استثناء من تريد',
            () => _push(_FullRecentScreen(
                  title: 'مرّ على دينهم $od أيام',
                  color: const Color(0xFFE5736B),
                  showPhone: true,
                  rows: overdue,
                )),
            pulse: true,
            trailing: InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () => AppState.i.setSetting(
                  'debtOverdueDays', od == 7 ? 10 : (od == 10 ? 15 : 7)),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                decoration: BoxDecoration(
                  color: cs.primary.withOpacity(.12),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: cs.primary.withOpacity(.5)),
                ),
                child: Text('$od أيام',
                    style: TextStyle(
                        color: cs.primary,
                        fontSize: 12,
                        fontWeight: FontWeight.w800)),
              ),
            )),
      if (pend > 0)
        row(Icons.public_rounded, _blue, '$pend تفعيل خارجي بانتظار المراجعة',
            '', () => _push(const ExternalActivationsScreen())),
      if (_waitingTickets > 0)
        row(Icons.confirmation_number_outlined, const Color(0xFFE9A200),
            '$_waitingTickets تذكرة بانتظار ردك', 'افتح الصيانة للرد',
            () => _push(const TicketsScreen())),
      if (rebateDue)
        row(Icons.savings_rounded, const Color(0xFF1E9E6A),
            'نزل راجع الشركة؟ سجّله', 'وقارنه بعدد المفعّلين',
            () => _push(const ReportScreen())),
    ];
    if (rows.isEmpty) return const SizedBox.shrink();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const Padding(
        padding: EdgeInsets.fromLTRB(2, 2, 2, 8),
        child: Text('ينتظرك',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w900)),
      ),
      ...rows,
      const SizedBox(height: 6),
    ]);
  }

  Widget _briefingCard() {
    final b = homeBriefing();
    final cs = Theme.of(context).colorScheme;
    String money(double v) => NumberFormat('#,###', 'en').format(v);
    Widget cell(String value, String label, Color color, VoidCallback? onTap) =>
        Expanded(
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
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
                    style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
              ]),
            ),
          ),
        );
    void sections() => Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => const ReminderSectionsScreen()));
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 12, 10, 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 6),
            child: Text('ملخص اليوم',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900)),
          ),
          const SizedBox(height: 6),
          Row(children: [
            cell('${b.soon}', 'ينتهي اليوم\nأو غداً',
                const Color(0xFFF2A116), sections),
            cell('${b.expiredDebt}', 'منتهي\nوعليه دين',
                const Color(0xFFE5484D), sections),
            cell(money(b.collected), 'المقبوض\nاليوم',
                const Color(0xFF28C76F), null),
            cell(money(b.debt), 'إجمالي\nالديون', const Color(0xFF6C6CF0),
                () => _openSubscribers(debtsOnly: true)),
          ]),
        ]),
      ),
    );
  }

  Widget _quickActions() {
    final scheme = Theme.of(context).colorScheme;
    Widget btn(IconData icon, String label, VoidCallback onTap,
            {bool primary = false}) =>
        Expanded(
          child: PressScale(
            onTap: onTap,
            child: Container(
              margin: const EdgeInsets.symmetric(horizontal: 4),
              padding: const EdgeInsets.symmetric(vertical: 16),
              decoration: BoxDecoration(
                color: primary
                    ? scheme.primary
                    : scheme.primary.withOpacity(.1),
                borderRadius: BorderRadius.circular(18),
              ),
              child: Column(children: [
                Icon(icon,
                    color: primary ? Colors.white : scheme.primary, size: 26),
                const SizedBox(height: 6),
                Text(label,
                    style: TextStyle(
                        fontWeight: FontWeight.w800,
                        color: primary ? Colors.white : scheme.onSurface)),
              ]),
            ),
          ),
        );
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('إجراءات سريعة',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900)),
          const SizedBox(height: 12),
          Row(children: [
            btn(
                Icons.chat_rounded,
                'تذكير واتساب',
                () => Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => const ReminderSectionsScreen()))),
            btn(
                Icons.south_rounded,
                'تسجيل واصل',
                () => Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) =>
                        const DebtorsScreen(mode: DebtorsMode.payment))),
                primary: true),
          ]),
          const SizedBox(height: 8),
          Row(children: [
            btn(
                Icons.assessment_rounded,
                'التقرير',
                () => Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => const ReportScreen()))),
            btn(
                Icons.cell_tower_rounded,
                'خريطة الفاتات',
                () => Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => const FatMapScreen()))),
          ]),
          const SizedBox(height: 8),
          Row(children: [
            btn(
                Icons.history_rounded,
                'سجل العمليات',
                () => Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => const OpsLogScreen()))),
            btn(
                Icons.build_circle_outlined,
                'الصيانة',
                () => Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => const TicketsScreen()))),
          ]),
        ]),
      ),
    );
  }

  void _openSubscribers(
          {bool debtsOnly = false,
          String filter = 'all',
          String sort = 'name'}) =>
      widget.onOpenSubscribers(debtsOnly, filter, sort);

  Map<String, dynamic>? _latestActivation(AppState state, String kind) {
    final events = state.transactions.where((item) {
      if (_activationKind(item) == kind) return true;
      // نفس مصدر قائمتي «آخر الواصل/الديون»، حتى لا تتأخر البطاقة عنها
      final amount = double.tryParse('${item['amount'] ?? 0}') ?? 0;
      if (amount <= 0) return false;
      final type = _txType(item);
      return kind == 'paid' && type == 'income';
    }).toList()
      ..sort((a, b) => _activationDate(b).compareTo(_activationDate(a)));
    if (events.isEmpty) return null;
    final latest = events.first;
    final existingName = _eventText([
      latest['customerName'],
      latest['subscriberName'],
      latest['clientName'],
      latest['customer'],
      latest['name'],
    ]);
    if (existingName.isNotEmpty) return latest;
    final customerId = '${latest['customerId'] ?? latest['clientId'] ?? ''}';
    final username =
        '${latest['username'] ?? latest['user'] ?? ''}'.trim().toLowerCase();
    for (final customer in state.customers) {
      final sameId =
          customerId.isNotEmpty && '${customer['id'] ?? ''}' == customerId;
      final samePortal = '${latest['portalSubscriptionId'] ?? ''}'.isNotEmpty &&
          '${customer['portalSubscriptionId'] ?? ''}' ==
              '${latest['portalSubscriptionId']}';
      final sameUser = username.isNotEmpty &&
          '${customer['username'] ?? customer['user'] ?? ''}'
                  .trim()
                  .toLowerCase() ==
              username;
      if (sameId || samePortal || sameUser) {
        return {
          ...latest,
          'customerName': customer['name'] ?? customer['firstname'] ?? '',
          'receivedFrom': latest['receivedFrom'] ?? customer['name'] ?? '',
        };
      }
    }
    return latest;
  }

  DateTime _activationDate(Map<String, dynamic> item) {
    for (final key in ['createdAt', 'timestamp', 'operationDate', 'date']) {
      final raw = '${item[key] ?? ''}'.trim();
      if (raw.isEmpty) continue;
      final date = DateTime.tryParse(raw);
      if (date != null) return date.toLocal();
      for (final pattern in [
        'yyyy/MM/dd HH:mm:ss',
        'yyyy/MM/dd HH:mm',
        'yyyy/MM/dd',
        'dd/MM/yyyy HH:mm:ss',
        'dd/MM/yyyy HH:mm',
        'dd/MM/yyyy',
      ]) {
        try {
          return DateFormat(pattern, 'en').parseStrict(raw);
        } catch (_) {
          // Continue with the next date format used by older backups.
        }
      }
    }
    return DateTime.fromMillisecondsSinceEpoch(0);
  }

  String? _activationKind(Map<String, dynamic> item) {
    final type = _eventText([
      item['type'],
      item['transactionType'],
      item['operationType'],
      item['kind'],
      item['action'],
    ]).toLowerCase().replaceAll(RegExp(r'[^a-z0-9\u0600-\u06ff]'), '');
    final details = _eventText([
      item['description'],
      item['note'],
      item['details'],
      item['title'],
      item['category'],
      item['operation'],
    ]).toLowerCase();
    final text = '$type $details';
    final isActivation = [
      'activation',
      'activate',
      'renewal',
      'renew',
      'تفعيل',
      'تجديد',
    ].any(text.contains);
    if (!isActivation) return null;
    final isDebt = [
          'activationdebt',
          'debtactivation',
          'oncredit',
          'بدين',
          'دين',
        ].any(text.contains) ||
        item['onDebt'] == true ||
        item['isDebt'] == true ||
        type == 'charge' ||
        type == 'debt';
    if (isDebt) return 'debt';
    final isPaid = [
      'activationpaid',
      'renewalpaid',
      'paidrenewal',
      'واصل',
      'مدفوع',
      'تسديد',
    ].any(text.contains);
    if (isPaid ||
        ['activation', 'activate', 'renewal', 'renew', 'income']
            .contains(type)) {
      return 'paid';
    }
    return null;
  }

  String _eventText(List<Object?> values) {
    for (final value in values) {
      if (value == null) continue;
      if (value is Map) {
        final nested = _eventText([
          value['displayValue'],
          value['name'],
          value['title'],
          value['value'],
        ]);
        if (nested.isNotEmpty) return nested;
      } else if ('$value'.trim().isNotEmpty && '$value' != 'null') {
        return '$value'.trim();
      }
    }
    return '';
  }

  Widget _latestActivations(AppState state) {
    final paid = _latestActivation(state, 'paid');
    final debt = _latestActivation(state, 'debt');
    return Row(children: [
      Expanded(
        child: _activationCard(
          title: 'آخر تفعيل واصل',
          item: paid,
          color: const Color(0xFF22A06B),
          icon: Icons.verified_rounded,
        ),
      ),
      const SizedBox(width: 8),
      Expanded(
        child: _activationCard(
          title: 'آخر تفعيل بدين',
          item: debt,
          color: const Color(0xFFE69A25),
          icon: Icons.credit_card_rounded,
        ),
      ),
    ]);
  }

  Widget _activationCard({
    required String title,
    required Map<String, dynamic>? item,
    required Color color,
    required IconData icon,
  }) {
    final date = item == null ? null : _activationDate(item);
    final amount = item?['amount'];
    final name = _eventText([
      item?['customerName'],
      item?['subscriberName'],
      item?['clientName'],
      item?['customer'],
      item?['name'],
      item?['username'],
    ]);
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: item == null
            ? null
            : () => Navigator.of(context).push(MaterialPageRoute<void>(
                  builder: (_) => _ActivationDetailScreen(
                    title: title,
                    item: item,
                    color: color,
                    date: date,
                    name: name,
                  ),
                )),
        child: Container(
          constraints: const BoxConstraints(minHeight: 112),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: color.withOpacity(.09),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: color.withOpacity(.28)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(children: [
                Icon(icon, size: 17, color: color),
                const SizedBox(width: 5),
                Expanded(
                  child: Text(title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.right,
                      style: TextStyle(
                          color: color,
                          fontSize: 11,
                          fontWeight: FontWeight.w800)),
                ),
              ]),
              const SizedBox(height: 9),
              Text(
                item == null || name.isEmpty ? 'لا يوجد تفعيل بعد' : name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.right,
                style:
                    const TextStyle(fontSize: 12, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 4),
              Text(
                item == null
                    ? ' '
                    : date == null || date.millisecondsSinceEpoch == 0
                        ? ''
                        : _fmt12(date),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.right,
                style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                    fontSize: 10),
              ),
              if (amount is num && amount > 0) ...[
                const SizedBox(height: 3),
                Text('${NumberFormat('#,##0', 'en').format(amount)} د.ع',
                    textAlign: TextAlign.right,
                    style: TextStyle(
                        color: color,
                        fontSize: 11,
                        fontWeight: FontWeight.w800)),
              ],
            ],
          ),
        ),
      ),
    );
  }

  String _txType(Map<String, dynamic> t) => _eventText([
        t['type'],
        t['transactionType'],
        t['operationType'],
        t['kind'],
      ]).toLowerCase();

  Map<String, dynamic>? _customerOf(AppState state, Map<String, dynamic> t) {
    final id = '${t['customerId'] ?? ''}';
    if (id.isEmpty) return null;
    for (final c in state.customers) {
      if ('${c['id'] ?? ''}' == id) return c;
    }
    return null;
  }

  List<Map<String, dynamic>> _recentRows(AppState state,
      {required bool paid, int limit = 5}) {
    final txs = state.transactions.where((t) {
      final type = _txType(t);
      final amount = double.tryParse('${t['amount'] ?? 0}') ?? 0;
      if (amount <= 0) return false;
      return paid ? type == 'income' : type == 'charge';
    }).toList()
      ..sort((a, b) => _activationDate(b).compareTo(_activationDate(a)));
    final rows = <Map<String, dynamic>>[];
    final seen = <String>{};
    for (final t in txs) {
      final customer = _customerOf(state, t);
      final key = '${t['customerId'] ?? ''}';
      if (!paid) {
        // الديون: فقط المشتركين اللي بعدهم دين غير مسدد، مرة وحدة لكل مشترك.
        if (customer == null || key.isEmpty || !seen.add(key)) continue;
        double debt = 0;
        for (final x in state.transactions) {
          if ('${x['customerId'] ?? ''}' != key) continue;
          final a = double.tryParse('${x['amount'] ?? 0}') ?? 0;
          final ty = _txType(x);
          if (ty == 'charge') debt += a;
          if (ty == 'income') debt -= a;
        }
        if (debt <= 0) continue;
      }
      final pid = '${customer?['portalSubscriptionId'] ?? ''}'.trim();
      var pcid = '';
      if (pid.isNotEmpty) {
        for (final item in state.subs) {
          final self = item['self'];
          if ('${self is Map ? self['id'] ?? '' : ''}' == pid) {
            final c = item['customer'];
            pcid = '${c is Map ? c['id'] ?? '' : ''}';
            break;
          }
        }
      }
      rows.add({
        'portalId': pid,
        'portalCustomerId': pcid,
        'name': _eventText([
          customer?['name'],
          t['customerName'],
          t['subscriberName'],
          t['name'],
        ]),
        'phone': _eventText([customer?['phone']]),
        'amount': double.tryParse('${t['amount'] ?? 0}') ?? 0,
        'date': _activationDate(t),
      });
      if (limit > 0 && rows.length >= limit) break;
    }
    return rows;
  }

  Widget _recentCard({
    required String title,
    required String subtitle,
    required List<Map<String, dynamic>> rows,
    required Color color,
    required bool showPhone,
    required VoidCallback onAll,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 6),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withOpacity(.35),
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: scheme.outlineVariant.withOpacity(.5)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          TextButton(onPressed: onAll, child: const Text('عرض الكل')),
          const Spacer(),
          Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Text(title,
                style:
                    const TextStyle(fontSize: 17, fontWeight: FontWeight.w900)),
            Text(subtitle,
                style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 11)),
          ]),
        ]),
        if (rows.isEmpty)
          const Padding(
            padding: EdgeInsets.all(14),
            child: Text('لا توجد بيانات بعد', textAlign: TextAlign.center),
          ),
        for (final entry in rows.asMap().entries)
          FadeSlideIn(
            index: entry.key + 2,
            child: Builder(builder: (context) {
              final r = entry.value;
              return Padding(
            padding: const EdgeInsets.symmetric(vertical: 7),
            child: Row(children: [
              Text('${NumberFormat('#,##0', 'en').format(r['amount'])} د.ع',
                  style: TextStyle(
                      color: color, fontWeight: FontWeight.w900, fontSize: 14)),
              const Spacer(),
              Expanded(
                flex: 4,
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text('${r['name']}'.isEmpty ? 'غير معروف' : '${r['name']}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontWeight: FontWeight.w800, fontSize: 14)),
                      Text(
                        [
                          if (showPhone && '${r['phone']}'.isNotEmpty)
                            '${r['phone']}',
                          DateFormat('yyyy/MM/dd · h:mm a', 'en')
                              .format(r['date'] as DateTime)
                              .replaceAll('AM', 'ص')
                              .replaceAll('PM', 'م'),
                        ].join(' · '),
                        style: TextStyle(
                            color: scheme.onSurfaceVariant, fontSize: 11),
                      ),
                    ]),
              ),
            ]),
          );
            }),
          ),
      ]),
    );
  }

  /// «عرض الكل»: قائمة كاملة بنفس النوع فقط (الواصل أو الديون)
  void _openFullList(AppState state, {required bool paid}) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => _FullRecentScreen(
          title: paid ? 'كل الواصل' : 'كل الديون',
          color: paid ? const Color(0xFF22A06B) : const Color(0xFFE5736B),
          showPhone: !paid,
          rows: _recentRows(state, paid: paid, limit: 0),
        ),
      ),
    );
  }

  String _totalOf(AppState state, {required bool paid}) {
    if (!paid) return NumberFormat('#,##0', 'en').format(state.totalDebt);
    final total = _recentRows(state, paid: paid, limit: 0).fold<double>(
        0, (n, r) => n + ((r['amount'] as num?)?.toDouble() ?? 0));
    return NumberFormat('#,##0', 'en').format(total);
  }

  Widget _recentLists(AppState state) => Column(children: [
        FadeSlideIn(
            index: 1,
            child: _recentCard(
          title: 'آخر الواصل',
          subtitle:
              'المجموع: ${_totalOf(state, paid: true)} د.ع · أحدث الدفعات',
          rows: _recentRows(state, paid: true),
          color: const Color(0xFF22A06B),
          showPhone: false,
          onAll: () => _openFullList(state, paid: true),
        )),
        const SizedBox(height: 12),
        FadeSlideIn(
            index: 2,
            child: _recentCard(
          title: 'آخر الديون',
          subtitle:
              'المجموع: ${_totalOf(state, paid: false)} د.ع · أحدث الديون',
          rows: _recentRows(state, paid: false),
          color: const Color(0xFFE5736B),
          showPhone: true,
          onAll: () => _openFullList(state, paid: false),
        )),
      ]);

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: AppState.i,
        builder: (context, _) {
          final state = AppState.i;
          _brief = homeBriefing();
          return RefreshIndicator(
            onRefresh: state.refresh,
            child: ListView(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 128),
              children: [
                if (state.error != null) _errorBanner(state.error!),
                FadeSlideIn(index: 0, child: _greetingHeader()),
                FadeSlideIn(index: 1, child: _todayCard(state)),
                FadeSlideIn(index: 2, child: _debtRing()),
                FadeSlideIn(index: 3, child: _attentionSection()),
                const BackupWarning(),
                FadeSlideIn(index: 4, child: _actionsRow()),
                FadeSlideIn(index: 5, child: _statusRing(state)),
                FadeSlideIn(index: 6, child: _weekChart()),
                const Padding(
                  padding: EdgeInsets.fromLTRB(2, 0, 2, 8),
                  child: Text('آخر النشاط',
                      style:
                          TextStyle(fontSize: 18, fontWeight: FontWeight.w900)),
                ),
                _activitySection(state),
              ],
            ),
          );
        },
      );

  Widget _errorBanner(String message) => Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: const Color(0x22E5484D),
          borderRadius: BorderRadius.circular(16),
        ),
        child: Text(message, style: const TextStyle(color: Color(0xFFB42332))),
      );

  Widget _stat(
    String label,
    int count,
    List<Color> colors,
    IconData icon, {
    bool wide = false,
    VoidCallback? onTap,
  }) {
    final height = wide ? 142.0 : 124.0;
    return Container(
      height: height,
      margin: const EdgeInsets.all(5),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(25),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: colors,
        ),
        boxShadow: [
          BoxShadow(
            color: colors.first.withOpacity(.25),
            blurRadius: 18,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(25),
          child: Stack(
            clipBehavior: Clip.hardEdge,
            children: [
              Positioned(
                right: 12,
                top: 0,
                bottom: 0,
                child: Center(
                  child: AnimStatIcon(
                      icon: icon,
                      size: wide ? 58 : 52,
                      color: Colors.white.withOpacity(.26)),
                ),
              ),
              Positioned(
                left: -25,
                top: -34,
                child: _circle(105, .08),
              ),
              Padding(
                padding: const EdgeInsets.only(right: 62),
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      CountUp(
                        value: count,
                        style: TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w900,
                          fontSize: wide ? 47 : 41,
                          height: 1,
                          shadows: const [
                            Shadow(
                              color: Colors.black26,
                              blurRadius: 8,
                              offset: Offset(0, 2),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 9),
                      Text(
                        label,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _smallAction(IconData icon, String label, VoidCallback onTap) =>
      TextButton.icon(
        style: TextButton.styleFrom(
          backgroundColor:
              Theme.of(context).colorScheme.primary.withOpacity(.11),
          foregroundColor: Theme.of(context).colorScheme.primary,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          visualDensity: VisualDensity.compact,
          shape: const StadiumBorder(),
        ),
        onPressed: onTap,
        icon: Icon(icon, size: 17),
        label: Text(label,
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800)),
      );

  Widget _panelRow({
    required Color dot,
    required IconData icon,
    required Color tint,
    required String title,
    required String status,
    required Color statusColor,
    required String count,
    required VoidCallback onTap,
    Color? rowBg,
    bool first = false,
  }) {
    final cs = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
        decoration: BoxDecoration(
          color: rowBg,
          border: first
              ? null
              : Border(
                  top: BorderSide(color: cs.outlineVariant.withOpacity(.6))),
        ),
        child: Row(children: [
          Container(
              width: 10,
              height: 10,
              decoration: BoxDecoration(color: dot, shape: BoxShape.circle)),
          const SizedBox(width: 10),
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
                color: tint.withOpacity(.14),
                borderRadius: BorderRadius.circular(11)),
            child: Icon(icon, size: 20, color: tint),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title,
                  style: const TextStyle(
                      fontSize: 14.5, fontWeight: FontWeight.w800)),
              const SizedBox(height: 2),
              Text(status,
                  style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: statusColor)),
            ]),
          ),
          Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Text(count,
                style:
                    const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
            Text('مشترك',
                style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
          ]),
          const SizedBox(width: 6),
          Icon(Icons.chevron_left_rounded, color: cs.onSurfaceVariant),
        ]),
      ),
    );
  }

  Widget _smartPanels(AppState state) {
    final cs = Theme.of(context).colorScheme;
    const red = Color(0xFFD64545);
    const amber = Color(0xFFD9922B);
    const green = Color(0xFF1E9E6A);
    final nf = NumberFormat('#,##0', 'en');
    final owing = state.debtorsCount;
    final overdue = state.expiredDebtorsCount;
    final near = state.nearEnd;
    final expired = state.expired;
    final all = state.subs.length;
    final int active = all - expired < 0 ? 0 : all - expired;
    final pend = state.pendingExternal.length;

    // خطورة: 2 أحمر · 1 أصفر · 0 أخضر
    final debtSev = overdue > 0 ? 2 : (owing > 0 ? 1 : 0);
    final portalSev = pend > 0 ? 1 : (near > 0 ? 1 : 0);

    String debtStatus() {
      if (overdue > 0) {
        return '$overdue منتهين · الإجمالي ${_hideBalances ? '—' : nf.format(state.totalDebt)}';
      }
      if (owing > 0) {
        return 'الإجمالي ${_hideBalances ? '—' : nf.format(state.totalDebt)} د.ع';
      }
      return 'ماكو ديون';
    }

    String portalStatus() {
      final parts = <String>[];
      if (pend > 0) parts.add('$pend تفعيل خارجي');
      if (near > 0) parts.add('$near تنتهي قريباً');
      if (parts.isEmpty) parts.add('كل شي تمام');
      return parts.join(' · ');
    }

    Color sevColor(int v) => v == 2 ? red : (v == 1 ? amber : green);

    final rows = <(int, Widget Function(bool first))>[
      (
        debtSev,
        (first) => _panelRow(
              dot: sevColor(debtSev),
              icon: Icons.edit_note_rounded,
              tint: const Color(0xFF5B4BD6),
              title: 'المشتركون المديونون',
              status: debtStatus(),
              statusColor: sevColor(debtSev),
              count: '$owing',
              rowBg: debtSev == 2 ? red.withOpacity(.08) : null,
              first: first,
              onTap: () => _openSubscribers(debtsOnly: true),
            )
      ),
      (
        portalSev,
        (first) => _panelRow(
              dot: sevColor(portalSev),
              icon: Icons.public_rounded,
              tint: _blue,
              title: 'المشروع الوطني',
              status: portalStatus(),
              statusColor: sevColor(portalSev),
              count: '$all',
              rowBg: null,
              first: first,
              onTap: () => pend > 0
                  ? _push(const ExternalActivationsScreen())
                  : _openSubscribers(),
            )
      ),
    ]..sort((a, b) => b.$1.compareTo(a.$1));

    final summary = Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _deep,
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Text('مجموع المشتركين',
              style: TextStyle(
                  color: Colors.white.withOpacity(.85), fontSize: 12.5)),
          const Spacer(),
          Text('${rows.length} لوحات',
              style: TextStyle(
                  color: Colors.white.withOpacity(.85), fontSize: 12.5)),
        ]),
        const SizedBox(height: 2),
        Text(nf.format(all + 0),
            style: TextStyle(
                color: Colors.white, fontSize: 28, fontWeight: FontWeight.w800)),
        const SizedBox(height: 8),
        ClipRRect(
          borderRadius: BorderRadius.circular(99),
          child: SizedBox(
            height: 6,
            child: Row(children: [
              Expanded(
                  flex: active == 0 ? 1 : active,
                  child: Container(color: Colors.white)),
              const SizedBox(width: 2),
              Expanded(
                  flex: expired == 0 ? 1 : expired,
                  child: Container(color: Colors.white.withOpacity(.4))),
            ]),
          ),
        ),
        const SizedBox(height: 6),
        Row(children: [
          Text('$active فعّال',
              style: TextStyle(
                  color: Colors.white.withOpacity(.9), fontSize: 12)),
          const Spacer(),
          Text('$expired منتهي · $near قريب',
              style: TextStyle(
                  color: Colors.white.withOpacity(.9), fontSize: 12)),
        ]),
      ]),
    );

    Widget quick(IconData icon, String label, VoidCallback onTap) => Expanded(
          child: PressScale(
            onTap: onTap,
            child: Container(
              margin: const EdgeInsets.symmetric(horizontal: 3),
              padding: const EdgeInsets.symmetric(vertical: 10),
              decoration: BoxDecoration(
                color: cs.surface,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: cs.outlineVariant.withOpacity(.6)),
              ),
              child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                Icon(icon, size: 18, color: _blue),
                const SizedBox(width: 6),
                Text(label,
                    style: const TextStyle(
                        fontSize: 12.5, fontWeight: FontWeight.w700)),
              ]),
            ),
          ),
        );

    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      summary,
      Padding(
        padding: const EdgeInsets.fromLTRB(4, 0, 4, 6),
        child: Text('مرتبة حسب الحاجة',
            style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
      ),
      Container(
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: cs.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: cs.outlineVariant.withOpacity(.6)),
        ),
        child: Column(children: [
          for (var i = 0; i < rows.length; i++) rows[i].$2(i == 0),
        ]),
      ),
      const SizedBox(height: 10),
      Row(children: [
        quick(Icons.notifications_active_outlined, 'ذكّر المنتهين',
            () => _push(const ReminderSectionsScreen())),
        quick(Icons.south_rounded, 'سجّل واصل',
            () => _push(const DebtorsScreen(mode: DebtorsMode.payment))),
      ]),
    ]);
  }

  Widget _debtPanel(AppState state) {
    final owingCount = state.debtorsCount;
    final overdueCount = state.expiredDebtorsCount;
    return Container(
      height: 204,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(26),
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF34207C), Color(0xFF6047C8)],
        ),
        boxShadow: const [
          BoxShadow(
              color: Color(0x333B2B9B), blurRadius: 18, offset: Offset(0, 8)),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: () => _openSubscribers(debtsOnly: true),
          borderRadius: BorderRadius.circular(26),
          child: Stack(
            clipBehavior: Clip.hardEdge,
            children: [
              Positioned(
                right: -25,
                bottom: -54,
                child: Icon(Icons.receipt_long_rounded,
                    size: 180, color: Colors.white.withOpacity(.08)),
              ),
              Positioned(left: -24, top: -45, child: _circle(145, .07)),
              Padding(
                padding: const EdgeInsets.all(17),
                child: Column(
                  children: [
                    Row(children: [
                      const Icon(Icons.chevron_left_rounded,
                          color: Colors.white70, size: 25),
                      const Spacer(),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          const Text('المشتركون المديونون',
                              style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 18,
                                  fontWeight: FontWeight.w900)),
                          Text('متابعون محلياً من داخل التطبيق',
                              style: TextStyle(
                                  color: Colors.white.withOpacity(.75),
                                  fontSize: 12)),
                        ],
                      ),
                      const SizedBox(width: 10),
                      _glassIcon(Icons.edit_note_rounded),
                    ]),
                    const Spacer(),
                    Text('$owingCount',
                        style: const TextStyle(
                            color: Colors.white,
                            fontSize: 35,
                            fontWeight: FontWeight.w900,
                            height: 1)),
                    const SizedBox(height: 4),
                    Text('عدد المشتركين',
                        style: TextStyle(
                            color: Colors.white.withOpacity(.8), fontSize: 12)),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 7,
                      children: [
                        _statusPill('لا يوجد منتهٍ', overdueCount == 0,
                            const Color(0xFFFF6E79)),
                        _statusPill('لا يوجد قريب', state.nearEnd == 0,
                            const Color(0xFFFFC04D)),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _portalPanel(AppState state) => Container(
        height: 222,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(26),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color.lerp(_blue, Colors.black, .35)!, _blue],
          ),
          boxShadow: const [
            BoxShadow(
                color: Color(0x332778D1), blurRadius: 18, offset: Offset(0, 8)),
          ],
        ),
        child: Stack(
          clipBehavior: Clip.hardEdge,
          children: [
            Positioned(
              left: -22,
              bottom: -64,
              child: Icon(Icons.public_rounded,
                  size: 180, color: _on.withOpacity(.09)),
            ),
            Positioned(right: 50, top: -54, child: _circle(130, .06)),
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 17, 18, 15),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Row(children: [
                    _glassIcon(Icons.link_rounded, small: true),
                    const Spacer(),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text('المشروع الوطني',
                            style: TextStyle(
                                color: _on,
                                fontSize: 19,
                                fontWeight: FontWeight.w900)),
                        Text('FTTH - Earthlink',
                            style: TextStyle(
                                color: _on.withOpacity(.76),
                                fontSize: 13)),
                      ],
                    ),
                    const SizedBox(width: 9),
                    _glassIcon(Icons.public_rounded, small: true),
                  ]),
                  const Spacer(),
                  Text('الرصيد',
                      style: TextStyle(
                          color: _on.withOpacity(.76), fontSize: 13)),
                  const SizedBox(height: 3),
                  Text(
                    _hideBalances || state.balance == null
                        ? '— د.ع'
                        : '${NumberFormat('#,##0', 'en').format(state.balance)} د.ع',
                    style: TextStyle(
                        color: _on,
                        fontSize: 31,
                        fontWeight: FontWeight.w900),
                  ),
                  const SizedBox(height: 7),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        padding:
                            const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                        decoration: BoxDecoration(
                            color: _on.withOpacity(.18),
                            borderRadius: BorderRadius.circular(18)),
                        child: Text(
                          '${NumberFormat.decimalPattern('en').format(state.subs.length)} مشترك',
                          style: TextStyle(
                              color: _on, fontWeight: FontWeight.w700),
                        ),
                      ),
                      if (state.pendingExternal.isNotEmpty) ...[
                        const SizedBox(width: 9),
                        GestureDetector(
                          onTap: () => Navigator.of(context).push(
                            MaterialPageRoute<void>(
                                builder: (_) =>
                                    const ExternalActivationsScreen()),
                          ),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 5),
                            decoration: BoxDecoration(
                              color: const Color(0xFFF0A24B),
                              borderRadius: BorderRadius.circular(18),
                              border: Border.all(
                                  color: _on.withOpacity(.85),
                                  width: 1.4),
                            ),
                            child: Row(mainAxisSize: MainAxisSize.min, children: [
                              Text(
                                '${state.pendingExternal.length} تفعيل خارجي',
                                style: TextStyle(
                                    color: _on,
                                    fontWeight: FontWeight.w900),
                              ),
                              const SizedBox(width: 6),
                              Icon(Icons.cell_tower_rounded,
                                  color: _on, size: 17),
                            ]),
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      );

  Widget _localPanel(int count) => Container(
        height: 108,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(22),
          color: Theme.of(context).colorScheme.surface,
          border: Border.all(
              color: Theme.of(context).colorScheme.primary.withOpacity(.38),
              width: 1.4),
        ),
        child: Row(children: [
          Icon(Icons.chevron_left_rounded,
              color: Theme.of(context).colorScheme.primary, size: 27),
          const Spacer(),
          Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              const Text('المشتركون اليدويون',
                  style: TextStyle(fontWeight: FontWeight.w900, fontSize: 17)),
              Text('محفوظون محلياً · $count',
                  style: TextStyle(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                      fontSize: 12)),
            ],
          ),
          const SizedBox(width: 10),
          _glassIcon(Icons.people_alt_rounded,
              color: Theme.of(context).colorScheme.primary, small: true),
        ]),
      );

  Widget _addPanelTile() => OutlinedButton(
        style: OutlinedButton.styleFrom(
          side: BorderSide(
              color: Theme.of(context).colorScheme.primary.withOpacity(.55)),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(26)),
        ),
        onPressed: () => Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const LinkPanelScreen()),
        ),
        child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
          Icon(Icons.add_rounded,
              color: Theme.of(context).colorScheme.primary, size: 34),
          const SizedBox(height: 6),
          const Text('ربط لوحة جديدة',
              textAlign: TextAlign.center,
              style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
        ]),
      );

  int _activityTab = 0; // 0 الواصل · 1 الديون

  Widget _activitySection(AppState state) {
    final cs = Theme.of(context).colorScheme;
    Widget tab(int i, String label, String total, Color color) => Expanded(
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => setState(() => _activityTab = i),
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 8),
              decoration: BoxDecoration(
                color: _activityTab == i ? cs.surface : Colors.transparent,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Column(children: [
                Text(label,
                    style: TextStyle(
                        fontWeight: _activityTab == i
                            ? FontWeight.w900
                            : FontWeight.w600,
                        fontSize: 13.5)),
                Text(total,
                    style: TextStyle(
                        color: color, fontSize: 12, fontWeight: FontWeight.w800)),
              ]),
            ),
          ),
        );
    final paid = _activityTab == 0;
    return Column(children: [
      Container(
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          color: cs.surfaceContainerHighest.withOpacity(.6),
          borderRadius: BorderRadius.circular(15),
        ),
        child: Row(children: [
          tab(0, 'الواصل', '${_totalOf(state, paid: true)} د.ع',
              const Color(0xFF22A06B)),
          tab(1, 'الديون', '${_totalOf(state, paid: false)} د.ع',
              const Color(0xFFD64545)),
        ]),
      ),
      const SizedBox(height: 10),
      _recentCard(
        title: paid ? 'آخر الواصل' : 'آخر الديون',
        subtitle: paid ? 'أحدث الدفعات' : 'أحدث الديون',
        rows: _recentRows(state, paid: paid, limit: 3),
        color: paid ? const Color(0xFF22A06B) : const Color(0xFFE5736B),
        showPhone: !paid,
        onAll: () => _openFullList(state, paid: paid),
      ),
    ]);
  }

  Widget _addPanelButton() => OutlinedButton(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size.fromHeight(68),
          side: BorderSide(
              color: Theme.of(context).colorScheme.primary.withOpacity(.55)),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
        ),
        onPressed: () => Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const LinkPanelScreen()),
        ),
        child: Row(children: [
          Icon(Icons.add_rounded,
              color: Theme.of(context).colorScheme.primary, size: 29),
          const Spacer(),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              const Text('ربط لوحة جديدة',
                  style: TextStyle(fontWeight: FontWeight.w900, fontSize: 16)),
              Text('المشروع الوطني أو بوابة أخرى',
                  style: TextStyle(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                      fontSize: 12)),
            ],
          ),
          const SizedBox(width: 10),
        ]),
      );

  Widget _glassIcon(IconData icon, {bool small = false, Color? color}) =>
      Container(
        width: small ? 38 : 44,
        height: small ? 38 : 44,
        decoration: BoxDecoration(
          color: color == null
              ? Colors.white.withOpacity(.18)
              : color.withOpacity(.12),
          borderRadius: BorderRadius.circular(small ? 13 : 15),
        ),
        child: Icon(icon, color: color ?? Colors.white, size: small ? 21 : 25),
      );

  Widget _circle(double size, double opacity) => Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: Colors.white.withOpacity(opacity),
        ),
      );

  Widget _statusPill(String label, bool okay, Color color) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
            color: Colors.white.withOpacity(.17),
            borderRadius: BorderRadius.circular(20)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
          const SizedBox(width: 6),
          Text(label,
              style: const TextStyle(color: Colors.white, fontSize: 11)),
          const SizedBox(width: 4),
          Icon(okay ? Icons.check_circle : Icons.error,
              color: okay ? Colors.greenAccent : color, size: 13),
        ]),
      );
}

class _ActivationDetailScreen extends StatelessWidget {
  const _ActivationDetailScreen({
    required this.title,
    required this.item,
    required this.color,
    required this.date,
    required this.name,
  });

  final String title;
  final Map<String, dynamic> item;
  final Color color;
  final DateTime? date;
  final String name;

  String _value(List<Object?> candidates) {
    for (final candidate in candidates) {
      if (candidate == null) continue;
      if (candidate is Map) {
        for (final key in ['displayValue', 'name', 'title', 'value']) {
          final nested = candidate[key];
          if (nested != null && '$nested'.trim().isNotEmpty) {
            return '$nested'.trim();
          }
        }
      } else if ('$candidate'.trim().isNotEmpty && '$candidate' != 'null') {
        return '$candidate'.trim();
      }
    }
    return '';
  }

  @override
  Widget build(BuildContext context) {
    final amountValue = item['amount'];
    final amount = amountValue is num
        ? amountValue.toDouble()
        : double.tryParse(
              '$amountValue'.replaceAll(',', '').replaceAll('.', ''),
            ) ??
            0;
    final receivedFrom = _value([
      item['receivedFrom'],
      item['payerName'],
      item['paidBy'],
      item['payer'],
      item['receivedFromName'],
      item['customerName'],
      item['subscriberName'],
    ]);
    final collectedBy = _value([
      item['collectedBy'],
      item['agentName'],
      item['collectorName'],
      item['receivedBy'],
      item['receivedByName'],
      item['employeeName'],
      item['staffName'],
      item['cashierName'],
      item['createdBy'],
      item['operatorName'],
    ]);
    final formattedDate = date == null || date!.millisecondsSinceEpoch == 0
        ? _value([item['date'], item['createdAt'], item['timestamp']])
        : _fmt12(date!);
    final fields = <(String, String)>[
      ('اسم المشترك', name.isEmpty ? 'غير محفوظ' : name),
      (
        'اليوزر',
        _value([item['username'], item['user'], AppState.i.usernameForTx(item)])
                .isEmpty
            ? 'غير محفوظ'
            : _value(
                [item['username'], item['user'], AppState.i.usernameForTx(item)])
      ),
      ('المبلغ', '${NumberFormat('#,##0', 'en').format(amount)} د.ع'),
      ('التاريخ', formattedDate.isEmpty ? 'غير محفوظ' : formattedDate),
      (
        'استلمت من',
        receivedFrom.isEmpty ? 'غير محفوظ في النسخة القديمة' : receivedFrom
      ),
      (
        'بواسطة',
        collectedBy.isEmpty ? 'غير محفوظ في النسخة القديمة' : collectedBy
      ),
      if (_value([item['description'], item['note'], item['details']])
          .isNotEmpty)
        (
          'الملاحظات',
          _value([item['description'], item['note'], item['details']])
        ),
    ];
    return Scaffold(
      appBar: AppBar(title: Text(title), centerTitle: true),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Container(
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              color: color.withOpacity(.12),
              borderRadius: BorderRadius.circular(22),
              border: Border.all(color: color.withOpacity(.45)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(title,
                    textAlign: TextAlign.right,
                    style: TextStyle(
                        color: color,
                        fontSize: 18,
                        fontWeight: FontWeight.w900)),
                const SizedBox(height: 8),
                Text(name.isEmpty ? 'المشترك غير معروف' : name,
                    textAlign: TextAlign.right,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 16, fontWeight: FontWeight.w800)),
                const SizedBox(height: 4),
                Text('${NumberFormat('#,##0', 'en').format(amount)} د.ع',
                    textAlign: TextAlign.right,
                    style: TextStyle(
                        color: color,
                        fontSize: 20,
                        fontWeight: FontWeight.w900)),
              ],
            ),
          ),
          const SizedBox(height: 14),
          Card(
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                for (var index = 0; index < fields.length; index++) ...[
                  Padding(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 15, vertical: 14),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Text(fields[index].$2,
                              textAlign: TextAlign.left,
                              style: const TextStyle(
                                  fontSize: 14, fontWeight: FontWeight.w600)),
                        ),
                        const SizedBox(width: 12),
                        Text(fields[index].$1,
                            textAlign: TextAlign.right,
                            style: TextStyle(
                                color: Theme.of(context)
                                    .colorScheme
                                    .onSurfaceVariant,
                                fontSize: 13,
                                fontWeight: FontWeight.w700)),
                      ],
                    ),
                  ),
                  if (index != fields.length - 1)
                    const Divider(height: 1, indent: 14, endIndent: 14),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}


class _FullRecentScreen extends StatelessWidget {
  final String title;
  final Color color;
  final bool showPhone;
  final List<Map<String, dynamic>> rows;
  const _FullRecentScreen({
    required this.title,
    required this.color,
    required this.showPhone,
    required this.rows,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final total =
        rows.fold<double>(0, (n, r) => n + ((r['amount'] as num?)?.toDouble() ?? 0));
    return Scaffold(
      appBar: AppBar(
        title: Text('$title (${rows.length})'),
        actions: [
          if (showPhone && rows.isNotEmpty) ...[
            IconButton(
              tooltip: 'استئناف الكل',
              onPressed: () => _bulkSuspend(context, rows, suspend: false),
              icon: const Icon(Icons.play_circle_outline_rounded),
            ),
            IconButton(
              tooltip: 'تعليق الكل',
              onPressed: () => _bulkSuspend(context, rows),
              icon: const Icon(Icons.pause_circle_outline_rounded),
            ),
          ],
        ],
      ),
      body: rows.isEmpty
          ? const Center(child: Text('لا توجد بيانات بعد'))
          : ListView(
              padding: const EdgeInsets.all(12),
              children: [
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                    'المجموع: ${NumberFormat('#,##0', 'en').format(total)} د.ع',
                    style: TextStyle(
                        color: color, fontWeight: FontWeight.w900),
                  ),
                ),
                for (final r in rows)
                  Card(
                    child: ListTile(
                      title: Text(
                        '${r['name']}'.isEmpty ? 'غير معروف' : '${r['name']}',
                        style: const TextStyle(fontWeight: FontWeight.w800),
                      ),
                      subtitle: Text(
                        [
                          if (showPhone && '${r['phone']}'.isNotEmpty)
                            '${r['phone']}',
                          DateFormat('yyyy/MM/dd · h:mm a', 'en')
                              .format(r['date'] as DateTime)
                              .replaceAll('AM', 'ص')
                              .replaceAll('PM', 'م'),
                        ].join(' · '),
                        style: TextStyle(
                            color: scheme.onSurfaceVariant, fontSize: 11),
                      ),
                      trailing: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text(
                            '${NumberFormat('#,##0', 'en').format(r['amount'])} د.ع',
                            style: TextStyle(
                                color: color, fontWeight: FontWeight.w900),
                          ),
                          if (showPhone && '${r['portalId']}'.isNotEmpty)
                            _SuspendChip(
                              portalId: '${r['portalId']}',
                              customerId: '${r['portalCustomerId']}',
                            ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
    );
  }
}

String _fmt12(DateTime d) {
  final l = d.toLocal();
  final h = l.hour % 12 == 0 ? 12 : l.hour % 12;
  final m = l.minute.toString().padLeft(2, '0');
  return '${DateFormat('yyyy/MM/dd', 'en').format(l)} · $h:$m ${l.hour < 12 ? 'ص' : 'م'}';
}


/// زر تعليق/استئناف الاشتراك مباشرة من قائمة المديونين.
class _SuspendChip extends StatefulWidget {
  final String portalId, customerId;
  const _SuspendChip({required this.portalId, required this.customerId});

  @override
  State<_SuspendChip> createState() => _SuspendChipState();
}

class _SuspendChipState extends State<_SuspendChip> {
  bool _busy = false;
  late bool _suspended = AppState.i.subscriptionSuspended(widget.portalId);

  Future<void> _toggle() async {
    if (_busy) return;
    final suspend = !_suspended;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(suspend ? 'تعليق الاشتراك؟' : 'استئناف الاشتراك؟'),
        content: Text(suspend
            ? 'سيتم إرسال طلب تعليق الاشتراك إلى بوابة المشروع الوطني.'
            : 'سيتم إرسال طلب استئناف الاشتراك إلى بوابة المشروع الوطني.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('إلغاء')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(suspend ? 'تعليق' : 'استئناف')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busy = true);
    String? msg;
    try {
      final api = AppState.i.api;
      if (suspend) {
        await api.suspendSubscription(widget.portalId);
      } else {
        await api.unsuspendSubscription(widget.portalId);
      }
      final verified =
          await api.subscriptionSuspended(widget.portalId, widget.customerId);
      if (verified == null) {
        msg = 'وصل الطلب للبوابة، لكن تعذر تأكيد الحالة.';
      } else {
        await AppState.i.setSubscriptionSuspended(widget.portalId, verified);
        if (mounted) setState(() => _suspended = verified);
        msg = verified == suspend
            ? (verified ? 'تم تعليق الاشتراك' : 'تم استئناف الاشتراك')
            : 'حالة البوابة بعد الطلب: ${verified ? 'معلّق' : 'مستأنف'}';
      }
    } catch (_) {
      msg = 'تعذر تنفيذ الطلب. تأكد من اتصال البوابة وحاول مرة ثانية.';
    }
    if (mounted) {
      setState(() => _busy = false);
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(msg ?? '')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final c = _suspended ? const Color(0xFF1E9E6A) : const Color(0xFFD64545);
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: _toggle,
      child: Padding(
        padding: const EdgeInsets.only(top: 6),
        child: _busy
            ? SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 2, color: cs.primary))
            : Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                decoration: BoxDecoration(
                  color: c.withOpacity(.14),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: c.withOpacity(.7)),
                ),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(
                      _suspended
                          ? Icons.play_arrow_rounded
                          : Icons.pause_rounded,
                      size: 16,
                      color: c),
                  const SizedBox(width: 4),
                  Text(_suspended ? 'استئناف' : 'تعليق',
                      style: TextStyle(
                          color: c,
                          fontSize: 13,
                          fontWeight: FontWeight.w800)),
                ]),
              ),
      ),
    );
  }
}


/// تعليق كل المديونين دفعة وحدة (مع تأكيد واضح واستثناء أصحاب وعد التسديد).
Future<void> _bulkSuspend(
    BuildContext context, List<Map<String, dynamic>> rows,
    {bool suspend = true}) async {
  final st = AppState.i;
  final today = DateTime.now();
  final day = DateTime(today.year, today.month, today.day);
  final seen = <String>{};
  final all = <Map<String, dynamic>>[];
  var linkedOnly = 0;
  for (final r in rows) {
    final pid = '${r['portalId']}';
    if (pid.isEmpty) continue;
    linkedOnly++;
    if (!seen.add(pid) || st.subscriptionSuspended(pid) == suspend) continue;
    all.add(r);
  }
  bool hasLivePromise(Map<String, dynamic> r) {
    final d = st.promiseFor('${r['portalId']}');
    return d != null && DateTime(d.year, d.month, d.day).isAfter(day);
  }

  // المستثنون: يبدأ بأصحاب وعد التسديد الساري عند التعليق، وتكدر تعدّل يدوياً
  final excluded = <String>{
    if (suspend)
      for (final r in all)
        if (hasLivePromise(r)) '${r['portalId']}',
  };
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(builder: (ctx, setS) {
      final n = all.where((r) => !excluded.contains('${r['portalId']}')).length;
      return AlertDialog(
        title: Text(suspend ? 'تعليق المديونين' : 'استئناف المعلّقين'),
        content: SizedBox(
          width: double.maxFinite,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(
                suspend
                    ? 'ألغِ التحديد عن من تريد استثناءه. المحدد سيُرسل طلب تعليقه إلى بوابة المشروع الوطني ويُقطع عنه الخدمة.'
                    : 'ألغِ التحديد عن من تريد استثناءه. المحدد سيُرسل طلب استئنافه إلى البوابة وترجع له الخدمة.',
                style: const TextStyle(fontSize: 13)),
            if (suspend)
              Text('أصحاب وعد التسديد الساري مستثنون تلقائياً.',
                  style: const TextStyle(fontSize: 12)),
            const SizedBox(height: 6),
            if (all.isEmpty)
              const Padding(
                  padding: EdgeInsets.all(12), child: Text('ماكو مشتركين مناسبين.'))
            else
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 300),
                child: ListView(shrinkWrap: true, children: [
                  for (final r in all)
                    CheckboxListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      controlAffinity: ListTileControlAffinity.leading,
                      value: !excluded.contains('${r['portalId']}'),
                      onChanged: (v) => setS(() {
                        if (v == true) {
                          excluded.remove('${r['portalId']}');
                        } else {
                          excluded.add('${r['portalId']}');
                        }
                      }),
                      title: Text('${r['name']}'.isEmpty ? 'غير معروف' : '${r['name']}',
                          style: const TextStyle(fontSize: 13.5)),
                      subtitle: Text(
                          '${NumberFormat('#,##0', 'en').format(r['amount'])} د.ع'
                          '${suspend && hasLivePromise(r) ? ' · وعد تسديد' : ''}',
                          style: const TextStyle(fontSize: 11.5)),
                    ),
                ]),
              ),
            if (linkedOnly < rows.length)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                    '${rows.length - linkedOnly} غير مربوطين بالبوابة وسيُتخطّون.',
                    style: const TextStyle(fontSize: 12)),
              ),
          ]),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('إلغاء')),
          FilledButton(
              onPressed: n == 0 ? null : () => Navigator.pop(ctx, true),
              child: Text(suspend ? 'تعليق $n' : 'استئناف $n')),
        ],
      );
    }),
  );
  if (confirmed != true || !context.mounted) return;
  final targets =
      all.where((r) => !excluded.contains('${r['portalId']}')).toList();
  final progress = ValueNotifier<int>(0);
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => AlertDialog(
      title: Text(suspend ? 'جاري التعليق…' : 'جاري الاستئناف…'),
      content: ValueListenableBuilder<int>(
        valueListenable: progress,
        builder: (_, v, __) => Column(mainAxisSize: MainAxisSize.min, children: [
          LinearProgressIndicator(value: targets.isEmpty ? 1 : v / targets.length),
          const SizedBox(height: 10),
          Text('$v من ${targets.length}'),
        ]),
      ),
    ),
  );
  var ok = 0, failed = 0;
  var sessionExpired = false;
  for (final r in targets) {
    final pid = '${r['portalId']}';
    try {
      if (suspend) {
        await st.api.suspendSubscription(pid);
      } else {
        await st.api.unsuspendSubscription(pid);
      }
      final v = await st.api.subscriptionSuspended(pid, '${r['portalCustomerId']}');
      if (v == suspend) {
        await st.setSubscriptionSuspended(pid, suspend);
        ok++;
      } else {
        failed++;
      }
    } catch (e) {
      failed++;
      if (e is FtthApiException && e.status == 401) {
        sessionExpired = true;
      }
    }
    progress.value++;
    if (sessionExpired) break;
    await Future<void>.delayed(const Duration(milliseconds: 250));
  }
  if (!context.mounted) return;
  Navigator.of(context, rootNavigator: true).pop();
  await showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(suspend ? 'انتهى التعليق' : 'انتهى الاستئناف'),
      content: Text('${suspend ? 'تم تعليق' : 'تم استئناف'} $ok · فشل $failed'
          '${sessionExpired ? '\nانتهت جلسة البوابة، أعد ربط حساب الوكيل.' : ''}'),
      actions: [
        FilledButton(
            onPressed: () => Navigator.pop(ctx), child: const Text('تمام')),
      ],
    ),
  );
  if (context.mounted) Navigator.pop(context);
}


class _RingSeg {
  final String key;
  final String label;
  final int count;
  final Color color;
  const _RingSeg(this.key, this.label, this.count, this.color);
}

class _RingPainter extends CustomPainter {
  final List<_RingSeg> segs;
  final String selected;
  final Color track;
  _RingPainter(this.segs, this.selected, this.track);

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    const base = 11.0;
    final radius = size.width / 2 - 10;
    final rect = Rect.fromCircle(center: center, radius: radius);
    canvas.drawCircle(
        center,
        radius,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = base
          ..color = track);
    final total = segs.fold<int>(0, (a, b) => a + b.count);
    if (total == 0) return;
    const gap = 0.05;
    var start = -math.pi / 2;
    for (final g in segs) {
      if (g.count == 0) continue;
      final sweep = g.count / total * 2 * math.pi;
      final isSel = g.key == selected;
      canvas.drawArc(
          rect,
          start + gap / 2,
          math.max(sweep - gap, 0.01),
          false,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeCap = StrokeCap.butt
            ..strokeWidth = isSel ? base + 5 : base
            ..color = g.color.withOpacity(isSel ? 1 : .55));
      start += sweep;
    }
  }

  @override
  bool shouldRepaint(_RingPainter old) =>
      old.selected != selected || old.segs != segs || old.track != track;
}
