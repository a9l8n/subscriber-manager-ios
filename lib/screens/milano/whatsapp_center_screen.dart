import 'package:flutter/material.dart';

import '../../core/semantic_colors.dart';
import '../../models/subscriber.dart';
import '../../services/app_state.dart';
import '../../services/messaging/gateway_models.dart';
import '../../services/messaging/hold_reasons.dart';
import '../../services/messaging/milano_catalog.dart';
import '../../services/messaging/milano_connect.dart';
import '../../services/messaging/milano_store.dart';
import '../../services/messaging/rules_engine.dart';
import '../../services/messaging/template_engine.dart';
import '../subscriber_detail_screen.dart';
import 'milano_ui.dart';
import 'template_editor_screen.dart';

/// مركز الواتساب الذكي — لوحة MILANO Connect.
class WhatsAppCenterScreen extends StatefulWidget {
  /// للاختبارات فقط: متحكم بديل (خادم وهمي وتخزين بالذاكرة).
  final MilanoConnect? controller;
  final int initialTab;
  const WhatsAppCenterScreen({super.key, this.controller, this.initialTab = 0});

  @override
  State<WhatsAppCenterScreen> createState() => _WhatsAppCenterScreenState();
}

class _WhatsAppCenterScreenState extends State<WhatsAppCenterScreen> {
  late final MilanoConnect m = widget.controller ?? MilanoConnect.i;

  @override
  void initState() {
    super.initState();
    m.init().then((_) {
      if (widget.controller == null) m.attachToApp();
      if (mounted) m.refresh();
    });
    m.startPolling();
  }

  @override
  void dispose() {
    m.stopPolling();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 5,
      initialIndex: widget.initialTab,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('مركز الواتساب الذكي'),
          actions: [
            ListenableBuilder(
              listenable: m,
              builder: (_, __) => m.busy
                  ? const Padding(
                      padding: EdgeInsets.all(16),
                      child: SizedBox(
                          width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)))
                  : IconButton(
                      tooltip: 'تحديث',
                      icon: const Icon(Icons.refresh_rounded),
                      onPressed: () => m.refresh()),
            ),
          ],
          bottom: const TabBar(isScrollable: true, tabAlignment: TabAlignment.start, tabs: [
            Tab(text: 'الحالة'),
            Tab(text: 'الطابور'),
            Tab(text: 'القواعد'),
            Tab(text: 'القوالب'),
            Tab(text: 'الربط'),
          ]),
        ),
        body: ListenableBuilder(
          listenable: m,
          builder: (context, _) {
            if (!m.ready) return const Center(child: CircularProgressIndicator());
            return Column(children: [
              _EmergencyBar(m),
              Expanded(
                child: TabBarView(children: [
                  _StatusTab(m),
                  _QueueTab(m),
                  _RulesTab(m),
                  _TemplatesTab(m),
                  _ConnectionTab(m),
                ]),
              ),
            ]);
          },
        ),
      ),
    );
  }
}

// ───────────────────────── الإيقاف الطارئ ─────────────────────────
class _EmergencyBar extends StatelessWidget {
  final MilanoConnect m;
  const _EmergencyBar(this.m);

  Future<void> _toggle(BuildContext context) async {
    final on = !m.emergency;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(on ? 'إيقاف طارئ لكل الإرسال؟' : 'رفع الإيقاف الطارئ؟'),
        content: Text(on
            ? 'يوقف أي إرسال جديد فوراً من التطبيق ويطلب إيقاف السيرفر. الرسائل اللي بالطابور تبقى محجوزة، '
                'والإلغاء ومزامنة البيانات يستمرون.'
            : 'الإرسال يرجع حسب وضع الإرسال الحالي (${MilanoUi.mode(m.mode)}). تأكد إن سبب الإيقاف انحل.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('لا')),
          FilledButton(
              style: on
                  ? FilledButton.styleFrom(backgroundColor: SemanticColors.of(c).bad)
                  : null,
              onPressed: () => Navigator.pop(c, true),
              child: Text(on ? 'أوقف هسه' : 'ارفع الإيقاف')),
        ],
      ),
    );
    if (ok != true) return;
    final err = await m.setEmergency(on);
    if (err != null && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('الإيقاف المحلي ${on ? 'مفعّل' : 'مرفوع'}، بس السيرفر ما استجاب: $err')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final bad = SemanticColors.of(context).bad;
    if (m.emergency) {
      return Container(
        width: double.infinity,
        color: bad.withOpacity(.12),
        padding: const EdgeInsets.fromLTRB(14, 8, 14, 8),
        child: Row(children: [
          Icon(Icons.front_hand_rounded, color: bad),
          const SizedBox(width: 8),
          Expanded(
            child: Text('الإيقاف الطارئ مفعّل ${MilanoUi.ago(m.store.emergencyAt, m.now())} — ماكو أي إرسال',
                style: TextStyle(color: bad, fontWeight: FontWeight.w800)),
          ),
          FilledButton(onPressed: () => _toggle(context), child: const Text('رفع الإيقاف')),
        ]),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 4),
      child: SizedBox(
        width: double.infinity,
        child: OutlinedButton.icon(
          style: OutlinedButton.styleFrom(
              foregroundColor: bad,
              side: BorderSide(color: bad, width: 1.4),
              padding: const EdgeInsets.symmetric(vertical: 12)),
          onPressed: () => _toggle(context),
          icon: const Icon(Icons.front_hand_rounded),
          label: const Text('إيقاف طارئ لكل الإرسال',
              style: TextStyle(fontWeight: FontWeight.w800)),
        ),
      ),
    );
  }
}

