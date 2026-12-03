import 'package:flutter/material.dart';

import '../services/app_state.dart';
import '../services/notification_center.dart';
import '../services/smart/smart_index.dart';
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
                              '${r.body}\nالحالة هسه: ${NotifResolver.stateText(widget.state)}',
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  fontSize: 12, color: cs.onSurfaceVariant)),
                        ]),
                  ),
                  IconButton(
                    tooltip: 'إخفاء',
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
        label: 'رجوع',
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

  static String ago(DateTime t, [DateTime? now]) {
    final d = (now ?? DateTime.now()).difference(t);
    if (d.inMinutes < 1) return 'هسه';
    if (d.inMinutes < 60) return 'قبل ${d.inMinutes} دقيقة';
    if (d.inHours < 24) return 'قبل ${d.inHours} ساعة';
    return 'قبل ${d.inDays} يوم';
  }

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

class _NotificationCenterScreenState extends State<NotificationCenterScreen> {
  bool _unreadOnly = false;
  NotifType? _type;

  AppState get _s => widget.state ?? AppState.i;
  NotificationCenter get _center => widget.center ?? _s.notifications;

  void _open(BuildContext context, NotifRecord r) {
    _center.markRead(r.id);
    final f = widget.onOpen;
    if (f != null) {
      f(context, r);
    } else {
      NotificationNavigator.open(context, _s, r);
    }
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
            const Padding(
              padding: EdgeInsets.fromLTRB(18, 0, 18, 6),
              child: Text('شنو تريد تجيك إشعاراته؟',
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

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final center = _center;
    return Scaffold(
      appBar: AppBar(
        title: const Text('الإشعارات'),
        centerTitle: true,
        actions: [
          ListenableBuilder(
            listenable: center,
            builder: (_, __) => IconButton(
              tooltip: 'علّم الكل مقروء',
              onPressed: center.unreadCount == 0 ? null : center.markAllRead,
              icon: const Icon(Icons.done_all_rounded),
            ),
          ),
          IconButton(
            tooltip: 'أنواع الإشعارات',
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
          final items = [
            for (final r in all)
              if ((!_unreadOnly || !r.read) && (type == null || r.type == type)) r
          ];
          return ListView(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 24),
            children: [
              if (widget.showReminders)
                Card(
                  elevation: 0,
                  child: ListTile(
                    leading: const Icon(Icons.alarm_rounded),
                    title: const Text('تذكيرات واتساب',
                        style: TextStyle(fontWeight: FontWeight.w800)),
                    subtitle: const Text('اللي ينتهي أو عليه دين'),
                    trailing: const Icon(Icons.chevron_left_rounded),
                    onTap: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                            builder: (_) => const ReminderSectionsScreen())),
                  ),
                ),
              if (all.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Wrap(spacing: 6, runSpacing: 4, children: [
                    ChoiceChip(
                      label: const Text('الكل'),
                      selected: !_unreadOnly && type == null,
                      onSelected: (_) => setState(() {
                        _unreadOnly = false;
                        _type = null;
                      }),
                    ),
                    ChoiceChip(
                      label: Text('غير المقروء (${center.unreadCount})'),
                      selected: _unreadOnly,
                      onSelected: (v) => setState(() => _unreadOnly = v),
                    ),
                    for (final t in present)
                      ChoiceChip(
                        label: Text(t.label),
                        selected: type == t,
                        onSelected: (v) => setState(() => _type = v ? t : null),
                      ),
                  ]),
                ),
              if (items.isEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 60),
                  child: Column(children: [
                    Icon(Icons.notifications_none_rounded,
                        size: 54, color: cs.outline),
                    const SizedBox(height: 10),
                    Text(all.isEmpty ? 'ماكو إشعارات' : 'ماكو إشعارات بهذا الفلتر',
                        style: TextStyle(color: cs.onSurfaceVariant)),
                  ]),
                ),
              for (final r in items) _card(context, cs, r),
            ],
          );
        },
      ),
    );
  }

  Widget _card(BuildContext context, ColorScheme cs, NotifRecord r) {
    final unread = !r.read;
    return Card(
      elevation: 0,
      margin: const EdgeInsets.only(bottom: 8),
      color: unread ? cs.primary.withOpacity(.07) : cs.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
            color: unread ? cs.primary.withOpacity(.35) : cs.outlineVariant),
      ),
      // البطاقة كاملها قابلة للضغط
      child: InkWell(
        key: ValueKey('notif-${r.id}'),
        borderRadius: BorderRadius.circular(16),
        onTap: () => _open(context, r),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            CircleAvatar(
              radius: 19,
              backgroundColor: cs.primary.withOpacity(.12),
              child: Icon(NotificationCenterScreen.iconOf(r.link.kind), color: cs.primary, size: 20),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(children: [
                      Expanded(
                        child: Text(r.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontWeight:
                                    unread ? FontWeight.w900 : FontWeight.w700,
                                fontSize: 14)),
                      ),
                      if (unread)
                        Container(
                          width: 9,
                          height: 9,
                          margin: const EdgeInsetsDirectional.only(start: 6),
                          decoration: BoxDecoration(
                              color: cs.primary, shape: BoxShape.circle),
                        ),
                    ]),
                    const SizedBox(height: 3),
                    Text(r.body,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 12.5, color: cs.onSurfaceVariant)),
                    const SizedBox(height: 4),
                    Text(NotificationCenterScreen.ago(r.at),
                        style: TextStyle(fontSize: 11, color: cs.outline)),
                  ]),
            ),
          ]),
        ),
      ),
    );
  }
}
