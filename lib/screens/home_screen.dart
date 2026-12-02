import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../services/app_state.dart';
import '../services/ftth_api.dart';
import '../core/status_palette.dart';
import '../core/theme.dart';
import '../services/smart/smart_engine.dart';
import '../services/smart/smart_index.dart';
import 'link_panel_screen.dart';
import 'speed_test_screen.dart';
import '../widgets/fx.dart';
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
import 'tickets_screen.dart';
import 'shell.dart';

/// أقسام الرئيسية بترتيبها الافتراضي.
const homeSectionKeys = <String>[
  'summary',
  'stats',
  'national',
  'finance',
  'actions',
  'tasks',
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
  const HomeScreen(
      {super.key, required this.onOpenSubscribers, this.liveChecks = true});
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
            child: Text('الدخل · آخر $days يوم',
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
          margin: const EdgeInsets.only(bottom: 6),
          decoration: BoxDecoration(
            color: cs.surface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: cs.outlineVariant.withOpacity(.6)),
          ),
          child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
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
    final od = _overdueDays;
    final overdue = _overdueRows(AppState.i);
    final rebateDue = now.day >= 17 && !AppState.i.rebateHandledThisMonth();
    final pend = AppState.i.pendingExternal.length;
    final reviewOps = AppState.i.reviewIntentCount;
    final activeOps = AppState.i.pendingDebtIntentCount;
    final sc = SmartIndex.of(AppState.i).counts();
    Color tint(StatusKind k) => StatusPalette.of(cs, k).fg;
    final rows = <Widget>[
      if (sc.expired > 0)
        row(Icons.autorenew_rounded, tint(StatusKind.expired),
            '${sc.expired} اشتراك منتهٍ', 'يحتاج تجديداً',
            () => _openSubscribers(filter: 'expired', sort: 'expired')),
      if (sc.needReminder > 0)
        row(Icons.notifications_active_outlined, tint(StatusKind.nearEnd),
            '${sc.needReminder} مشترك يحتاج تذكيراً',
            'حدّد وأرسل التذكيرات من القائمة',
            () => _openSubscribers(filter: 'remind')),
      if (sc.weakSignal > 0)
        row(Icons.network_check_rounded, tint(StatusKind.technical),
            '${sc.weakSignal} بإشارة ضوئية ضعيفة',
            'حسب آخر قراءة فعلية جُلبت من المشروع الوطني',
            () => _openSubscribers(filter: 'weak')),
      if (sc.offline > 0)
        row(Icons.wifi_off_rounded, tint(StatusKind.suspended),
            '${sc.offline} مشترك غير متصل', 'اشتراكهم ساري',
            () => _openSubscribers(filter: 'offline')),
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
      if (reviewOps > 0)
        row(Icons.sync_problem_rounded, const Color(0xFFD64545),
            '$reviewOps عملية مالية تحتاج مراجعة', 'افتح المركز المالي',
            () => _push(const FinancialCenterScreen()), pulse: true)
      else if (activeOps > 0)
        row(Icons.hourglass_top_rounded, const Color(0xFFE9A200),
            '$activeOps عملية مالية قيد التنفيذ', 'افتح المركز المالي',
            () => _push(const FinancialCenterScreen())),
      if (rebateDue)
        row(Icons.savings_rounded, const Color(0xFF1E9E6A),
            'نزل راجع الشركة؟ سجّله', 'وقارنه بعدد المفعّلين',
            () => _push(const ReportScreen())),
    ];
    if (rows.isEmpty) {
      return _card(
        child: Row(children: [
          const Icon(Icons.check_circle_rounded,
              color: Color(0xFF22A06B), size: 20),
          const SizedBox(width: 8),
          const Text('مركز المهام',
              style: TextStyle(fontSize: 14, fontWeight: FontWeight.w900)),
          const Spacer(),
          Text('ماكو شي ينتظرك',
              style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
        ]),
      );
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(2, 0, 2, 6),
        child: Row(children: [
          const Text('مركز المهام',
              style: TextStyle(fontSize: 14, fontWeight: FontWeight.w900)),
          const SizedBox(width: 6),
          Text('${rows.length}',
              style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  color: cs.primary)),
        ]),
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




  // ───────────────────────── الرئيسية الجديدة (Smart Agent Dashboard) ─────────────────────────

  static const _sectionKeys = homeSectionKeys;
  static const _sectionNames = {
    'summary': 'إجمالي المشتركين',
    'national': 'المشروع الوطني',
    'finance': 'الإدارة المالية',
    'actions': 'إجراءات سريعة',
    'tasks': 'مركز المهام',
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
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 0, 20, 4),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: Text('ترتيب وإظهار أقسام الرئيسية',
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
              title: const Text('تخصيص الإجراءات السريعة'),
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
              child: const Text('استعادة الترتيب الافتراضي'),
            ),
          ]),
        );
      }),
    );
  }

  void _customizeActions() {
    const names = {
      'renew': 'تجديد اشتراك',
      'pay': 'تسجيل تسديد',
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
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 0, 20, 4),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: Text('الإجراءات السريعة',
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
            tooltip: 'القائمة',
            onPressed: () => Scaffold.of(context).openDrawer(),
            icon: const Icon(Icons.menu_rounded),
          ),
          Expanded(
            child: InkWell(
              borderRadius: BorderRadius.circular(14),
              onTap: () => _push(const GlobalSearchScreen()),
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
                    child: Text('ابحث عن مشترك أو رقم…',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 13, color: cs.onSurfaceVariant)),
                  ),
                ]),
              ),
            ),
          ),
          Builder(builder: (_) {
            final b = _brief ?? homeBriefing();
            final n = b.soon +
                b.expiredDebt +
                state.pendingExternal.length +
                state.reviewIntentCount;
            return IconButton(
              tooltip: 'الإشعارات والتذكيرات',
              onPressed: () => _push(const ReminderSectionsScreen()),
              icon: Badge(
                label: Text('$n'),
                isLabelVisible: n > 0,
                child: const Icon(Icons.notifications_none_rounded),
              ),
            );
          }),
          if (state.lastSyncFailed && !state.loading)
            IconButton(
              tooltip: 'تحديث',
              onPressed: state.refresh,
              icon: const Icon(Icons.refresh_rounded),
            ),
          IconButton(
            tooltip: 'تخصيص الرئيسية',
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
                    Text(ok ? 'الشبكة متصلة · ${ms}ms' : 'لا يوجد اتصال',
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
    final hasExpenses = expenses > 0;
    final net = fin.netCashFlow; // مقبوض + راجع مستلم − مصروفات (تدفق نقدي)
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
          Text('الإدارة المالية',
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
        Text('مقبوضات اليوم',
            style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
        InkWell(
          onTap: () => FinanceDetailScreen.open(context,
              title: 'مقبوضات اليوم',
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
                Text('د.ع',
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
                    child: Text('${pct.abs()}% عن الدورة الماضية',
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
          mini('مقبوضات الدورة', v(m.current), cs.onSurface,
              () => FinanceDetailScreen.open(context,
                  title: 'مقبوضات الدورة',
                  period: FinPeriod.cycle,
                  kinds: finIncomeKinds),
              icon: Icons.south_rounded),
          mini('إجمالي الديون', v(b.debt),
              StatusPalette.of(cs, StatusKind.debt).fg,
              () => _openSubscribers(debtsOnly: true),
              icon: Icons.payments_outlined),
        ]),
        const SizedBox(height: 6),
        Row(children: [
          mini('مصاريف الدورة', hasExpenses ? v(expenses) : 'لا مصاريف مسجلة',
              cs.onSurface,
              () => FinanceDetailScreen.open(context,
                  title: 'مصاريف الدورة',
                  period: FinPeriod.cycle,
                  kinds: const {FinKind.expense}),
              icon: Icons.north_rounded),
          mini(
              'صافي التدفق (الدورة)',
              hasExpenses ? v(net) : '—',
              hasExpenses
                  ? (net >= 0
                      ? StatusPalette.of(cs, StatusKind.active).fg
                      : StatusPalette.of(cs, StatusKind.expired).fg)
                  : cs.onSurfaceVariant,
              () => FinanceDetailScreen.open(context,
                  title: 'حركات صافي التدفق (الدورة)',
                  period: FinPeriod.cycle,
                  kinds: const {
                    FinKind.payment,
                    FinKind.cashActivation,
                    FinKind.rebate,
                    FinKind.expense
                  }),
              icon: Icons.savings_outlined),
        ]),
        if (!hasExpenses)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
                'صافي التدفق = المقبوض الفعلي + الراجع المستلم − المصاريف المسجلة؛ يظهر عند تسجيل مصاريف فعلية. المقبوض: تسديد + تجديد نقدي (من المخزنين) بتوقيت بغداد.',
                style: TextStyle(fontSize: 10.5, color: cs.onSurfaceVariant)),
          ),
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
        'تسجيل تسديد',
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
              child: Text('إجمالي المشتركين',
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
                    child: Text(ok ? 'الشبكة ${ms}ms' : 'لا يوجد اتصال',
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
                Text('مشترك', style: TextStyle(color: cs.onSurfaceVariant)),
                const Spacer(),
                Text('${(frac * 100).round()}% متصل الآن',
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
                  ? 'المشروع الوطني · تعذّرت آخر مزامنة'
                  : 'المشروع الوطني · ${_updatedAgo(state)}',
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
        !linked ? 'غير مربوط' : (failed ? 'تعذّرت آخر مزامنة' : 'متصل');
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
          const Text('المشروع الوطني',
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
              label: const Text('المزامنة'),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: OutlinedButton.icon(
              onPressed: () => _push(const LinkPanelScreen()),
              icon: const Icon(Icons.manage_accounts_rounded, size: 18),
              label: const Text('إدارة الحساب'),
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
    final color = finished ? const Color(0xFF22A06B) : const Color(0xFFE9A200);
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
                : 'سُدّد ${_money(r.paid)} من ${_money(r.base)} · باقي ${_money(b.debt)} د.ع',
            style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
        const SizedBox(height: 2),
        GestureDetector(
          onTap: () => _push(const ReceivedScreen()),
          child: Text(
              'عليهم دين: ${AppState.i.debtorsCount} · سدّدوا هذه الدورة: ${AppState.i.finance.summarize(FinRange.cycle()).payers} ›',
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
          const Flexible(
            child: Text('آخر النشاطات',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w900)),
          ),
          const Spacer(),
          InkWell(
            onTap: () => _push(const OpsLogScreen()),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
              child: Text('السجل الكامل ›',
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
            child: Text('لا توجد حركات بعد',
                style: TextStyle(color: cs.onSurfaceVariant)),
          ),
        for (final t in top)
          Builder(builder: (_) {
            final ty = _txType(t);
            final good = ty != 'activation_debt';
            final color =
                good ? const Color(0xFF22A06B) : const Color(0xFFE9A200);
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
                Text('${_money(amount)} د.ع',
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
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 720),
                child: ListView(
                  // الشريط السفلي عائم: نترك له مساحة كاملة تحت آخر عنصر
                  padding: EdgeInsets.fromLTRB(
                      14, inset.top + 4, 14, inset.bottom + 124),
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
    String msg;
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
          .showSnackBar(SnackBar(content: Text(msg)));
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
