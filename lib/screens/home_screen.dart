import 'debt_control_screen.dart';
import '../core/i18n.dart';
import 'cycle_debt_rows.dart';
import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../services/app_state.dart';
import '../services/ftth_api.dart' show PortalSessionState;
import '../core/status_palette.dart';
import '../core/theme.dart';
import '../services/smart/smart_engine.dart';
import '../services/smart/smart_index.dart';
import 'link_panel_screen.dart';
import 'speed_test_screen.dart';
import '../widgets/fx.dart';
import '../widgets/tasks_header.dart';
import '../widgets/task_card.dart';
import 'sync_progress_screen.dart';
import 'external_activations_screen.dart';
import 'financial_center_screen.dart';
import 'global_search_screen.dart';
import 'insights_screens.dart';
import 'ops_log_screen.dart';
import 'finance_detail_screen.dart';
import '../services/finance/finance_engine.dart';
import '../services/finance/finance_time.dart';
import 'received_screen.dart';
import 'notification_center_screen.dart';
import 'tickets_screen.dart';
import 'shell.dart';
import '../core/semantic_colors.dart';

/// أقسام الرئيسية بترتيبها الافتراضي.
const homeSectionKeys = <String>[
  'summary',
  'tasks',
  'stats',
  'finance',
  'actions',
  'national',
  'collection',
  'chart',
  'activity',
];

/// مفاتيح الإجراءات السريعة وترتيبها الافتراضي.
const homeActionKeys = <String>[
  'renew',
  'pay',
  'remind',
  'check',
  'reports',
  'whatsapp',
];

/// نفس منطق normalizeHomeLayout للإجراءات السريعة (settings['homeActions']).
({List<String> order, Set<String> hidden}) normalizeHomeActions(Object? raw) {
  final order = <String>[];
  final hidden = <String>{};
  if (raw is Map) {
    final o = raw['order'];
    if (o is List) {
      for (final k in o) {
        if (homeActionKeys.contains(k) && !order.contains('$k')) order.add('$k');
      }
    }
    final h = raw['hidden'];
    if (h is List) {
      for (final k in h) {
        if (homeActionKeys.contains(k)) hidden.add('$k');
      }
    }
  }
  for (final k in homeActionKeys) {
    if (!order.contains(k)) order.add(k);
  }
  return (order: order, hidden: hidden);
}

/// يقرأ تفضيل الرئيسية المحفوظ (settings['homeLayout']) ويصحّحه: يتجاهل المفاتيح
/// المجهولة والمكررة ويضيف أي قسم ناقص في آخر الترتيب.
({List<String> order, Set<String> hidden}) normalizeHomeLayout(Object? raw) {
  final order = <String>[];
  final hidden = <String>{};
  if (raw is Map) {
    final o = raw['order'];
    if (o is List) {
      for (final k in o) {
        if (homeSectionKeys.contains(k) && !order.contains('$k')) {
          order.add('$k');
        }
      }
    }
    final h = raw['hidden'];
    if (h is List) {
      for (final k in h) {
        if (homeSectionKeys.contains(k)) hidden.add('$k');
      }
    }
  }
  for (final k in homeSectionKeys) {
    if (!order.contains(k)) order.add(k);
  }
  return (order: order, hidden: hidden);
}

class HomeScreen extends StatefulWidget {
  final void Function(bool debtsOnly, String filter, String sort)
      onOpenSubscribers;

  /// false في الاختبارات: بلا قياس ping ولا طلبات شبكة خلفية.
  @visibleForTesting
  final bool liveChecks;
  final Widget? globalSearch;
  const HomeScreen(
      {super.key, required this.onOpenSubscribers, this.liveChecks = true, this.globalSearch});
  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int _chartDays = 7;
  final ValueNotifier<int?> _ping = ValueNotifier<int?>(null);
  Timer? _pingTimer;
  bool _hideBalances = false;
  int _waitingTickets = 0;
  dynamic _brief; // ملخص اليوم يُحسب مرة واحدة لكل رسم

  @override
  void initState() {
    super.initState();
    if (!widget.liveChecks) return;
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
    _ping.dispose();
    super.dispose();
  }

  Future<void> _measurePing() async {
    final sw = Stopwatch()..start();
    try {
      final sock = await Socket.connect('1.1.1.1', 443,
          timeout: const Duration(seconds: 3));
      sock.destroy();
      if (mounted) _ping.value = sw.elapsedMilliseconds;
    } catch (_) {
      if (mounted) _ping.value = null;
    }
  }