// ───────────────────────── الحالة ─────────────────────────
class _StatusTab extends StatelessWidget {
  final MilanoConnect m;
  const _StatusTab(this.m);

  Future<void> _mode(BuildContext context, SendMode v) async {
    if (v == SendMode.auto) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('تفعيل الإرسال التلقائي؟'),
          content: const Text(
              'ينرسل تلقائياً فقط:\n• القواعد المفعّلة بوضع «تلقائي»\n• للمشتركين الموافقين على نفس نوع الرسالة\n'
              '• بعد تحقق السيرفر من حداثة البيانات\n\n'
              'الموافقة غير المحددة تبقى للمراجعة والإرسال اليدوي، والرافض ما ينرسل له شي.\n'
              'ربط واتساب ويب غير رسمي وممكن الحساب يتقيد أو ينحظر.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('لا')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('فعّل')),
          ],
        ),
      );
      if (ok != true) return;
    }
    await m.setSendMode(v);
  }

  @override
  Widget build(BuildContext context) {
    final sc = SemanticColors.of(context);
    final cs = Theme.of(context).colorScheme;
    final s = m.status;
    final err = m.lastError;
    final now = m.now();
    final online = m.configured && s != null && err is! GatewayOffline && err is! GatewayAuthFailed;
    final serverText = !m.configured
        ? 'غير مربوط'
        : err is GatewayOffline
            ? 'ما يستجيب'
            : err is GatewayAuthFailed
                ? 'المفتاح مرفوض'
                : s == null
                    ? 'بانتظار أول فحص'
                    : 'متصل';
    final waText = switch (s?.whatsapp) {
      WaSessionState.connected => ('متصل', sc.ok),
      WaSessionState.qrRequired => ('يحتاج مسح QR من برنامج الويندوز', sc.warn),
      WaSessionState.disconnected => ('مفصول', sc.bad),
      WaSessionState.restricted => ('مقيّد من واتساب', sc.bad),
      _ => ('غير معروف', cs.onSurfaceVariant),
    };
    final review = m.review.length;
    final manual = m.review.where((c) => c.manualOnly).length;
    return RefreshIndicator(
      onRefresh: () => m.refresh(),
      child: ListView(padding: const EdgeInsets.fromLTRB(14, 8, 14, 24), children: [
        MilanoCard(
          title: 'سيرفر MILANO Connect',
          icon: Icons.dns_outlined,
          tone: online ? sc.ok : (m.configured ? sc.bad : cs.onSurfaceVariant),
          trailing: MilanoPill(serverText, online ? sc.ok : (m.configured ? sc.bad : cs.onSurfaceVariant)),
          children: [
            if (s != null) MilanoRow('السيرفر', '${s.serverName} ${s.serverVersion}'),
            MilanoRow('آخر فحص', MilanoUi.ago(m.statusAt, now)),
            if (s?.paused == true) MilanoRow('الإرسال بالسيرفر', 'موقوف${s?.pauseReason == null ? '' : ' (${s!.pauseReason})'}', color: sc.warn),
            if (err != null && m.configured)
              MilanoRow('آخر خطأ', err.message, color: sc.bad),
            if (!m.configured)
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(
                    onPressed: () => DefaultTabController.of(context).animateTo(4),
                    icon: const Icon(Icons.link_rounded),
                    label: const Text('اربط السيرفر')),
              ),
          ],
        ),
        MilanoCard(
          title: 'حساب واتساب',
          icon: Icons.chat_outlined,
          tone: waText.$2,
          trailing: MilanoPill(waText.$1, waText.$2),
          children: [
            Text(
              'الربط عن طريق واتساب ويب غير رسمي، وممكن الحساب يتقيد أو ينحظر. التطبيق ما يستخدم أي طريقة للتحايل على قيود واتساب.',
              style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
            ),
          ],
        ),
        MilanoCard(
          title: 'المزامنة والبيانات',
          icon: Icons.sync_rounded,
          tone: m.needsSourceRefresh || m.rejectedOps.isNotEmpty ? sc.warn : sc.info,
          children: [
            MilanoRow('آخر تحديث لبيانات المشتركين', MilanoUi.ago(AppState.i.lastRefreshAt?.toUtc(), now)),
            MilanoRow('آخر مزامنة بالسيرفر', MilanoUi.ago(s?.lastSyncAt, now)),
            MilanoRow('آخر إرسال للسيرفر', MilanoUi.ago(m.store.lastFlushAt, now)),
            MilanoRow('عمليات تنتظر الإرسال', '${m.pendingOps}'),
            if (m.rejectedOps.isNotEmpty)
              MilanoRow('عمليات مرفوضة تحتاج مراجعة', '${m.rejectedOps.length}', color: sc.warn),
            for (final o in m.rejectedOps.take(5))
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.report_outlined, color: sc.warn),
                title: Text(switch (o['kind']) {
                  'enqueue' => 'إرسال رسالة',
                  'cancel' => 'طلب إلغاء',
                  'sync' => 'مزامنة',
                  _ => '${o['kind']}',
                }),
                subtitle: Text('${o['error'] ?? ''}'),
                trailing: TextButton(
                    onPressed: () => m.dropRejected('${o['id']}'), child: const Text('شيلها')),
              ),
            if (m.needsSourceRefresh)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text('أكو تعارض: نسخة السيرفر أحدث أو مساوية. حدّث البيانات من البوابة قبل أي إرسال.',
                    style: TextStyle(color: sc.warn, fontSize: 12.5)),
              ),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton.icon(
                onPressed: () async {
                  await AppState.i.refresh();
                  m.needsSourceRefresh = false;
                  await m.refresh();
                },
                icon: const Icon(Icons.cloud_download_outlined),
                label: const Text('حدّث من البوابة وزامن'),
              ),
            ),
          ],
        ),
        MilanoCard(
          title: 'وضع الإرسال',
          icon: Icons.tune_rounded,
          children: [
            SegmentedButton<SendMode>(
              segments: const [
                ButtonSegment(value: SendMode.manual, label: Text('يدوي'), icon: Icon(Icons.touch_app_outlined)),
                ButtonSegment(value: SendMode.auto, label: Text('تلقائي'), icon: Icon(Icons.bolt_rounded)),
                ButtonSegment(value: SendMode.dryRun, label: Text('تجربة'), icon: Icon(Icons.science_outlined)),
              ],
              selected: {m.mode},
              onSelectionChanged: (v) => _mode(context, v.first),
            ),
            const SizedBox(height: 8),
            Text(
              switch (m.mode) {
                SendMode.manual =>
                  'كل رسالة تنتظر مراجعتك: تفتح واتساب بالنص الجاهز، أو توافق عليها حتى تنرسل عبر السيرفر.',
                SendMode.auto =>
                  'القواعد التلقائية ترسل بوقتها للموافقين فقط. الموافقة غير المحددة تبقى يدوية.',
                SendMode.dryRun =>
                  'تجربة: كلشي يمشي بدون إرسال حقيقي، والحدث المُجرَّب ما يرجع ينرسل بعدين.',
              },
              style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
            ),
          ],
        ),
        MilanoCard(
          title: 'ملخص الرسائل',
          icon: Icons.inbox_outlined,
          children: [
            MilanoRow('تنتظر مراجعتك', '$review'),
            MilanoRow('يدوية فقط (موافقة ناقصة)', '$manual', color: manual > 0 ? sc.warn : null),
            MilanoRow('مستبعدة بآخر تقييم', '${m.skipped.length}'),
            if (s != null)
              for (final e in s.counts.entries.where((e) => e.value > 0))
                MilanoRow(MilanoUi.status(e.key), '${e.value}', color: MilanoUi.statusColor(context, e.key)),
            MilanoRow('آخر تقييم للقواعد', MilanoUi.ago(m.lastEvaluationAt, now)),
          ],
        ),
      ]),
    );
  }
}

