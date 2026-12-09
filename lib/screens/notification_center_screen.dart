import 'package:flutter/material.dart';
import 'dart:async';

import '../core/i18n.dart';
import '../core/notif_time.dart';
import '../core/theme.dart';
import '../core/trusted_clock.dart';

import '../services/app_state.dart';
import '../services/notification_center.dart';
import '../core/optical_signal.dart';
import '../models/subscriber.dart';
import '../services/notification_plan.dart';
import '../services/smart/signal_cache.dart';
import '../services/smart/smart_index.dart';
import 'external_activations_screen.dart';
import 'financial_center_screen.dart';
import 'shell.dart';
import 'subscriber_detail_screen.dart';
import 'subscribers_screen.dart';
import 'tickets_screen.dart';
import '../core/semantic_colors.dart';

/// فتح الإشعار على هدفه الدقيق. لا ينفّذ أي تجديد أو تسديد أو قطع خدمة:
/// يفتح الصفحة فقط، والإجراء يبقى بيد المستخدم.
class NotificationNavigator {
  const NotificationNavigator._();

  static const goneText = 'هذا الحدث ما عاد متوفر';

  static Future<void> open(
      BuildContext context, AppState state, NotifRecord r) async {
    state.notifications.markRead(r.id);
    final lookup = state.notifLookup;
    final st = NotifResolver.resolve(r.link, lookup);
    final messenger = ScaffoldMessenger.of(context);
    if (st == TargetState.gone) {
      messenger
        ..clearSnackBars()
        ..showSnackBar(const SnackBar(content: Text(goneText)));
      return;
    }
    final page = _pageFor(state, r, lookup);
    if (page == null) {
      messenger
        ..clearSnackBars()
        ..showSnackBar(const SnackBar(content: Text(goneText)));
      return;
    }
    // الصفحات التي بلا AppBar (قائمة المشتركين المفلترة) تحتاج زر رجوع من الإطار نفسه؛
    // أما التفاصيل والعمليات والتذاكر ففيها شريطها وزر رجوعها التلقائي.
    final needsBack = page is SubscribersScreen;
    // MaterialPageRoute يعطي إيماءة الرجوع الأصلية بآيفون (من الحافة، ويعكسها RTL تلقائياً).
    await Navigator.of(context).push(MaterialPageRoute<void>(
      settings: const RouteSettings(name: targetRouteName),
      builder: (_) => NotifTargetFrame(
          record: r, state: st, showBack: needsBack, child: page),
    ));
  }

  /// أسماء المسارات: تمنع تكديس مراكز إشعارات متعددة عند ضغط إشعار جديد والتطبيق مفتوح على إشعار.
  static const centerRouteName = 'notif-center';
  static const targetRouteName = 'notif-target';

  /// يضمن وجود مركز الإشعارات أسفل الهدف: إن كان موجوداً بالمكدس نرجع إليه (دون إعادة بنائه
  /// فيبقى التمرير والفلاتر)، وإلا ندفعه. يرجع true إذا كان موجوداً مسبقاً.
  static bool ensureCenter(NavigatorState nav) {
    var found = false;
    nav.popUntil((route) {
      if (route.settings.name == centerRouteName) {
        found = true;
        return true;
      }
      return route.isFirst;
    });
    if (!found) {
      nav.push(MaterialPageRoute<void>(
          settings: const RouteSettings(name: centerRouteName),
          builder: (_) => const NotificationCenterScreen()));
    }
    return found;
  }

  /// للاختبارات فقط: بديل خفيف لصفحة هدف تحتاج الشبكة (تذكرة/عملية) لاختبار المكدس والرجوع.
  @visibleForTesting
  static Widget? Function(AppState, NotifRecord, NotifLookup)? debugPageBuilder;

  static Widget? _pageFor(AppState state, NotifRecord r, NotifLookup lookup) {
    final override = debugPageBuilder?.call(state, r, lookup);
    if (override != null) return override;
    final l = r.link;
    switch (l.kind) {
      case NotifKind.subscriber:
        for (final row in SmartIndex.of(state).rows) {
          if (row.sub.portalId == l.ref) {
            return SubscriberDetailScreen(sub: row.sub);
          }
        }
        return null;
      case NotifKind.operation:
        if (state.transactions.any((t) => '${t['id'] ?? ''}' == l.ref)) {
          return OperationsLogScreen(highlightId: l.ref);
        }
        return FinancialCenterScreen(focusId: l.ref);
      case NotifKind.ticket:
        return TicketDetailScreen(id: l.ref, preview: const {});
      case NotifKind.issue:
      case NotifKind.group:
        final ids = NotifResolver.liveRefs(l, lookup).toSet();
        if (ids.isEmpty && l.kind == NotifKind.group) return null;
        return SubscribersScreen(
            onlyIds: ids.isEmpty ? null : ids, notifScope: true);
    }
  }
}

