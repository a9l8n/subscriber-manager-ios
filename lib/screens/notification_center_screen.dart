import 'package:flutter/material.dart';

import '../services/app_state.dart';
import '../services/notification_center.dart';
import '../services/smart/smart_index.dart';
import 'financial_center_screen.dart';
import 'shell.dart';
import 'subscriber_detail_screen.dart';
import 'subscribers_screen.dart';
import 'tickets_screen.dart';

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
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => NotifTargetFrame(record: r, state: st, child: page),
    ));
  }

  static Widget? _pageFor(AppState state, NotifRecord r, NotifLookup lookup) {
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
        return const FinancialCenterScreen();
      case NotifKind.ticket:
        return TicketDetailScreen(id: l.ref, preview: const {});
      case NotifKind.issue:
      case NotifKind.group:
        final ids = NotifResolver.liveRefs(l, lookup).toSet();
        if (ids.isEmpty && l.kind == NotifKind.group) return null;
        return SubscribersScreen(onlyIds: ids.isEmpty ? null : ids);
    }
  }
}

/// إطار الصفحة المستهدفة: شريط علوي يبرز الحدث وحالته الحالية، والرجوع يعيدك للمركز.
class NotifTargetFrame extends StatefulWidget {
  const NotifTargetFrame(
      {super.key, required this.record, required this.state, required this.child});

  final NotifRecord record;
  final TargetState state;
  final Widget child;

  @override
  State<NotifTargetFrame> createState() => _NotifTargetFrameState();
}

class _NotifTargetFrameState extends State<NotifTargetFrame> {
  bool _shown = true;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final resolved = widget.state == TargetState.resolved;
    final color = resolved ? const Color(0xFF22A06B) : const Color(0xFFE9A200);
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
        Expanded(
          child: _shown
              ? MediaQuery.removePadding(
                  context: context, removeTop: true, child: widget.child)
              : widget.child,
        ),
      ]),
    );
  }
}

class NotificationCenterScreen extends StatelessWidget {
  const NotificationCenterScreen(
      {super.key, this.state, this.center, this.onOpen, this.showReminders = true});

  /// للاختبارات: حالة/مركز/فتح بديلة بدل AppState.i والتنقل الحقيقي.
  final AppState? state;
  final NotificationCenter? center;
  final Future<void> Function(BuildContext context, NotifRecord r)? onOpen;
  final bool showReminders;

  AppState get _s => state ?? AppState.i;

  void _open(BuildContext context, NotifRecord r) {
    (center ?? _s.notifications).markRead(r.id);
    final f = onOpen;
    if (f != null) {
      f(context, r);
    } else {
      NotificationNavigator.open(context, _s, r);
    }
  }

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
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final center = this.center ?? _s.notifications;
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
        ],
      ),
      body: ListenableBuilder(
        listenable: center,
        builder: (context, _) {
          final items = center.items;
          return ListView(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 24),
            children: [
              if (showReminders) Card(
                elevation: 0,
                child: ListTile(
                  leading: const Icon(Icons.alarm_rounded),
                  title: const Text('تذكيرات واتساب',
                      style: TextStyle(fontWeight: FontWeight.w800)),
                  subtitle: const Text('اللي ينتهي أو عليه دين'),
                  trailing: const Icon(Icons.chevron_left_rounded),
                  onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                      builder: (_) => const ReminderSectionsScreen())),
                ),
              ),
              if (showReminders) const SizedBox(height: 6),
              if (items.isEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 60),
                  child: Column(children: [
                    Icon(Icons.notifications_none_rounded,
                        size: 54, color: cs.outline),
                    const SizedBox(height: 10),
                    Text('ماكو إشعارات',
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
              child: Icon(iconOf(r.link.kind), color: cs.primary, size: 20),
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
                    Text(ago(r.at),
                        style: TextStyle(fontSize: 11, color: cs.outline)),
                  ]),
            ),
          ]),
        ),
      ),
    );
  }
}