// ───────────────────────── الطابور ─────────────────────────
enum _QFilter { upcoming, attention, review, all }

class _QueueTab extends StatefulWidget {
  final MilanoConnect m;
  const _QueueTab(this.m);
  @override
  State<_QueueTab> createState() => _QueueTabState();
}

class _QueueTabState extends State<_QueueTab> {
  _QFilter f = _QFilter.upcoming;
  MilanoConnect get m => widget.m;

  List<QueueItem> _items() {
    final all = m.queue;
    return switch (f) {
      _QFilter.upcoming => [
          for (final q in all)
            if (q.status == MessageStatus.scheduled ||
                q.status == MessageStatus.queued ||
                q.status == MessageStatus.sending)
              q
        ],
      _QFilter.attention => [for (final q in all) if (q.needsAttention) q],
      _QFilter.review => [for (final q in all) if (q.local != null) q],
      _QFilter.all => all,
    };
  }

  @override
  Widget build(BuildContext context) {
    final items = _items();
    final skips = <String, int>{};
    for (final s in m.skipped) {
      skips[s.reason] = (skips[s.reason] ?? 0) + 1;
    }
    return Column(children: [
      SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 2),
        child: Row(children: [
          for (final (v, t) in [
            (_QFilter.upcoming, 'القادمة'),
            (_QFilter.attention, 'تحتاج انتباه'),
            (_QFilter.review, 'المراجعة'),
            (_QFilter.all, 'الكل'),
          ])
            Padding(
              padding: const EdgeInsetsDirectional.only(end: 6),
              child: ChoiceChip(
                  label: Text(t), selected: f == v, onSelected: (_) => setState(() => f = v)),
            ),
        ]),
      ),
      Expanded(
        child: RefreshIndicator(
          onRefresh: () => m.refresh(),
          child: ListView.builder(
            padding: const EdgeInsets.fromLTRB(12, 6, 12, 24),
            itemCount: items.length + 1 + (f == _QFilter.attention ? skips.length : 0),
            itemBuilder: (context, i) {
              if (i == 0) {
                return items.isEmpty && (f != _QFilter.attention || skips.isEmpty)
                    ? const Padding(
                        padding: EdgeInsets.all(32),
                        child: Center(child: Text('ماكو رسائل هنا')),
                      )
                    : const SizedBox.shrink();
              }
              final k = i - 1;
              if (k < items.length) return _QueueTile(m, items[k]);
              final e = skips.entries.elementAt(k - items.length);
              return _SkipTile(m, e.key, e.value);
            },
          ),
        ),
      ),
    ]);
  }
}