/// إطار الصفحة المستهدفة: شريط علوي يبرز الحدث وحالته الحالية، والرجوع يعيدك للمركز.
class NotifTargetFrame extends StatefulWidget {
  const NotifTargetFrame(
      {super.key,
      required this.record,
      required this.state,
      required this.child,
      this.showBack = false});

  final NotifRecord record;
  final TargetState state;
  final Widget child;

  /// زر رجوع صريح (أعلى اليمين بـRTL) للصفحات التي لا تملك شريطاً علوياً.
  final bool showBack;

  @override
  State<NotifTargetFrame> createState() => _NotifTargetFrameState();
}

class _NotifTargetFrameState extends State<NotifTargetFrame> {
  bool _shown = true;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final resolved = widget.state == TargetState.resolved;
    final color = resolved ? SemanticColors.of(context).ok : SemanticColors.of(context).warn;
    final r = widget.record;
    return Material(
      color: Theme.of(context).scaffoldBackgroundColor,
      child: Column(children: [
        if (_shown)
          Container(
            width: double.infinity,
            color: color.withOpacity(.14),
            child: SafeArea(
              bottom: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 8, 6, 8),
                child: Row(children: [
                  if (widget.showBack) _backButton(),
                  Icon(resolved ? Icons.check_circle_rounded : Icons.notifications_active_rounded,
                      color: color, size: 20),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(r.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                  fontWeight: FontWeight.w900, fontSize: 13.5)),
                          Text(
                              Tr.p('{0}\nالحالة هسه: {1}', [r.body, NotifResolver.stateText(widget.state)]),
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  fontSize: 12, color: cs.onSurfaceVariant)),
                        ]),
                  ),
                  IconButton(
                    tooltip: Tr.t('إخفاء'),
                    onPressed: () => setState(() => _shown = false),
                    icon: const Icon(Icons.close_rounded, size: 18),
                  ),
                ]),
              ),
            ),
          ),
        // البانر مخفي والصفحة بلا شريط: يبقى شريط رجوع رفيع حتى لا يُحبس المستخدم.
        if (!_shown && widget.showBack)
          SafeArea(
            bottom: false,
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: Padding(
                padding: const EdgeInsetsDirectional.only(start: 6, top: 2),
                child: _backButton(),
              ),
            ),
          ),
        Expanded(
          child: (_shown || widget.showBack)
              ? MediaQuery.removePadding(
                  context: context, removeTop: true, child: widget.child)
              : widget.child,
        ),
      ]),
    );
  }

  /// BackButton يعكس اتجاهه حسب RTL (أول عنصر بالصف = اليمين) ويستدعي maybePop.
  Widget _backButton() => Semantics(
        button: true,
        label: Tr.t('رجوع'),
        child: BackButton(
          key: const ValueKey('notif-target-back'),
          onPressed: () => Navigator.of(context).maybePop(),
        ),
      );
}

class NotificationCenterScreen extends StatefulWidget {
  const NotificationCenterScreen(
      {super.key, this.state, this.center, this.onOpen, this.showReminders = true});

  /// للاختبارات: حالة/مركز/فتح بديلة بدل AppState.i والتنقل الحقيقي.
  final AppState? state;
  final NotificationCenter? center;
  final Future<void> Function(BuildContext context, NotifRecord r)? onOpen;
  final bool showReminders;

  /// الوقت النسبي بعربية سليمة (قبل ساعتين، قبل 7 ساعات، قبل 15 ساعة) وبوقت السيرفر.
  static String ago(DateTime t, [DateTime? now]) =>
      NotifTime.relative(t, now ?? TrustedClock.now());