  Future<void> _loadWaitingTickets() async {
    // الوضع المركزي: لا يتصل الجهاز بالبوابة مباشرة (جلستها بالسيرفر).
    if (AppState.i.centralMode) return;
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
  String _updatedAgo(AppState state) {
    if (state.loading) return 'دا يحدّث…';
    switch (state.portalSession) {
      case PortalSessionState.needsReauth:
        return Tr.t('انتهت جلسة البوابة · أعد المصادقة من إدارة الحساب');
      case PortalSessionState.offline:
        return Tr.t('انقطاع مؤقت عن البوابة · تُعرض البيانات المحفوظة');
      default:
        break;
    }
    final t = state.lastRefreshAt;
    if (t == null) return 'لم يُحدَّث بعد';
    final m = DateTime.now().difference(t).inMinutes;
    if (m < 1) return 'محدّث هسه';
    if (m == 1) return 'محدّث قبل دقيقة';
    if (m == 2) return 'محدّث قبل دقيقتين';
    if (m < 11) return Tr.p('محدّث قبل {0} دقائق', [m]);
    if (m < 60) return Tr.p('محدّث قبل {0} دقيقة', [m]);
    final h = m ~/ 60;
    if (h == 1) return 'محدّث قبل ساعة';
    if (h == 2) return 'محدّث قبل ساعتين';
    if (h < 11) return Tr.p('محدّث قبل {0} ساعات', [h]);
    if (h < 24) return Tr.p('محدّث قبل {0} ساعة', [h]);
    return Tr.p('محدّث قبل {0} يوم', [h ~/ 24]);
  }


  String _money(num v) => NumberFormat('#,###', 'en').format(v);

  void _push(Widget w) =>
      Navigator.of(context).push(MaterialPageRoute(builder: (_) => w));


  Widget _weekChart() {
    final cs = Theme.of(context).colorScheme;
    final days = _chartDays;
    final data = revenueByDay(days);
    final maxV = data.fold<double>(0, (m, v) => v > m ? v : m);
    final total = data.fold<double>(0, (a, v) => a + v);
    const names = ['إث', 'ثل', 'أر', 'خم', 'جم', 'سب', 'أح'];
    final today = DateTime.now();
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: cs.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: cs.outlineVariant.withOpacity(.6)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Flexible(
            child: Text(Tr.p('الدخل · آخر {0} يوم', [days]),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant)),
          ),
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
        Text(_hideBalances ? '—' : Tr.p('{0} د.ع', [_money(total)]),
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




  Widget _attentionSection() {
    final cs = Theme.of(context).colorScheme;
    Widget row(IconData icon, Color tint, int? count, String title, String sub,
            VoidCallback onTap, {Widget? extra, bool pulse = false}) =>
        PressScale(
          onTap: onTap,
          child: TaskCard(
            icon: icon,
            tint: tint,
            count: count,
            title: title,
            sub: sub,
            badge: pulse ? const PulseDot() : null,
            extra: extra,
          ),
        );
    final now = DateTime.now();
    final rebateDue = now.day >= 17 && !AppState.i.rebateHandledThisMonth();
    final pend = AppState.i.pendingExternal.length;
    final reviewOps = AppState.i.reviewIntentCount;
    final activeOps = AppState.i.pendingDebtIntentCount;
    final index = SmartIndex.of(AppState.i);
    final sc = index.counts();
    final networkCount = index.rows.where((row) =>
        row.verdict.weakSignal || row.verdict.offline).length;
    Color tint(StatusKind k) => StatusPalette.of(cs, k).fg;
    final rows = <Widget>[
      if (sc.expired > 0)
        row(Icons.autorenew_rounded, tint(StatusKind.expired), sc.expired,
            'اشتراكات منتهية', 'تحتاج تجديد',
            () => _openSubscribers(filter: 'expired', sort: 'expired')),
      if (sc.needReminder > 0)
        row(Icons.notifications_active_outlined, tint(StatusKind.nearEnd),
            sc.needReminder, 'مشتركين يحتاجون تذكير',
            'حدّد وأرسل التذكيرات من القائمة',
            () => _openSubscribers(filter: 'remind')),
      if (sc.debtors > 0)
        row(Icons.account_balance_wallet_outlined, tint(StatusKind.debt), sc.debtors,
            'المديونون', Tr.p('{0} د.ع', [NumberFormat.decimalPattern('en').format(sc.debtTotal)]),
            () => _push(const DebtControlScreen())),
      if (networkCount > 0)
        row(Icons.network_check_rounded, tint(StatusKind.technical), networkCount,
            'مشاكل الشبكة', 'الإشارة الضعيفة والانقطاع',
            () => _openSubscribers(filter: 'network')),
      if (pend > 0)
        row(Icons.public_rounded, _blue, pend, 'تفعيل خارجي ينتظر مراجعتك',
            '', () => _push(const ExternalActivationsScreen())),
      if (_waitingTickets > 0)
        row(Icons.confirmation_number_outlined, SemanticColors.of(context).warn,
            _waitingTickets, 'تذاكر تنتظر ردك', 'افتح الصيانة وردّ',
            () => _push(const TicketsScreen())),
      if (reviewOps > 0)
        row(Icons.sync_problem_rounded, const Color(0xFFD64545), reviewOps,
            'عمليات مالية تحتاج مراجعة', 'افتح المركز المالي',
            () => _push(const FinancialCenterScreen()), pulse: true)
      else if (activeOps > 0)
        row(Icons.hourglass_top_rounded, SemanticColors.of(context).warn, activeOps,
            'عمليات مالية قيد التنفيذ', 'افتح المركز المالي',
            () => _push(const FinancialCenterScreen())),
      if (rebateDue)
        row(Icons.savings_rounded, const Color(0xFF1E9E6A), null,
            'نزل راجع الشركة؟ سجّله', 'وقارنه بعدد المفعّلين',
            () => _push(const ReportScreen())),
    ];
    if (rows.isEmpty) {
      return _card(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          TasksHeader(count: 0),
          const SizedBox(height: 4),
          Text(Tr.t('ماكو شي ينتظرك، كل شي تمام'),
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
        ]),
      );
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(2, 0, 2, 8),
        child: TasksHeader(count: rows.length),
      ),
      ...rows,
      const SizedBox(height: 2),
    ]);
  }

  void _openSubscribers(
          {bool debtsOnly = false,
          String filter = 'all',
          String sort = 'name'}) =>
      widget.onOpenSubscribers(debtsOnly, filter, sort);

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

  // ───────────────────────── الرئيسية الجديدة (Smart Agent Dashboard) ─────────────────────────

  static const _sectionKeys = homeSectionKeys;
  static const _sectionNames = {
    'summary': 'إجمالي المشتركين',
    'national': 'المشروع الوطني',
    'finance': 'الإدارة المالية',
    'actions': 'إجراءات سريعة',
    'tasks': 'شغلك اليوم',
    'stats': 'إحصائيات المشتركين',
    'collection': 'تحصيل الديون',
    'chart': 'رسم الدخل',
    'activity': 'آخر النشاطات',
  };

  ({List<String> order, Set<String> hidden}) _layout() =>
      normalizeHomeLayout(AppState.i.settings['homeLayout']);

  void _customize() {
    final lay = _layout();
    final order = [...lay.order];
    final hidden = {...lay.hidden};
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setS) {
        void save() => AppState.i.setSetting('homeLayout', {
              'order': List<String>.from(order),
              'hidden': hidden.toList(),
            });
        return SafeArea(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Padding(
              padding: EdgeInsets.fromLTRB(20, 0, 20, 4),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: Text(Tr.t('ترتيب وإظهار أقسام الرئيسية'),
                    style:
                        TextStyle(fontSize: 16, fontWeight: FontWeight.w900)),
              ),
            ),
            Flexible(
              child: ReorderableListView(
                shrinkWrap: true,
                buildDefaultDragHandles: false,
                onReorder: (a, b) {
                  setS(() {
                    final to = b > a ? b - 1 : b;
                    order.insert(to, order.removeAt(a));
                  });
                  save();
                },
                children: [
                  for (var i = 0; i < order.length; i++)
                    SwitchListTile(
                      key: ValueKey(order[i]),
                      secondary: ReorderableDragStartListener(
                          index: i,
                          child: const Icon(Icons.drag_handle_rounded)),
                      title: Text(_sectionNames[order[i]] ?? order[i]),
                      value: !hidden.contains(order[i]),
                      onChanged: (v) {
                        setS(() {
                          if (v) {
                            hidden.remove(order[i]);
                          } else {
                            hidden.add(order[i]);
                          }
                        });
                        save();
                      },
                    ),
                ],
              ),
            ),
            ListTile(
              leading: const Icon(Icons.bolt_rounded),
              title: Text(Tr.t('تخصيص الإجراءات السريعة')),
              onTap: () {
                Navigator.pop(ctx);
                _customizeActions();
              },
            ),
            TextButton(
              onPressed: () {
                setS(() {
                  order
                    ..clear()
                    ..addAll(_sectionKeys);
                  hidden.clear();
                });
                save();
              },
              child: Text(Tr.t('استعادة الترتيب الافتراضي')),
            ),
          ]),
        );
      }),
    );
  }

  void _customizeActions() {
    const names = {
      'renew': 'تجديد اشتراك',
      'pay': 'سجل تسديد',
      'remind': 'إرسال تذكير',
      'check': 'فحص الخدمة',
      'reports': 'التقارير',
      'whatsapp': 'واتساب',
    };
    final lay = _actionLayout();
    final order = [...lay.order];
    final hidden = {...lay.hidden};
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setS) {
        void save() => AppState.i.setSetting('homeActions', {
              'order': List<String>.from(order),
              'hidden': hidden.toList(),
            });
        return SafeArea(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Padding(
              padding: EdgeInsets.fromLTRB(20, 0, 20, 4),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: Text(Tr.t('الإجراءات السريعة'),
                    style:
                        TextStyle(fontSize: 16, fontWeight: FontWeight.w900)),
              ),
            ),
            Flexible(
              child: ReorderableListView(
                shrinkWrap: true,
                buildDefaultDragHandles: false,
                onReorder: (a, b) {
                  setS(() {
                    final to = b > a ? b - 1 : b;
                    order.insert(to, order.removeAt(a));
                  });
                  save();
                },
                children: [
                  for (var i = 0; i < order.length; i++)
                    SwitchListTile(
                      key: ValueKey(order[i]),
                      secondary: ReorderableDragStartListener(
                          index: i,
                          child: const Icon(Icons.drag_handle_rounded)),
                      title: Text(names[order[i]] ?? order[i]),
                      value: !hidden.contains(order[i]),
                      onChanged: (v) {
                        setS(() {
                          if (v) {
                            hidden.remove(order[i]);
                          } else {
                            hidden.add(order[i]);
                          }
                        });
                        save();
                      },
                    ),
                ],
              ),
            ),
          ]),
        );
      }),
    );
  }

  Widget _card({required Widget child, VoidCallback? onTap}) {
    final cs = Theme.of(context).colorScheme;
    final box = Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: cs.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: cs.outlineVariant.withOpacity(.6)),
      ),
      child: child,
    );
    return onTap == null ? box : PressScale(onTap: onTap, child: box);
  }

  Widget _topBar(AppState state) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(children: [
        Row(children: [
          IconButton(
            tooltip: Tr.t('القائمة'),
            onPressed: () => Scaffold.of(context).openDrawer(),
            icon: const Icon(Icons.menu_rounded),
          ),
          Expanded(
            child: InkWell(
              borderRadius: BorderRadius.circular(14),
              onTap: () => _push(widget.globalSearch ?? const GlobalSearchScreen()),
              child: Container(
                height: 42,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                decoration: BoxDecoration(
                  color: cs.surfaceContainerHighest.withOpacity(.6),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Row(children: [
                  Icon(Icons.search_rounded,
                      size: 20, color: cs.onSurfaceVariant),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(Tr.t('ابحث عن أي شي بالتطبيق…'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 13, color: cs.onSurfaceVariant)),
                  ),
                ]),
              ),
            ),
          ),
          ListenableBuilder(
            listenable: state.notifications,
            builder: (_, __) {
              final n = state.notifications.unreadCount;
              return IconButton(
                tooltip: Tr.t('الإشعارات'),
                onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
                    settings: const RouteSettings(
                        name: NotificationNavigator.centerRouteName),
                    builder: (_) => const NotificationCenterScreen())),
                icon: Badge(
                  label: Text('$n'),
                  isLabelVisible: n > 0,
                  child: const Icon(Icons.notifications_none_rounded),
                ),
              );
            },
          ),
          if (state.lastSyncFailed && !state.loading)
            IconButton(
              tooltip: Tr.t('تحديث'),
              onPressed: state.refresh,
              icon: const Icon(Icons.refresh_rounded),
            ),
          IconButton(
            tooltip: Tr.t('تخصيص الرئيسية'),
            onPressed: _customize,
            icon: const Icon(Icons.tune_rounded),
          ),
        ]),
        InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: () => _push(const SyncProgressScreen()),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: Row(children: [
              // الشبكة: يُعاد رسم هذا الجزء فقط عند تغيّر قياس الـ ping
              ValueListenableBuilder<int?>(
                valueListenable: _ping,
                builder: (_, ms, __) {
                  final ok = ms != null;
                  final c =
                      ok ? const Color(0xFF1E9E6A) : const Color(0xFFD64545);
                  return Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(Icons.circle, size: 8, color: c),
                    const SizedBox(width: 6),
                    Text(ok ? Tr.p('الشبكة متصلة · {0}ms', [ms]) : 'ماكو اتصال',
                        style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: c)),
                  ]);
                },
              ),
              const SizedBox(width: 10),
              Icon(Icons.sync_rounded, size: 14, color: cs.onSurfaceVariant),
              const SizedBox(width: 4),
              Expanded(
                child: Text(_updatedAgo(state),
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 12,
                        color: state.error != null
                            ? const Color(0xFFD64545)
                            : cs.onSurfaceVariant)),
              ),
            ]),
          ),
        ),
      ]),
    );
  }

  Widget _financeCard(AppState state) {
    final cs = Theme.of(context).colorScheme;
    final b = _brief ?? homeBriefing();
    final m = monthRevenue();
    final pct =
        m.last <= 0 ? null : ((m.current - m.last) / m.last * 100).round();
    final up = (pct ?? 0) >= 0;
    final good = StatusPalette.of(cs, StatusKind.active).fg;
    final bad = StatusPalette.of(cs, StatusKind.expired).fg;
    final tc = up ? good : bad;
    // المصاريف وصافي الربح: من سجل العمليات الفعلي فقط، ولا يُعرض صافٍ بلا مصاريف مسجلة
    final fin = state.finance.summarize(FinRange.cycle());
    final expenses = fin.expenses;
    final todayFin = state.finance.summarize(FinRange.inOpenCycle(FinRange.today()));
    final debtRows = state.cycleDebtRows();
    double debtOf(bool carried) => debtRows
        .where((r) => r.carried == carried)
        .fold<double>(0, (n, r) => n + r.remaining);
    final currentDebt = debtOf(false), previousDebt = debtOf(true);
    final hasExpenses = expenses > 0;
    String v(num x) => _hideBalances ? '••••' : _money(x);
    Widget mini(String label, String value, Color color, VoidCallback? onTap,
            {IconData? icon}) =>
        Expanded(
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: onTap,
            child: Container(
              margin: const EdgeInsets.symmetric(horizontal: 3),
              padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 8),
              decoration: BoxDecoration(
                color: cs.surfaceContainerHighest.withOpacity(.55),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(children: [
                      if (icon != null) ...[
                        Icon(icon, size: 13, color: cs.onSurfaceVariant),
                        const SizedBox(width: 3),
                      ],
                      Flexible(
                        child: Text(label,
                            maxLines: 2,
                            style: TextStyle(
                                fontSize: 11, color: cs.onSurfaceVariant)),
                      ),
                    ]),
                    const SizedBox(height: 2),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(value,
                          style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w800,
                              color: color)),
                    ),
                  ]),
            ),
          ),
        );
    return _card(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(Icons.account_balance_wallet_rounded,
              size: 16, color: cs.primary),
          const SizedBox(width: 6),
          Text(Tr.t('الإدارة المالية'),
              style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant)),
          const Spacer(),
          InkWell(
            onTap: () => setState(() => _hideBalances = !_hideBalances),
            child: Padding(
              padding: const EdgeInsets.all(2),
              child: Icon(
                  _hideBalances
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                  size: 20,
                  color: cs.onSurfaceVariant),
            ),
          ),
        ]),
        const SizedBox(height: 4),
        Text(Tr.t('مقبوضات اليوم'),
            style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
        InkWell(
          onTap: () => FinanceDetailScreen.open(context,
              title: Tr.t('مقبوضات اليوم'),
              period: FinPeriod.today,
              kinds: finIncomeKinds),
          child: Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                if (_hideBalances)
                  const Text('••••',
                      style:
                          TextStyle(fontSize: 28, fontWeight: FontWeight.w800))
                else
                  CountUp(
                      value: b.collected,
                      style: const TextStyle(
                          fontSize: 28, fontWeight: FontWeight.w800)),
                const SizedBox(width: 6),
                Text(Tr.t('د.ع'),
                    style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant)),
                if (pct != null) ...[
                  const Spacer(),
                  Icon(
                      up
                          ? Icons.trending_up_rounded
                          : Icons.trending_down_rounded,
                      size: 16,
                      color: tc),
                  const SizedBox(width: 3),
                  Flexible(
                    child: Text(Tr.p('{0}% عن الدورة الماضية', [pct.abs()]),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: tc)),
                  ),
                ],
              ]),
        ),
        const SizedBox(height: 8),
        Row(children: [
          mini('مقبوضات اليوم', v(todayFin.collected - todayFin.priorDebtCollected),
              cs.onSurface,
              () => FinanceDetailScreen.open(context,
                  title: Tr.t('مقبوضات اليوم'),
                  period: FinPeriod.today,
                  kinds: finIncomeKinds),
              icon: Icons.today_rounded),
          mini('مقبوضات اشتراكات الدورة', v(fin.cycleSubscriptionReceipts),
              cs.onSurface,
              () => FinanceDetailScreen.open(context,
                  title: Tr.t('مقبوضات اشتراكات الدورة'),
                  period: FinPeriod.cycle,
                  kinds: finIncomeKinds),
              icon: Icons.south_rounded),
        ]),
        const SizedBox(height: 6),
        Row(children: [
          mini('ديون الشهر الحالي', v(currentDebt),
              StatusPalette.of(cs, StatusKind.debt).fg,
              () => openCycleDebtDetails(context, state, false),
              icon: Icons.payments_outlined),
          mini('ديون الأشهر السابقة', v(previousDebt),
              StatusPalette.of(cs, StatusKind.debt).fg,
              () => openCycleDebtDetails(context, state, true),
              icon: Icons.history_rounded),
        ]),
        const SizedBox(height: 6),
        Row(children: [
          mini('تحصيل الديون السابقة', v(fin.previousDebtCollected),
              StatusPalette.of(cs, StatusKind.active).fg,
              () => openPreviousCollections(context, state, fin),
              icon: Icons.restore_rounded),
          mini('مصاريف الدورة', hasExpenses ? v(expenses) : 'لا مصاريف مسجلة',
              cs.onSurface,
              () => FinanceDetailScreen.open(context,
                  title: Tr.t('مصاريف الدورة'),
                  period: FinPeriod.cycle,
                  kinds: const {FinKind.expense}),
              icon: Icons.north_rounded),
        ]),
      ]),
    );
  }

  // ───────── الإجراءات السريعة (قابلة للتخصيص والترتيب) ─────────
  ({List<String> order, Set<String> hidden}) _actionLayout() =>
      normalizeHomeActions(AppState.i.settings['homeActions']);

  Widget _quickActions() {
    final cs = Theme.of(context).colorScheme;
    final lay = _actionLayout();
    final defs = <String, (IconData, String, VoidCallback, bool)>{
      'renew': (
        Icons.autorenew_rounded,
        'تجديد اشتراك',
        () => _openSubscribers(filter: 'nearEnd', sort: 'nearEnd'),
        false
      ),
      'pay': (
        Icons.south_rounded,
        'سجل تسديد',
        () => _push(const DebtorsScreen(mode: DebtorsMode.payment)),
        true
      ),
      'remind': (
        Icons.notifications_active_outlined,
        'إرسال تذكير',
        () => _openSubscribers(filter: 'remind'),
        false
      ),
      'check': (
        Icons.network_check_rounded,
        'فحص الخدمة',
        () => _push(const SpeedTestScreen()),
        false
      ),
      'reports': (
        Icons.assessment_rounded,
        'التقارير',
        () => _push(const ReportScreen()),
        false
      ),
      'whatsapp': (
        Icons.chat_rounded,
        'واتساب',
        () => _push(const ReminderSectionsScreen()),
        false
      ),
    };
    final shown = [for (final k in lay.order) if (!lay.hidden.contains(k)) k];
    if (shown.isEmpty) return const SizedBox.shrink();
    Widget tile(String k) {
      final d = defs[k]!;
      final primary = d.$4;
      return PressScale(
        onTap: d.$3,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
          decoration: BoxDecoration(
            color: primary ? cs.primary : cs.surface,
            borderRadius: BorderRadius.circular(16),
            border: primary
                ? null
                : Border.all(color: cs.outlineVariant.withOpacity(.6)),
          ),
          child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
            Icon(d.$1, size: 22, color: primary ? cs.onPrimary : cs.primary),
            const SizedBox(height: 4),
            Text(d.$2,
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    color: primary ? cs.onPrimary : cs.onSurface)),
          ]),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: LayoutBuilder(builder: (context, c) {
        final perRow = c.maxWidth >= 520 ? 6 : 3;
        final w = (c.maxWidth - (perRow - 1) * 8) / perRow;
        return Wrap(spacing: 8, runSpacing: 8, children: [
          for (final k in shown) SizedBox(width: w, height: 84, child: tile(k)),
        ]);
      }),
    );
  }

  // ───────── إجمالي المشتركين + الشبكة ─────────
  Widget _summaryCard(AppState state) {
    final cs = Theme.of(context).colorScheme;
    final c = SmartIndex.of(state).counts();
    final frac = c.total == 0 ? 0.0 : c.online / c.total;
    final bg = Color.alphaBlend(cs.primary.withOpacity(.14), cs.surface);
    final fg = AppTheme.legible(cs.primary, bg);
    return PressScale(
      onTap: () => _openSubscribers(),
      child: Container(
        width: double.infinity,
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: cs.primary.withOpacity(.35)),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(Icons.groups_rounded, color: fg, size: 20),
            const SizedBox(width: 6),
            Flexible(
              child: Text(Tr.t('إجمالي المشتركين'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 13, fontWeight: FontWeight.w700, color: fg)),
            ),
            const SizedBox(width: 8),
            const Spacer(),
            Flexible(
              child: ValueListenableBuilder<int?>(
              valueListenable: _ping,
              builder: (_, ms, __) {
                final ok = ms != null;
                final tone = StatusPalette.of(
                    cs, ok ? StatusKind.active : StatusKind.expired);
                return Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(ok ? Icons.wifi_rounded : Icons.wifi_off_rounded,
                      size: 14, color: AppTheme.legible(tone.fg, bg)),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(ok ? Tr.p('الشبكة {0}ms', [ms]) : 'ماكو اتصال',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: AppTheme.legible(tone.fg, bg))),
                  ),
                ]);
              },
            )),
          ]),
          const SizedBox(height: 4),
          Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Text('${c.total}',
                    style: TextStyle(
                        fontSize: 40,
                        fontWeight: FontWeight.w900,
                        color: cs.onSurface)),
                const SizedBox(width: 8),
                Text(Tr.t('مشترك'), style: TextStyle(color: cs.onSurfaceVariant)),
                const Spacer(),
                Text(Tr.p('{0}% متصل هسه', [(frac * 100).round()]),
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                        color: fg)),
              ]),
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: LinearProgressIndicator(
              value: frac,
              minHeight: 7,
              backgroundColor: cs.onSurface.withOpacity(.10),
              valueColor: AlwaysStoppedAnimation(fg),
            ),
          ),
          const SizedBox(height: 6),
          Text(
              state.lastSyncFailed
                  ? 'المشروع الوطني · آخر مزامنة ما نجحت'
                  : Tr.p('المشروع الوطني · {0}', [_updatedAgo(state)]),
              style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
        ]),
      ),
    );
  }

  /// بطاقات الإحصاء 2×2: حالة الاتصال منفصلة عن صلاحية الاشتراك.
  Widget _statsSection(AppState state) {
    final c = SmartIndex.of(state).counts();
    final cs = Theme.of(context).colorScheme;
    Widget tile(String label, int n, StatusKind kind, IconData? icon,
        String filter, String sort) {
      final t = StatusPalette.of(cs, kind);
      return PressScale(
        onTap: () => _openSubscribers(filter: filter, sort: sort),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: t.bg,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: t.bar.withOpacity(.35)),
          ),
          child: Row(children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                  color: t.fg.withOpacity(.14), shape: BoxShape.circle),
              child: Icon(icon ?? t.icon, size: 20, color: t.fg),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('$n',
                        style: TextStyle(
                            fontSize: 22,
                            fontWeight: FontWeight.w900,
                            color: t.fg)),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(label,
                          maxLines: 1,
                          style: TextStyle(fontSize: 11.5, color: t.fg)),
                    ),
                  ]),
            ),
          ]),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: LayoutBuilder(builder: (context, box) {
        final w = (box.maxWidth - 8) / 2;
        return Wrap(spacing: 8, runSpacing: 8, children: [
          SizedBox(
              width: w,
              child: tile('المتصلون', c.online, StatusKind.active,
                  Icons.wifi_rounded, 'online', 'name')),
          SizedBox(
              width: w,
              child: tile('غير المتصلين', c.offline, StatusKind.suspended,
                  Icons.wifi_off_rounded, 'offline', 'name')),
          SizedBox(
              width: w,
              child: tile('قرب انتهاء الاشتراك', c.nearEnd,
                  StatusKind.nearEnd, null, 'nearEnd', 'nearEnd')),
          SizedBox(
              width: w,
              child: tile('منتهية الاشتراك', c.expired, StatusKind.expired,
                  null, 'expired', 'expired')),
        ]);
      }),
    );
  }

  /// بطاقة المشروع الوطني الموحدة (بدل «لوحاتي» المتعددة).
  Widget _nationalCard(AppState state) {
    final cs = Theme.of(context).colorScheme;
    final c = SmartIndex.of(state).counts();
    final linked = state.partnerId != null || state.subs.isNotEmpty;
    final failed = state.lastSyncFailed;
    final kind = !linked
        ? StatusKind.suspended
        : (failed ? StatusKind.nearEnd : StatusKind.active);
    final tone = StatusPalette.of(cs, kind);
    final statusText =
        !linked ? 'غير مربوط' : (failed ? 'آخر مزامنة ما نجحت' : 'متصل');
    Widget stat(String label, String value) => Expanded(
          child: Column(children: [
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(value,
                  style: const TextStyle(
                      fontSize: 16, fontWeight: FontWeight.w900)),
            ),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(label,
                  maxLines: 1,
                  style:
                      TextStyle(fontSize: 10.5, color: cs.onSurfaceVariant)),
            ),
          ]),
        );
    return _card(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(Icons.public_rounded, size: 18, color: cs.primary),
          const SizedBox(width: 6),
          Text(Tr.t('المشروع الوطني'),
              style: TextStyle(fontSize: 14, fontWeight: FontWeight.w900)),
          const Spacer(),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
            decoration: BoxDecoration(
                color: tone.bg, borderRadius: BorderRadius.circular(14)),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(tone.icon, size: 13, color: tone.fg),
              const SizedBox(width: 4),
              Text(statusText,
                  style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w800,
                      color: tone.fg)),
            ]),
          ),
        ]),
        const SizedBox(height: 10),
        Row(children: [
          stat('رصيد المحفظة',
              state.balance == null ? '—' : (_hideBalances ? '••••' : _money(state.balance!))),
          stat('المشتركون', '${c.total}'),
          stat('منتهية', '${c.expired}'),
          stat('قريبة الانتهاء', '${c.nearEnd}'),
        ]),
        const SizedBox(height: 8),
        Text(_updatedAgo(state),
            style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
        const SizedBox(height: 8),
        Row(children: [
          Expanded(
            child: OutlinedButton.icon(
              onPressed: () => _push(const SyncProgressScreen()),
              icon: const Icon(Icons.sync_rounded, size: 18),
              label: Text(Tr.t('المزامنة')),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: OutlinedButton.icon(
              onPressed: () => _push(const LinkPanelScreen()),
              icon: const Icon(Icons.manage_accounts_rounded, size: 18),
              label: Text(Tr.t('إدارة الحساب')),
            ),
          ),
        ]),
      ]),
    );
  }

  /// مؤشر تحصيل الديون: نفس منطق debtRing (يبدأ من 0 ويكتمل عند تصفير الدين).
  Widget _collectionBar() {
    final cs = Theme.of(context).colorScheme;
    final b = _brief ?? homeBriefing();
    final r = AppState.i.debtRing(b.debt);
    final finished = b.debt <= 0.5 && r.base > 0;
    if (r.base <= 0 && b.debt <= 0.5) return const SizedBox.shrink();
    final color = finished ? SemanticColors.of(context).ok : SemanticColors.of(context).warn;
    final frac = r.frac.clamp(0.0, 1.0).toDouble();
    return _card(
      onTap: () => _openSubscribers(debtsOnly: true),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Text(finished ? 'الديون كلها صُفّرت' : 'تحصيل الديون',
              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w900)),
          const Spacer(),
          Text('${(frac * 100).round()}%',
              style: TextStyle(
                  fontSize: 14, fontWeight: FontWeight.w900, color: color)),
        ]),
        const SizedBox(height: 8),
        ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: TweenAnimationBuilder<double>(
            tween: Tween<double>(begin: 0, end: frac),
            duration: const Duration(milliseconds: 700),
            curve: Curves.easeOutCubic,
            builder: (_, v, __) => LinearProgressIndicator(
              value: v,
              minHeight: 8,
              backgroundColor: cs.outlineVariant.withOpacity(.5),
              color: color,
            ),
          ),
        ),
        const SizedBox(height: 6),
        Text(
            _hideBalances
                ? 'سُدّد — · باقي —'
                : Tr.p('سُدّد {0} من {1} · باقي {2} د.ع', [_money(r.paid), _money(r.base), _money(b.debt)]),
            style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
        const SizedBox(height: 2),
        GestureDetector(
          onTap: () => _push(const ReceivedScreen()),
          child: Text(
              Tr.p('عليهم دين: {0} · سدّدوا هذه الدورة: {1} ›', [AppState.i.debtorsCount, AppState.i.finance.summarize(FinRange.cycle()).payers]),
              style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: cs.primary)),
        ),
      ]),
    );
  }

  /// آخر الواصل والتفعيلات من السجل المحلي نفسه (بلا طلبات شبكة).
  Widget _activityFeed(AppState state) {
    final cs = Theme.of(context).colorScheme;
    final items = state.transactions.where((t) {
      final ty = _txType(t);
      final a = double.tryParse('${t['amount'] ?? 0}') ?? 0;
      return a > 0 &&
          (ty == 'income' || ty == 'activation_paid' || ty == 'activation_debt');
    }).toList()
      ..sort((a, b) => _activationDate(b).compareTo(_activationDate(a)));
    final top = items.take(6).toList();
    String label(String ty) => switch (ty) {
          'income' => 'واصل',
          'activation_paid' => 'تفعيل مدفوع',
          _ => 'تفعيل على دين',
        };
    return _card(
      child: Column(children: [
        Row(children: [
          Flexible(
            child: Text(Tr.t('آخر النشاطات'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w900)),
          ),
          const Spacer(),
          InkWell(
            onTap: () => _push(const OpsLogScreen()),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
              child: Text(Tr.t('السجل الكامل ›'),
                  maxLines: 1,
                  style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: cs.primary)),
            ),
          ),
        ]),
        if (top.isEmpty)
          Padding(
            padding: const EdgeInsets.all(14),
            child: Text(Tr.t('ماكو حركات بعد'),
                style: TextStyle(color: cs.onSurfaceVariant)),
          ),
        for (final t in top)
          Builder(builder: (_) {
            final ty = _txType(t);
            final good = ty != 'activation_debt';
            final color =
                good ? SemanticColors.of(context).ok : SemanticColors.of(context).warn;
            final name = _eventText([
              _customerOf(state, t)?['name'],
              t['customerName'],
              t['subscriberName'],
              t['name'],
            ]);
            final amount = double.tryParse('${t['amount'] ?? 0}') ?? 0;
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(children: [
                Container(
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                      color: color.withOpacity(.14),
                      borderRadius: BorderRadius.circular(10)),
                  child: Icon(
                      ty == 'income'
                          ? Icons.south_rounded
                          : Icons.bolt_rounded,
                      size: 18,
                      color: color),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(name.isEmpty ? 'غير معروف' : name,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                fontSize: 13.5, fontWeight: FontWeight.w800)),
                        Text(
                            '${label(ty)} · ${DateFormat('MM/dd h:mm a', 'en').format(_activationDate(t)).replaceAll('AM', 'ص').replaceAll('PM', 'م')}',
                            style: TextStyle(
                                fontSize: 11, color: cs.onSurfaceVariant)),
                      ]),
                ),
                Text(Tr.p('{0} د.ع', [_money(amount)]),
                    style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w900,
                        color: color)),
              ]),
            );
          }),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: AppState.i,
        builder: (context, _) {
          final state = AppState.i;
          _brief = homeBriefing();
          final lay = _layout();
          final inset = MediaQuery.paddingOf(context);
          Widget? section(String k) => switch (k) {
                'summary' => _summaryCard(state),
                'national' => _nationalCard(state),
                'finance' => _financeCard(state),
                'actions' => _quickActions(),
                'tasks' => _attentionSection(),
                'stats' => _statsSection(state),
                'collection' => _collectionBar(),
                'chart' => _weekChart(),
                'activity' => _activityFeed(state),
                _ => null,
              };
          final children = <Widget>[];
          var i = 2;
          for (final k in lay.order) {
            if (lay.hidden.contains(k)) continue;
            final w = section(k);
            if (w != null) children.add(FadeSlideIn(index: i++, child: RepaintBoundary(child: w)));
          }
          return RefreshIndicator(
            onRefresh: state.refresh,
            edgeOffset: inset.top,
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 720),
                child: ListView(
                  // الشريط السفلي عائم (extendBody): inset.bottom يشمل ارتفاعه
                  // أصلاً، فنضيف فقط هامش تنفس تحت آخر عنصر.
                  padding: EdgeInsets.fromLTRB(
                      14, inset.top + 4, 14, inset.bottom + 20),
                  children: [
                    FadeSlideIn(index: 0, child: _topBar(state)),
                    if (state.error != null) _errorBanner(state.error!),
                    const BackupWarning(),
                    ...children,
                  ],
                ),
              ),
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



}