Future<void> runHoldFix(BuildContext context, MilanoConnect m, HoldFix fix, String subscriberId) async {
  switch (fix) {
    case HoldFix.refreshData:
      await AppState.i.refresh();
      await m.refresh();
    case HoldFix.syncNow:
      await m.refresh();
    case HoldFix.editTemplate:
      DefaultTabController.maybeOf(context)?.animateTo(3);
    case HoldFix.reviewSchedule:
      DefaultTabController.maybeOf(context)?.animateTo(2);
    case HoldFix.confirmIdentity ||
          HoldFix.editPhone ||
          HoldFix.recordConsent ||
          HoldFix.resumeMessaging:
      openSubscriber(context, subscriberId);
    case HoldFix.none:
      break;
  }
}

void openSubscriber(BuildContext context, String id) {
  final row = AppState.i.subs.where((r) {
    final self = r['self'];
    return self is Map && '${self['id']}' == id;
  });
  if (row.isEmpty) {
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('المشترك مو موجود بالبيانات الحالية')));
    return;
  }
  Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => SubscriberDetailScreen(sub: Subscriber.fromPortal(row.first))));
}

class _QueueTile extends StatelessWidget {
  final MilanoConnect m;
  final QueueItem q;
  const _QueueTile(this.m, this.q);

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final sc = SemanticColors.of(context);
    final local = q.local;
    final color = local != null
        ? (q.manualOnly ? sc.warn : sc.info)
        : MilanoUi.statusColor(context, q.status);
    final label = local == null
        ? MilanoUi.status(q.status)
        : q.manualOnly
            ? 'يدوي فقط'
            : local.message.dryRun
                ? 'تجربة'
                : local.needsReview
                    ? 'تنتظر مراجعتك'
                    : 'تلقائي بوقته';
    final hold = q.holdReason == null ? null : HoldReasons.of(q.holdReason);
    final srv = q.server;
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Expanded(
              child: InkWell(
                onTap: () => openSubscriber(context, q.subscriberId),
                child: Text(q.name,
                    style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
              ),
            ),
            MilanoPill(label, color),
          ]),
          const SizedBox(height: 3),
          Text('${MilanoCatalog.label(q.eventType)} • ${MilanoUi.time(q.at)}',
              style: TextStyle(color: cs.onSurfaceVariant, fontSize: 12.5)),
          if (hold != null) ...[
            const SizedBox(height: 6),
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                  color: sc.warn.withOpacity(.08), borderRadius: BorderRadius.circular(10)),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Text('ليش محجوزة: ${hold.title}',
                    style: TextStyle(fontWeight: FontWeight.w700, color: sc.warn)),
                Text(hold.why, style: const TextStyle(fontSize: 12.5)),
                if (hold.fix != HoldFix.none)
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: TextButton(
                        onPressed: () => runHoldFix(context, m, hold.fix, q.subscriberId),
                        child: Text(hold.fixLabel)),
                  ),
              ]),
            ),
          ],
          if (q.error != null && q.error!.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text('السبب: ${q.error}', style: TextStyle(color: sc.bad, fontSize: 12.5)),
            ),
          Wrap(spacing: 4, alignment: WrapAlignment.end, children: [
            if (local != null) ...[
              TextButton.icon(
                onPressed: () => _preview(context, local.message.text),
                icon: const Icon(Icons.visibility_outlined, size: 18),
                label: const Text('النص'),
              ),
              TextButton.icon(
                onPressed: () async {
                  final ok = await m.sendManually(local);
                  if (!ok && context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('ما نجح فتح واتساب أو الرقم غير صالح')));
                  }
                },
                icon: const Icon(Icons.open_in_new_rounded, size: 18),
                label: const Text('افتح واتساب'),
              ),
              if (!q.manualOnly && m.configured && !m.emergency)
                TextButton.icon(
                  onPressed: () async {
                    final e = await m.approve(local);
                    if (e != null && context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e)));
                    }
                  },
                  icon: const Icon(Icons.send_rounded, size: 18),
                  label: Text(local.message.dryRun ? 'جرّبها' : 'أرسل عبر السيرفر'),
                ),
              TextButton(onPressed: () => m.dismiss(local), child: const Text('تجاهل')),
            ],
            if (srv != null && srv.status.cancellable)
              TextButton.icon(
                onPressed: () async {
                  final e = await m.cancelServer(srv);
                  if (e != null && context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e)));
                  }
                },
                icon: const Icon(Icons.cancel_outlined, size: 18),
                label: const Text('إلغاء'),
              ),
          ]),
        ]),
      ),
    );
  }

  void _preview(BuildContext context, String text) => showModalBottomSheet(
        context: context,
        showDragHandle: true,
        builder: (c) => SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 16),
            child: WhatsAppBubblePreview(text),
          ),
        ),
      );
}