  /// لون الوقت: onSurfaceVariant مرفوعاً إن لزم إلى تباين 4.5:1 فوق سطح البطاقة
  /// (داكن/فاتح/الثيمات الستة).
  static Color timeColor(ColorScheme cs) =>
      AppTheme.legible(cs.onSurfaceVariant, cs.surface);

  static IconData iconOf(NotifKind k) => switch (k) {
        NotifKind.subscriber => Icons.person_rounded,
        NotifKind.operation => Icons.receipt_long_rounded,
        NotifKind.ticket => Icons.confirmation_number_outlined,
        NotifKind.issue => Icons.warning_amber_rounded,
        NotifKind.group => Icons.groups_rounded,
      };

  @override
  State<NotificationCenterScreen> createState() =>
      _NotificationCenterScreenState();
}

/// الفلاتر الأساسية (سطر أفقي واحد) — التصنيفات التفصيلية داخل زر «التصنيفات».
enum InboxFilter { all, unread, finance, subscriptions, network }

extension InboxFilterX on InboxFilter {
  String get label => switch (this) {
        InboxFilter.all => 'الكل',
        InboxFilter.unread => 'غير المقروء',
        InboxFilter.finance => 'المالية',
        InboxFilter.subscriptions => 'الاشتراكات',
        InboxFilter.network => 'الشبكة',
      };

  bool accepts(NotifType t) => switch (this) {
        InboxFilter.all || InboxFilter.unread => true,
        InboxFilter.finance => const {
            NotifType.finance, NotifType.overdue, NotifType.promise, NotifType.wallet
          }.contains(t),
        InboxFilter.subscriptions => const {
            NotifType.expired, NotifType.nearEnd, NotifType.suspended, NotifType.external
          }.contains(t),
        InboxFilter.network => const {
            NotifType.fat, NotifType.offline, NotifType.weakSignal, NotifType.ticket
          }.contains(t),
      };
}

/// حالة تحتاج إجراءً فعلياً (مشتركون محددون أو مراجعة).
class InboxAttention {
  const InboxAttention(this.key, this.title, this.ids, this.detail, this.icon, this.kind);
  final String key;
  final String title;
  final Set<String> ids;
  final String detail;
  final IconData icon;

  /// debt | warn | info | bad | review
  final String kind;
  int get count => ids.length;
}

/// ملخص الصندوق الذكي — يُحسب من البيانات المحلية مرة لكل تغيير (لا API ولا مؤقتات).
class InboxSummary {
  const InboxSummary(this.attention, this.overdue, this.reviewCount);
  final List<InboxAttention> attention;
  final Map<String, String> overdue;
  final int reviewCount;

  /// المشتركون اللي يحتاجون متابعة بلا تكرار + عناصر المراجعة.
  int get needsAction =>
      {for (final a in attention) if (a.kind != 'review') ...a.ids}.length + reviewCount;

  static String _names(Iterable<String> names) {
    final n = names.where((e) => e.trim().isNotEmpty).toList();
    if (n.isEmpty) return '';
    final head = n.take(3).join('، ');
    return n.length > 3 ? Tr.p('{0} … و{1} غيرهم', [head, n.length - 3]) : head;
  }