class _SkipTile extends StatelessWidget {
  final MilanoConnect m;
  final String reason;
  final int count;
  const _SkipTile(this.m, this.reason, this.count);
  @override
  Widget build(BuildContext context) {
    final h = HoldReasons.of(reason);
    final sc = SemanticColors.of(context);
    final first = m.skipped.firstWhere((s) => s.reason == reason);
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        leading: Icon(Icons.block_rounded, color: sc.warn),
        title: Text('مستبعدة: ${h.title} ($count)'),
        subtitle: Text(h.why),
        trailing: h.fix == HoldFix.none
            ? null
            : TextButton(
                onPressed: () => runHoldFix(context, m, h.fix, first.subscriberId),
                child: Text(h.fixLabel)),
      ),
    );
  }
}

// ───────────────────────── القواعد ─────────────────────────
class _RulesTab extends StatelessWidget {
  final MilanoConnect m;
  const _RulesTab(this.m);

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final groups = <String, List<EventKind>>{};
    for (final k in MilanoCatalog.kinds) {
      groups.putIfAbsent(k.group, () => []).add(k);
    }
    return ListView(padding: const EdgeInsets.fromLTRB(12, 8, 12, 24), children: [
      Text(
        'كل القواعد متوقفة بالبداية. القاعدة «تلقائي» ترسل بس إذا وضع الإرسال تلقائي والمشترك موافق على نوعها؛ '
        'غير هيج تطلع للمراجعة. التسديد والتجديد يلغون التذكيرات المعلّقة دائماً.',
        style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
      ),
      const SizedBox(height: 8),
      for (final g in groups.entries) ...[
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 10, 4, 4),
          child: Text(g.key, style: const TextStyle(fontWeight: FontWeight.w800)),
        ),
        for (final k in g.value) _RuleTile(m, k),
      ],
    ]);
  }
}

class _RuleTile extends StatelessWidget {
  final MilanoConnect m;
  final EventKind k;
  const _RuleTile(this.m, this.k);

  String _hm(int minutes) {
    final h = minutes ~/ 60, mm = minutes % 60;
    final h12 = h % 12 == 0 ? 12 : h % 12;
    return '$h12:${mm.toString().padLeft(2, '0')} ${h < 12 ? 'ص' : 'م'}';
  }

  @override
  Widget build(BuildContext context) {
    final r = m.store.rules[k.type]!;
    final parts = <String>[
      MilanoUi.ruleMode(r.mode),
      if (k.timed) _hm(r.sendAtMinutes),
      if (k.timed) '${r.days.length} أيام',
      if (k.type == 'debtReminder') 'كل ${r.dedupeHours ~/ 24} يوم، من ${r.minDebt.toStringAsFixed(0)} د.ع',
    ];
    return Card(
      margin: const EdgeInsets.only(bottom: 6),
      child: ListTile(
        title: Text(k.label, style: const TextStyle(fontWeight: FontWeight.w700)),
        subtitle: Text('${k.hint}\n${r.enabled ? parts.join(' • ') : 'متوقفة'}'),
        isThreeLine: true,
        trailing: Switch(value: r.enabled, onChanged: (v) => m.setRule(r.copyWith(enabled: v))),
        onTap: () => showModalBottomSheet(
          context: context,
          isScrollControlled: true,
          showDragHandle: true,
          builder: (_) => _RuleEditor(m, k, r),
        ),
      ),
    );
  }
}

class _RuleEditor extends StatefulWidget {
  final MilanoConnect m;
  final EventKind k;
  final RuleConfig r;
  const _RuleEditor(this.m, this.k, this.r);
  @override
  State<_RuleEditor> createState() => _RuleEditorState();
}

class _RuleEditorState extends State<_RuleEditor> {
  late RuleConfig r = widget.r;
  late final _minDebt = TextEditingController(text: widget.r.minDebt.toStringAsFixed(0));