  /// [nowOverride] للاختبارات.
  static InboxSummary build(AppState s, {DateTime? nowOverride}) {
    final now = nowOverride ?? DateTime.now();
    Map<String, String> overdue = const {};
    try {
      overdue = NotificationPlan.overdueDueNow(
        customers: s.customers,
        transactions: s.transactions,
        debtOf: s.debtForCustomer,
        days: NotificationPlan.overdueDays(s.settings['debtOverdueDays']),
        now: now,
      );
    } catch (_) {}
    final near = <String, String>{};
    final weak = <String, String>{};
    try {
      for (final r in SmartIndex.of(s, now: now).rows) {
        final sub = r.sub;
        if (sub.status == SubStatus.nearEnd && !sub.suspended) near[sub.portalId] = sub.name;
        // إشارة ضعيفة فقط بقراءة فعلية حديثة (القراءة القديمة أو المفقودة مو دليل)
        final rx = r.rxDbm;
        if (rx != null && r.verdict.weakSignal) {
          final at = SignalCache.of(sub.username)?.at;
          if (at != null &&
              now.difference(at).inHours < OpticalSignal.staleHours) {
            weak[sub.portalId] = sub.name;
          }
        }
      }
    } catch (_) {}
    var review = 0;
    try {
      review = s.reviewIntentCount + s.pendingExternal.length;
    } catch (_) {}
    final faults = <String>{};
    for (final r in s.notifications.items) {
      if (r.type != NotifType.fat || r.read) continue;
      try {
        if (NotifResolver.resolve(r.link, s.notifLookup) == TargetState.open) {
          faults.addAll(r.link.refs.isEmpty ? [r.link.ref] : r.link.refs);
        }
      } catch (_) {}
    }
    final list = <InboxAttention>[
      if (overdue.isNotEmpty)
        InboxAttention('overdue', 'ديون متأخرة', overdue.keys.toSet(),
            _names(overdue.values), Icons.account_balance_wallet_outlined, 'debt'),
      if (near.isNotEmpty)
        InboxAttention('near', 'اشتراكات قريبة من الانتهاء', near.keys.toSet(),
            _names(near.values), Icons.timer_outlined, 'warn'),
      if (weak.isNotEmpty)
        InboxAttention('weak', 'إشارة ضوئية ضعيفة', weak.keys.toSet(),
            _names(weak.values), Icons.settings_input_antenna_rounded, 'info'),
      if (faults.isNotEmpty)
        InboxAttention('faults', 'أعطال مؤكدة', faults, 'أعطال فات ما زالت قائمة',
            Icons.report_gmailerrorred_rounded, 'bad'),
      if (review > 0)
        InboxAttention('review', 'حالات تحتاج مراجعة', const {},
            Tr.p('{0} عملية أو تفعيل خارجي بانتظار قرارك', [review]), Icons.fact_check_outlined, 'review'),
    ];
    return InboxSummary(list, overdue, review);
  }
}

/// عناصر القائمة المسطّحة (ListView.builder كسول).
sealed class _Row {
  const _Row();
}

class _HeaderRow extends _Row {
  const _HeaderRow();
}

class _DayRow extends _Row {
  const _DayRow(this.label);
  final String label;
}

class _ItemRow extends _Row {
  const _ItemRow(this.r);
  final NotifRecord r;
}

class _EmptyRow extends _Row {
  const _EmptyRow(this.text);
  final String text;
}

class _NotificationCenterScreenState extends State<NotificationCenterScreen> {
  InboxFilter _filter = InboxFilter.all;
  NotifType? _type;
  bool _showTypes = false;

  // ملخص محسوب مرة لكل تغيير بيانات (revision) أو تغيير السجل أو اليوم
  String _sumKey = '';
  InboxSummary _sum = const InboxSummary([], {}, 0);

  AppState get _s => widget.state ?? AppState.i;
  NotificationCenter get _center => widget.center ?? _s.notifications;

  // الوقت النسبي يتجدد تلقائياً (كل 30 ثانية) ما دامت الشاشة ظاهرة؛ يُلغى بالإغلاق.
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  void _open(BuildContext context, NotifRecord r) {
    _center.markRead(r.id);
    final f = widget.onOpen;
    if (f != null) {
      f(context, r);
    } else {
      NotificationNavigator.open(context, _s, r);
    }
  }

  InboxSummary _summary() {
    final key = '${_s.revision}|${_center.items.length}|${_center.unreadCount}|'
        '${NotifTime.dayKey(TrustedClock.now())}';
    if (key != _sumKey) {
      _sumKey = key;
      _sum = InboxSummary.build(_s);
    }
    return _sum;
  }