  @override
  void dispose() {
    _minDebt.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final k = widget.k;
    final cs = Theme.of(context).colorScheme;
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(16, 0, 16, 16 + MediaQuery.of(context).viewInsets.bottom),
        child: SingleChildScrollView(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(k.label, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
            Text(k.hint, style: TextStyle(color: cs.onSurfaceVariant)),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('القاعدة مفعّلة'),
              value: r.enabled,
              onChanged: (v) => setState(() => r = r.copyWith(enabled: v)),
            ),
            const Text('طريقة الإرسال', style: TextStyle(fontWeight: FontWeight.w700)),
            const SizedBox(height: 6),
            SegmentedButton<RuleMode>(
              segments: const [
                ButtonSegment(value: RuleMode.review, label: Text('مراجعة')),
                ButtonSegment(value: RuleMode.auto, label: Text('تلقائي')),
                ButtonSegment(value: RuleMode.off, label: Text('متوقفة')),
              ],
              selected: {r.mode},
              onSelectionChanged: (v) => setState(() => r = r.copyWith(mode: v.first)),
            ),
            if (k.timed) ...[
              const SizedBox(height: 12),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.schedule_rounded),
                title: const Text('وقت الإرسال (بغداد)'),
                trailing: Text(
                    '${(r.sendAtMinutes ~/ 60).toString().padLeft(2, '0')}:${(r.sendAtMinutes % 60).toString().padLeft(2, '0')}'),
                onTap: () async {
                  final t = await showTimePicker(
                      context: context,
                      initialTime: TimeOfDay(hour: r.sendAtMinutes ~/ 60, minute: r.sendAtMinutes % 60));
                  if (t != null) setState(() => r = r.copyWith(sendAtMinutes: t.hour * 60 + t.minute));
                },
              ),
              const Text('أيام الإرسال', style: TextStyle(fontWeight: FontWeight.w700)),
              Wrap(spacing: 6, children: [
                for (final e in MilanoUi.weekdays.entries)
                  FilterChip(
                    label: Text(e.value),
                    selected: r.days.contains(e.key),
                    onSelected: (on) {
                      final d = {...r.days};
                      on ? d.add(e.key) : d.remove(e.key);
                      if (d.isNotEmpty) setState(() => r = r.copyWith(days: d));
                    },
                  ),
              ]),
            ],
            if (k.type == 'debtReminder') ...[
              const SizedBox(height: 12),
              DropdownButtonFormField<int>(
                value: [24, 48, 72, 168, 336].contains(r.dedupeHours) ? r.dedupeHours : 168,
                decoration: const InputDecoration(labelText: 'ما يتكرر التذكير قبل'),
                items: const [
                  DropdownMenuItem(value: 24, child: Text('يوم')),
                  DropdownMenuItem(value: 48, child: Text('يومين')),
                  DropdownMenuItem(value: 72, child: Text('3 أيام')),
                  DropdownMenuItem(value: 168, child: Text('أسبوع')),
                  DropdownMenuItem(value: 336, child: Text('أسبوعين')),
                ],
                onChanged: (v) => setState(() => r = r.copyWith(dedupeHours: v)),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _minDebt,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'أقل مبلغ يستاهل تذكير (د.ع)'),
                onChanged: (v) => r = r.copyWith(minDebt: double.tryParse(v.trim()) ?? r.minDebt),
              ),
            ],
            const SizedBox(height: 12),
            DropdownButtonFormField<int>(
              value: [60, 180, 360, 720, 1440].contains(r.maxDataAgeMinutes) ? r.maxDataAgeMinutes : 720,
              decoration: const InputDecoration(labelText: 'أقصى عمر لبيانات المشترك قبل الإرسال'),
              items: const [
                DropdownMenuItem(value: 60, child: Text('ساعة')),
                DropdownMenuItem(value: 180, child: Text('3 ساعات')),
                DropdownMenuItem(value: 360, child: Text('6 ساعات')),
                DropdownMenuItem(value: 720, child: Text('12 ساعة')),
                DropdownMenuItem(value: 1440, child: Text('يوم')),
              ],
              onChanged: (v) => setState(() => r = r.copyWith(maxDataAgeMinutes: v)),
            ),
            const SizedBox(height: 6),
            Text(
              financialEventTypes.contains(k.type)
                  ? 'رسالة مالية: تحتاج هوية مؤكدة والسيرفر يتحقق من البيانات قبل الإرسال، وما ينفع تتجاوز التحقق.'
                  : 'السيرفر يتحقق من حداثة البيانات قبل الإرسال.',
              style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
            ),
            const SizedBox(height: 14),
            FilledButton(
              onPressed: () {
                widget.m.setRule(r);
                Navigator.pop(context);
              },
              child: const Text('حفظ القاعدة'),
            ),
          ]),
        ),
      ),
    );
  }
}

// ───────────────────────── القوالب ─────────────────────────
class _TemplatesTab extends StatelessWidget {
  final MilanoConnect m;
  const _TemplatesTab(this.m);
  @override
  Widget build(BuildContext context) {
    final sc = SemanticColors.of(context);
    final cs = Theme.of(context).colorScheme;
    return ListView(padding: const EdgeInsets.fromLTRB(12, 8, 12, 24), children: [
      Text(
        'قوالبك القديمة محفوظة كما هي وتبقى الافتراضية. أي تعديل هنا ينحفظ كنسخة جديدة وتكدر ترجع للافتراضي بأي وقت.',
        style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
      ),
      const SizedBox(height: 8),
      for (final k in MilanoCatalog.kinds)
        Builder(builder: (context) {
          final active = m.activeVariant(k.type);
          final name = active == 'default'
              ? 'الافتراضي'
              : m.variantsOf(k.type).where((v) => v.id == active).map((v) => v.name).firstOrNull ??
                  'الافتراضي';
          final chk = TemplateEngine.check(m.templateText(k.type));
          final bad = chk.unknownVars.isNotEmpty || chk.issues.isNotEmpty;
          return Card(
            margin: const EdgeInsets.only(bottom: 6),
            child: ListTile(
              title: Text(k.label, style: const TextStyle(fontWeight: FontWeight.w700)),
              subtitle: Text('${k.group} • $name${m.variantsOf(k.type).isEmpty ? '' : ' • ${m.variantsOf(k.type).length + 1} نسخ'}'),
              trailing: Icon(bad ? Icons.error_outline_rounded : Icons.chevron_left_rounded,
                  color: bad ? sc.bad : null),
              onTap: () => Navigator.of(context).push(MaterialPageRoute(
                  builder: (_) => TemplateEditorScreen(m: m, type: k.type))),
            ),
          );
        }),
    ]);
  }
}

// ───────────────────────── الربط ─────────────────────────
class _ConnectionTab extends StatefulWidget {
  final MilanoConnect m;
  const _ConnectionTab(this.m);
  @override
  State<_ConnectionTab> createState() => _ConnectionTabState();
}

class _ConnectionTabState extends State<_ConnectionTab> {
  late final _url = TextEditingController(text: widget.m.store.serverUrl);
  final _token = TextEditingController();
  bool _hide = true, _testing = false;
  ({bool ok, String text})? _result;

  @override
  void dispose() {
    _url.dispose();
    _token.dispose();
    super.dispose();
  }

  Future<void> _test() async {
    setState(() {
      _testing = true;
      _result = null;
    });
    final r = await widget.m.testConnection(_url.text, _token.text);
    if (mounted) {
      setState(() {
        _testing = false;
        _result = r;
      });
    }
  }

  Future<void> _save() async {
    final r = await widget.m.testConnection(_url.text, _token.text);
    if (!r.ok) {
      setState(() => _result = r);
      return;
    }
    await widget.m.saveConnection(_url.text, _token.text);
    _token.clear();
    if (mounted) setState(() => _result = (ok: true, text: 'انحفظ الربط. ${r.text}'));
    await widget.m.refresh();
  }

  @override
  Widget build(BuildContext context) {
    final m = widget.m;
    final sc = SemanticColors.of(context);
    final cs = Theme.of(context).colorScheme;
    return ListView(padding: const EdgeInsets.fromLTRB(14, 10, 14, 24), children: [
      TextField(
        controller: _url,
        keyboardType: TextInputType.url,
        textDirection: TextDirection.ltr,
        autocorrect: false,
        decoration: const InputDecoration(
          labelText: 'عنوان السيرفر',
          hintText: 'https://milano-pc.tail1234.ts.net:8443',
          border: OutlineInputBorder(),
        ),
      ),
      const SizedBox(height: 10),
      TextField(
        controller: _token,
        obscureText: _hide,
        autocorrect: false,
        enableSuggestions: false,
        textDirection: TextDirection.ltr,
        decoration: InputDecoration(
          labelText: 'مفتاح الربط',
          hintText: m.hasToken ? 'محفوظ — اتركه فارغ حتى يبقى نفسه' : 'انسخه من برنامج الويندوز',
          border: const OutlineInputBorder(),
          suffixIcon: IconButton(
            icon: Icon(_hide ? Icons.visibility_outlined : Icons.visibility_off_outlined),
            onPressed: () => setState(() => _hide = !_hide),
          ),
        ),
      ),
      const SizedBox(height: 12),
      Row(children: [
        Expanded(
          child: OutlinedButton.icon(
            onPressed: _testing ? null : _test,
            icon: _testing
                ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.network_check_rounded),
            label: const Text('اختبار الاتصال'),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: FilledButton.icon(
            onPressed: _testing ? null : _save,
            icon: const Icon(Icons.save_outlined),
            label: const Text('حفظ'),
          ),
        ),
      ]),
      if (_result != null)
        Padding(
          padding: const EdgeInsets.only(top: 10),
          child: MilanoPill(_result!.text, _result!.ok ? sc.ok : sc.bad),
        ),
      if (m.hasToken)
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton.icon(
            onPressed: () async {
              final ok = await showDialog<bool>(
                context: context,
                builder: (c) => AlertDialog(
                  title: const Text('مسح مفتاح الربط؟'),
                  content: const Text('التطبيق يتوقف عن الاتصال بالسيرفر لحد ما تدخل مفتاح جديد. ما ينحذف أي شي ثاني.'),
                  actions: [
                    TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('لا')),
                    FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('امسح')),
                  ],
                ),
              );
              if (ok == true) await m.forgetToken();
            },
            icon: Icon(Icons.key_off_outlined, color: sc.bad),
            label: Text('مسح المفتاح', style: TextStyle(color: sc.bad)),
          ),
        ),
      const SizedBox(height: 14),
      MilanoCard(
        title: 'ملاحظات الأمان',
        icon: Icons.verified_user_outlined,
        children: [
          for (final t in const [
            'المفتاح ينحفظ بسلسلة مفاتيح الآيفون (Keychain) فقط، وما ينكتب بأي سجل.',
            'العنوان لازم يكون HTTPS. الـ http مسموح بس لعنوان شبكة محلية (مثل 192.168.x.x).',
            'عن طريق Tailscale استخدم عنوان HTTPS الخاص بالجهاز (ts.net).',
            'ربط واتساب ويب غير رسمي وممكن الحساب يتقيد أو ينحظر.',
          ])
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text('• $t', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
            ),
        ],
      ),
    ]);
  }
}