  void _openIds(BuildContext context, Set<String> ids) {
    if (ids.isEmpty) return;
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => NotifTargetFrame(
        record: NotifRecord(
            id: 'inbox',
            link: NotifLink(NotifKind.group, 'inbox', refs: ids.toList()),
            title: Tr.t('من الصندوق الذكي'),
            body: Tr.p('{0} مشترك', [ids.length]),
            at: TrustedClock.now()),
        state: TargetState.open,
        showBack: true,
        child: SubscribersScreen(onlyIds: ids, notifScope: true),
      ),
    ));
  }

  void _settings(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => ListenableBuilder(
        listenable: _s,
        builder: (_, __) => SafeArea(
          child: ListView(shrinkWrap: true, children: [
            Padding(
              padding: EdgeInsets.fromLTRB(18, 0, 18, 6),
              child: Text(Tr.t('شنو تريد تجيك إشعاراته؟'),
                  style: TextStyle(fontWeight: FontWeight.w900, fontSize: 16)),
            ),
            for (final t in NotifType.values)
              SwitchListTile(
                title: Text(t.label),
                value: NotifType.enabled(_s.settings['notifTypes'], t),
                onChanged: (v) => _s.setNotifType(t, v),
              ),
          ]),
        ),
      ),
    );
  }

  static String _dayLabel(DateTime at, DateTime now) =>
      NotifTime.dayLabel(at, now);

  @override
  Widget build(BuildContext context) {
    final center = _center;
    return Scaffold(
      appBar: AppBar(
        title: Text(Tr.t('الإشعارات'),
            style: TextStyle(fontWeight: FontWeight.w800, fontSize: 17)),
        centerTitle: true,
        toolbarHeight: 50,
        actions: [
          ListenableBuilder(
            listenable: center,
            builder: (_, __) => IconButton(
              tooltip: Tr.t('علّم الكل مقروء'),
              iconSize: 21,
              onPressed: center.unreadCount == 0 ? null : center.markAllRead,
              icon: const Icon(Icons.done_all_rounded),
            ),
          ),
          IconButton(
            tooltip: Tr.t('إعدادات الإشعارات'),
            iconSize: 21,
            onPressed: () => _settings(context),
            icon: const Icon(Icons.tune_rounded),
          ),
        ],
      ),
      body: ListenableBuilder(
        listenable: center,
        builder: (context, _) {
          final all = center.items;
          final present = [
            for (final t in NotifType.values)
              if (all.any((e) => e.type == t)) t
          ];
          final type = present.contains(_type) ? _type : null;
          final unreadOnly = _filter == InboxFilter.unread;
          final items = [
            for (final r in all)
              if ((!unreadOnly || !r.read) &&
                  _filter.accepts(r.type) &&
                  (type == null || r.type == type))
                r
          ];
          final now = TrustedClock.now();
          final rows = <_Row>[const _HeaderRow()];
          if (items.isEmpty) {
            rows.add(_EmptyRow(all.isEmpty ? 'ماكو إشعارات' : 'ماكو إشعارات بهذا الفلتر'));
          } else {
            String? last;
            for (final r in items) {
              final d = _dayLabel(r.eventTime, now);
              if (d != last) {
                rows.add(_DayRow(d));
                last = d;
              }
              rows.add(_ItemRow(r));
            }
          }
          return ListView.builder(
            key: const PageStorageKey('smart-inbox'),
            padding: const EdgeInsets.fromLTRB(14, 4, 14, 24),
            itemCount: rows.length,
            itemBuilder: (context, i) => switch (rows[i]) {
              _HeaderRow() => _header(context, center, present, type),
              _DayRow(:final label) => _dayHeader(context, label),
              _ItemRow(:final r) => _tile(context, r),
              _EmptyRow(:final text) => _empty(context, text),
            },
          );
        },
      ),
    );
  }

  Widget _header(BuildContext context, NotificationCenter center, List<NotifType> present,
      NotifType? type) {
    final sum = _summary();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _summaryRow(context, center, sum),
      if (widget.showReminders) ...[
        const SizedBox(height: 10),
        _whatsAppCard(context),
      ],
      const SizedBox(height: 10),
      _filters(context, center, present, type),
      if (sum.attention.isNotEmpty) ...[
        const SizedBox(height: 12),
        _sectionTitle(context, 'تحتاج متابعتك'),
        for (final a in sum.attention) _attentionCard(context, a),
      ],
      const SizedBox(height: 6),
    ]);
  }

  Widget _summaryRow(BuildContext context, NotificationCenter center, InboxSummary sum) {
    final sc = SemanticColors.of(context);
    final cs = Theme.of(context).colorScheme;
    Widget card(String label, int n, Color color, VoidCallback? onTap, Key key) => Expanded(
          child: Material(
            key: key,
            color: cs.surfaceContainerHighest.withOpacity(.45),
            borderRadius: BorderRadius.circular(14),
            child: InkWell(
              borderRadius: BorderRadius.circular(14),
              onTap: onTap,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Text('$n',
                      style: TextStyle(
                          fontSize: 19, fontWeight: FontWeight.w900, color: n > 0 ? color : cs.outline)),
                  const SizedBox(height: 2),
                  Text(label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
                ]),
              ),
            ),
          ),
        );
    final ids = {for (final a in sum.attention) ...a.ids};
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(children: [
        card('تحتاج متابعة', sum.needsAction, sc.warn,
            ids.isEmpty ? null : () => _openIds(context, ids), const ValueKey('inbox-sum-action')),
        const SizedBox(width: 8),
        card('ديون متأخرة', sum.overdue.length, sc.debt,
            sum.overdue.isEmpty ? null : () => _openIds(context, sum.overdue.keys.toSet()),
            const ValueKey('inbox-sum-overdue')),
        const SizedBox(width: 8),
        card('غير مقروء', center.unreadCount, cs.primary,
            () => setState(() {
                  _filter = InboxFilter.unread;
                  _type = null;
                }),
            const ValueKey('inbox-sum-unread')),
      ]),
    );
  }

  Widget _whatsAppCard(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Material(
      color: cs.surfaceContainerHighest.withOpacity(.45),
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
            builder: (_) => const ReminderSectionsScreen())),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(children: [
            const Icon(Icons.chat_rounded, color: Color(0xFF1D9E75), size: 22),
            const SizedBox(width: 10),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(Tr.t('تذكيرات واتساب'),
                    style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5)),
                Text(Tr.t('متابعة الاشتراكات والمستحقات'),
                    style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
              ]),
            ),
            Icon(Icons.chevron_left_rounded, color: cs.outline, size: 20),
          ]),
        ),
      ),
    );
  }

  Widget _filters(BuildContext context, NotificationCenter center, List<NotifType> present,
      NotifType? type) {
    final cs = Theme.of(context).colorScheme;
    Widget chip(String label, bool selected, VoidCallback onTap) => Padding(
          padding: const EdgeInsetsDirectional.only(end: 6),
          child: ChoiceChip(
            label: Text(label, style: const TextStyle(fontSize: 12.5)),
            selected: selected,
            visualDensity: VisualDensity.compact,
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            onSelected: (_) => onTap(),
          ),
        );
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Expanded(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(children: [
              for (final f in InboxFilter.values)
                chip(
                    f == InboxFilter.unread ? '${f.label} (${center.unreadCount})' : f.label,
                    _filter == f && (f != InboxFilter.all || type == null),
                    () => setState(() {
                          _filter = f;
                          if (f == InboxFilter.all) _type = null;
                        })),
            ]),
          ),
        ),
        if (present.isNotEmpty)
          IconButton(
            key: const ValueKey('inbox-categories'),
            tooltip: Tr.t('التصنيفات'),
            visualDensity: VisualDensity.compact,
            iconSize: 20,
            color: _showTypes || type != null ? cs.primary : cs.onSurfaceVariant,
            onPressed: () => setState(() => _showTypes = !_showTypes),
            icon: const Icon(Icons.filter_list_rounded),
          ),
      ]),
      if (_showTypes && present.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(children: [
              for (final t in present)
                chip(t.label, type == t, () => setState(() => _type = type == t ? null : t)),
            ]),
          ),
        ),
    ]);
  }

  Widget _sectionTitle(BuildContext context, String t) => Padding(
        padding: const EdgeInsets.only(bottom: 6, top: 2),
        child: Text(t,
            style: TextStyle(
                fontWeight: FontWeight.w800,
                fontSize: 13,
                color: Theme.of(context).colorScheme.onSurfaceVariant)),
      );

  Color _kindColor(BuildContext context, String kind) {
    final sc = SemanticColors.of(context);
    return switch (kind) {
      'debt' => sc.debt,
      'warn' => sc.warn,
      'info' => sc.info,
      'bad' => sc.bad,
      _ => Theme.of(context).colorScheme.primary,
    };
  }

  Widget _attentionCard(BuildContext context, InboxAttention a) {
    final cs = Theme.of(context).colorScheme;
    final color = _kindColor(context, a.kind);
    final review = a.kind == 'review';
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Material(
        key: ValueKey('inbox-attn-${a.key}'),
        color: cs.surface,
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(color: cs.outlineVariant.withOpacity(.6))),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: review
              ? () => Navigator.of(context).push(MaterialPageRoute<void>(
                  builder: (_) => const ExternalActivationsScreen()))
              : () => _openIds(context, a.ids),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            child: Row(children: [
              Icon(a.icon, color: color, size: 20),
              const SizedBox(width: 10),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(review ? a.title : '${a.title} · ${a.count}',
                      style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
                  if (a.detail.isNotEmpty)
                    Text(a.detail,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant)),
                ]),
              ),
              Text(review ? 'مراجعة' : 'عرض',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: color)),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _dayHeader(BuildContext context, String label) => Padding(
        padding: const EdgeInsets.fromLTRB(2, 12, 2, 6),
        child: Text(label,
            style: TextStyle(
                fontWeight: FontWeight.w800,
                fontSize: 12.5,
                color: Theme.of(context).colorScheme.onSurfaceVariant)),
      );

  Widget _empty(BuildContext context, String text) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 50),
      child: Column(children: [
        Icon(Icons.notifications_none_rounded, size: 48, color: cs.outline),
        const SizedBox(height: 10),
        Text(text, style: TextStyle(color: cs.onSurfaceVariant)),
      ]),
    );
  }

  /// لون دلالي للأيقونة فقط (الخلفية تبقى من الثيم).
  Color _typeColor(BuildContext context, NotifRecord r) {
    final sc = SemanticColors.of(context);
    final cs = Theme.of(context).colorScheme;
    final t = r.title;
    return switch (r.type) {
      NotifType.finance when t.contains('تجديد') || t.contains('تمديد') => sc.download,
      NotifType.finance || NotifType.overdue || NotifType.promise || NotifType.wallet => sc.debt,
      NotifType.external => sc.ok,
      NotifType.suspended when t.contains('استئناف') || t.contains('رجعوا') => sc.ok,
      NotifType.suspended || NotifType.fat => sc.bad,
      NotifType.expired || NotifType.nearEnd => sc.warn,
      NotifType.offline || NotifType.weakSignal || NotifType.ticket => sc.info,
      NotifType.sync => cs.outline,
    };
  }

  IconData _typeIcon(NotifRecord r) => switch (r.type) {
        NotifType.finance => Icons.payments_outlined,
        NotifType.overdue => Icons.hourglass_bottom_rounded,
        NotifType.promise => Icons.event_available_outlined,
        NotifType.wallet => Icons.account_balance_wallet_outlined,
        NotifType.external => Icons.bolt_rounded,
        NotifType.suspended => Icons.pause_circle_outline_rounded,
        NotifType.fat => Icons.report_gmailerrorred_rounded,
        NotifType.expired || NotifType.nearEnd => Icons.timer_outlined,
        NotifType.offline => Icons.wifi_off_rounded,
        NotifType.weakSignal => Icons.settings_input_antenna_rounded,
        NotifType.ticket => Icons.confirmation_number_outlined,
        NotifType.sync => NotificationCenterScreen.iconOf(r.link.kind),
      };

  Widget _tile(BuildContext context, NotifRecord r) {
    final cs = Theme.of(context).colorScheme;
    final unread = !r.read;
    final color = _typeColor(context, r);
    final body = r.body.trim() == 'اضغط لفتح بطاقته' ? '' : r.body.trim();
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Material(
        color: cs.surface,
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(
                color: unread ? cs.primary.withOpacity(.35) : cs.outlineVariant.withOpacity(.6))),
        child: InkWell(
          key: ValueKey('notif-${r.id}'),
          borderRadius: BorderRadius.circular(14),
          onTap: () => _open(context, r),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Container(
                width: 30,
                height: 30,
                margin: const EdgeInsets.only(top: 1),
                decoration: BoxDecoration(
                    color: color.withOpacity(.12), shape: BoxShape.circle),
                child: Icon(_typeIcon(r), color: color, size: 17),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(r.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontWeight: unread ? FontWeight.w800 : FontWeight.w600,
                          fontSize: 13.5)),
                  if (body.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(body,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                    ),
                  const SizedBox(height: 3),
                  Text(NotifTime.full(r.eventTime, TrustedClock.now()),
                      key: ValueKey('notif-time-${r.id}'),
                      style: TextStyle(
                          fontSize: 11.5,
                          color: NotificationCenterScreen.timeColor(cs))),
                ]),
              ),
              if (unread)
                Container(
                  width: 8,
                  height: 8,
                  margin: const EdgeInsetsDirectional.only(start: 6, top: 6),
                  decoration: BoxDecoration(color: cs.primary, shape: BoxShape.circle),
                ),
            ]),
          ),
        ),
      ),
    );
  }
}
