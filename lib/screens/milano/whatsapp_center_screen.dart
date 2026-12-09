import '../settings_screen.dart';
import '../../core/i18n.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import '../../services/messaging/gateway_client.dart' show PairingLink;

import '../../widgets/smart_amount_field.dart';
import '../../core/semantic_colors.dart';
import '../../models/subscriber.dart';
import '../../services/app_state.dart';
import '../../services/message_templates.dart';
import '../../services/messaging/gateway_models.dart';
import '../../services/messaging/hold_reasons.dart';
import '../../services/messaging/milano_catalog.dart';
import '../../services/messaging/milano_connect.dart';
import '../../services/messaging/milano_store.dart';
import '../../services/messaging/payment_methods.dart';
import '../../services/messaging/rules_engine.dart';
import '../../services/messaging/template_engine.dart';
import '../subscriber_detail_screen.dart';
import 'consent_bulk_screen.dart';
import 'milano_ui.dart';
import 'template_editor_screen.dart';

/// تبويبات المركز (الترتيب مهم للتنقل من البطاقات).
class CenterTab {
  static const status = 0, queue = 1, log = 2, rules = 3, templates = 4, office = 5, servers = 6;
}

/// مركز الواتساب الذكي — لوحة MILANO Connect.
Future<void> _syncCenter(MilanoConnect m, {bool full = false}) => m.syncNow(
  full: full,
  refreshSource: identical(m, MilanoConnect.i) && AppState.i.partnerId != null
    ? () async {
        final state = AppState.i;
        final before = state.lastRefreshAt;
        await state.refresh();
        if (state.lastRefreshAt == before || state.error != null) {
          throw StateError(state.error ?? 'لم يصل تحديث جديد من بوابة المشتركين');
        }
      }
    : null,
);

class WhatsAppCenterScreen extends StatefulWidget {
  /// للاختبارات فقط: متحكم بديل (خادم وهمي وتخزين بالذاكرة).
  final MilanoConnect? controller;
  final int initialTab;
  const WhatsAppCenterScreen({super.key, this.controller, this.initialTab = 0});

  @override
  State<WhatsAppCenterScreen> createState() => _WhatsAppCenterScreenState();
}

class _WhatsAppCenterScreenState extends State<WhatsAppCenterScreen> {
  final queueFilterRequest = ValueNotifier<String?>(null);
  late final MilanoConnect m = widget.controller ?? MilanoConnect.i;

  @override
  void initState() {
    super.initState();
    m.init().then((_) {
      if (!mounted) return;
      if (widget.controller == null) m.attachToApp();
      m.refresh();
    });
    m.startPolling();
  }

  @override
  void dispose() {
    m.stopPolling();
    queueFilterRequest.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 7,
      initialIndex: widget.initialTab,
      child: Scaffold(
        appBar: AppBar(
          title: Text(Tr.t('مركز الواتساب الذكي')),
          actions: [
            IconButton(
              tooltip: Tr.t('إعدادات الرسائل والتنبيهات'),
              icon: const Icon(Icons.settings_outlined),
              onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
                builder: (_) => Scaffold(
                  appBar: AppBar(title: Text(Tr.t('إعدادات الرسائل والتنبيهات'))),
                  body: SettingsScreen(messagingOnly: true, onLocalLogout: () {}),
                ),
              )),
            ),
            IconButton(
              tooltip: Tr.t('الموافقات'),
              icon: const Icon(Icons.how_to_reg_outlined),
              onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => ConsentBulkScreen(m: m))),
            ),
            ListenableBuilder(
              listenable: m,
              builder: (_, __) => (m.busy || m.synchronizing)
                  ? const Padding(
                      padding: EdgeInsets.all(16),
                      child: SizedBox(
                          width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)))
                  : IconButton(
                      tooltip: Tr.t('تحديث'),
                      icon: const Icon(Icons.refresh_rounded),
                      onPressed: () => _syncCenter(m)),
            ),
          ],
          bottom: const TabBar(isScrollable: true, tabAlignment: TabAlignment.start, tabs: [
            Tab(text: 'الحالة'),
            Tab(text: 'الطابور'),
            Tab(text: 'السجل'),
            Tab(text: 'القواعد'),
            Tab(text: 'القوالب'),
            Tab(text: 'المكتب'),
            Tab(text: 'الربط'),
          ]),
        ),
        body: ListenableBuilder(
          listenable: m,
          builder: (context, _) {
            if (!m.ready) return const Center(child: CircularProgressIndicator());
            return SafeArea(
              top: false,
              child: Column(children: [
                _EmergencyBar(m),
                Expanded(
                  child: TabBarView(children: [
                    _StatusTab(m, queueFilterRequest),
                    _QueueTab(m, queueFilterRequest),
                    _LogTab(m),
                    _RulesTab(m),
                    _TemplatesTab(m),
                    const _OfficeTab(),
                    _ServersTab(m),
                  ]),
                ),
              ]),
            );
          },
        ),
      ),
    );
  }
}

void _go(BuildContext context, int tab) {
  DefaultTabController.maybeOf(context)?.animateTo(tab);
}

void _toast(BuildContext context, String t) =>
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t)));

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
            : Tr.p('الإرسال يرجع حسب وضع الإرسال الحالي ({0}). تأكد إن سبب الإيقاف انحل.', [MilanoUi.mode(m.mode)])),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: Text(Tr.t('لا'))),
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
    if (err != null && context.mounted) _toast(context, err);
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
            child: Text(Tr.p('الإيقاف الطارئ مفعّل {0} — ماكو أي إرسال', [MilanoUi.ago(m.store.emergencyAt, m.now())]),
                style: TextStyle(color: bad, fontWeight: FontWeight.w800)),
          ),
          FilledButton(onPressed: () => _toggle(context), child: Text(Tr.t('رفع الإيقاف'))),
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
          label: Text(Tr.t('إيقاف طارئ لكل الإرسال'),
              style: TextStyle(fontWeight: FontWeight.w800)),
        ),
      ),
    );
  }
}

// ───────────────────────── الحالة ─────────────────────────
class _StatusTab extends StatelessWidget {
  final MilanoConnect m;
  final ValueNotifier<String?> queueFilterRequest;
  const _StatusTab(this.m, this.queueFilterRequest);

  Future<void> _mode(BuildContext context, SendMode v) async {
    if (v == SendMode.auto) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text(Tr.t('تفعيل الإرسال التلقائي؟')),
          content: const Text(
              'ينرسل تلقائياً فقط:\n• القواعد المفعّلة بوضع «تلقائي»\n• للمشتركين الموافقين على نفس نوع الرسالة\n'
              '• بعد تحقق السيرفر من حداثة البيانات\n• خارج ساعات الهدوء\n\n'
              'الموافقة غير المحددة تبقى للمراجعة والإرسال اليدوي، والرافض ما ينرسل له شي.\n'
              'ربط واتساب ويب غير رسمي وممكن الحساب يتقيد أو ينحظر.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: Text(Tr.t('لا'))),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(Tr.t('فعّل'))),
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
                    : m.unsupported != null
                        ? 'قدرات ناقصة'
                        : 'متصل';
    final serverTone = online && m.unsupported == null
        ? sc.ok
        : (m.configured ? sc.bad : cs.onSurfaceVariant);
    final waText = switch (s?.whatsapp) {
      WaSessionState.connected => ('متصل', sc.ok),
      WaSessionState.qrRequired => ('يحتاج مسح QR من برنامج الويندوز', sc.warn),
      WaSessionState.disconnected => ('مفصول', sc.bad),
      WaSessionState.restricted => ('مقيّد من واتساب', sc.bad),
      _ => ('غير معروف', cs.onSurfaceVariant),
    };
    final review = m.review.length;
    final manual = m.review.where((c) => c.manualOnly).length;
    final subs = m.knownSubscribers;
    var granted = 0, denied = 0;
    for (final f in subs) {
      final st = m.consentOf(f.id).status;
      if (st == 'granted') granted++;
      if (st == 'denied') denied++;
    }
    final held = m.serverMessages.where((x) => x.status == MessageStatus.held).length;
    final stale = m.serverMessages
        .where((x) =>
            x.status == MessageStatus.held &&
            const {'stale_data', 'stale_portal_data', 'subscriber_changed'}.contains(x.holdReason))
        .length;
    return RefreshIndicator(
      onRefresh: () => m.refresh(),
      child: ListView(padding: const EdgeInsets.fromLTRB(14, 8, 14, 24), children: [
        MilanoCard(
          title: Tr.t('برنامج MILANO Connect Gateway'),
          icon: Icons.dns_outlined,
          tone: serverTone,
          onTap: () => _go(context, CenterTab.servers),
          trailing: MilanoPill(serverText, serverTone),
          children: [
            MilanoRow('السيرفر الرئيسي', m.store.primary?.name ?? '—'),
            if (s != null) MilanoRow('الإصدار', '${s.serverName} ${s.serverVersion}'),
            MilanoRow('آخر فحص', MilanoUi.ago(m.statusAt, now)),
            if (s?.paused == true)
              MilanoRow('الإرسال بالسيرفر', Tr.p('موقوف{0}', [s?.pauseReason == null ? '' : ' (${s!.pauseReason})']),
                  color: sc.warn),
            if (m.unsupported != null) MilanoRow('ما يكدر يرسل', m.unsupported!, color: sc.bad),
            if (err != null && m.configured) MilanoRow('آخر خطأ', err.message, color: sc.bad),
          ],
        ),
        MilanoCard(
          title: Tr.t('حساب واتساب'),
          icon: Icons.chat_outlined,
          tone: waText.$2,
          onTap: () => _go(context, CenterTab.servers),
          trailing: MilanoPill(waText.$1, waText.$2),
          children: [
            Text(
              'الجلسة محفوظة ببرنامج الويندوز فقط (مو بالآيفون). إذا انتهت أو انقيد الحساب الإرسال يوقف. '
              'الربط عن طريق واتساب ويب غير رسمي وممكن الحساب يتقيد أو ينحظر.',
              style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
            ),
          ],
        ),
        MilanoCard(
          title: Tr.t('المزامنة والبيانات'),
          icon: Icons.sync_rounded,
          tone: m.needsSourceRefresh || m.rejectedOps.isNotEmpty ? sc.warn : sc.info,
          onTap: () => _syncSheet(context),
          children: [
            MilanoRow('آخر تحديث لبيانات المشتركين', MilanoUi.ago(AppState.i.lastRefreshAt?.toUtc(), now)),
            MilanoRow('آخر مزامنة مؤكدة', MilanoUi.ago(m.store.lastConfirmedSyncAt ?? s?.lastSyncAt, now)),
            TextButton.icon(
              onPressed: m.synchronizing || m.busy ? null : () => _syncCenter(m),
              icon: Icon(Icons.sync), label: Text(Tr.t('مزامنة الآن'))),
            if (m.synchronizing) LinearProgressIndicator(),
            MilanoRow('المشتركون المقبولون في آخر دورة', '${m.syncedSubscribers}'),
            if (m.syncConflicts > 0) MilanoRow('تعارضات المزامنة', '${m.syncConflicts}'),
            if (m.sourceSyncError != null) Text(m.sourceSyncError!),
            if (m.lastError != null) Text(m.lastError!.message),
            MilanoRow('عمليات تنتظر الإرسال', '${m.pendingOps}'),
            if (m.rejectedOps.isNotEmpty)
              MilanoRow('عمليات مرفوضة تحتاج مراجعة', '${m.rejectedOps.length}', color: sc.warn),
            if (m.needsSourceRefresh)
              Text(Tr.t('أكو تعارض: نسخة السيرفر أحدث أو مساوية. حدّث البيانات من البوابة قبل أي إرسال.'),
                  style: TextStyle(color: sc.warn, fontSize: 12.5)),
          ],
        ),
        MilanoCard(
          title: Tr.t('وضع الإرسال'),
          icon: Icons.tune_rounded,
          children: [
            SegmentedButton<SendMode>(
              showSelectedIcon: false,
              segments: [
                ButtonSegment(value: SendMode.off, label: Text(Tr.t('متوقف'))),
                ButtonSegment(value: SendMode.manual, label: Text(Tr.t('يدوي'))),
                ButtonSegment(value: SendMode.auto, label: Text(Tr.t('تلقائي'))),
                ButtonSegment(value: SendMode.dryRun, label: Text(Tr.t('تجربة'))),
              ],
              selected: {m.mode},
              onSelectionChanged: (v) => _mode(context, v.first),
            ),
            const SizedBox(height: 8),
            Text(
              switch (m.mode) {
                SendMode.off => 'ما تنبني أي رسالة. الإلغاء والمزامنة يستمرون.',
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
        Row(children: [
          Expanded(
              child: _StatTile('تنتظر مراجعتك', '$review', sc.info,
                  () { queueFilterRequest.value = 'review'; _go(context, CenterTab.queue); })),
          const SizedBox(width: 8),
          Expanded(
              child: _StatTile('يدوية فقط', '$manual', manual > 0 ? sc.warn : sc.info,
                  () { queueFilterRequest.value = 'attention'; _go(context, CenterTab.queue); })),
        ]),
        const SizedBox(height: 8),
        Row(children: [
          Expanded(
              child: _StatTile('محجوزة', '$held', held > 0 ? sc.warn : sc.info,
                  () { queueFilterRequest.value = 'held'; _go(context, CenterTab.queue); })),
          const SizedBox(width: 8),
          Expanded(
              child: _StatTile('موقوفة لبيانات قديمة', '$stale', stale > 0 ? sc.warn : sc.info,
                  () { queueFilterRequest.value = 'held'; _go(context, CenterTab.queue); })),
        ]),
        const SizedBox(height: 8),
        if (s != null)
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (final e in s.counts.entries.where((e) => e.value > 0))
              ActionChip(
                label: Text('${MilanoUi.status(e.key)}: ${e.value}'),
                labelStyle: TextStyle(color: MilanoUi.statusColor(context, e.key)),
                onPressed: () { queueFilterRequest.value = e.key.name; _go(context, CenterTab.queue); },
              ),
          ]),
        const SizedBox(height: 10),
        MilanoCard(
          title: Tr.t('موافقات المشتركين'),
          icon: Icons.how_to_reg_outlined,
          onTap: () => Navigator.of(context)
              .push(MaterialPageRoute(builder: (_) => ConsentBulkScreen(m: m))),
          trailing: const Icon(Icons.chevron_left_rounded),
          children: [
            MilanoRow('كل المشتركين (يدخلون تلقائياً)', '${subs.length}'),
            MilanoRow('موافق', '$granted', color: sc.ok),
            MilanoRow('غير محددة (يدوي فقط)', '${subs.length - granted - denied}', color: sc.warn),
            MilanoRow('رافض', '$denied', color: denied > 0 ? sc.bad : null),
            MilanoRow('مستبعدة بآخر تقييم', '${m.skipped.length}'),
            MilanoRow('آخر تقييم للقواعد', MilanoUi.ago(m.lastEvaluationAt, now)),
          ],
        ),
      ]),
    );
  }

  void _syncSheet(BuildContext context) {
    final sc = SemanticColors.of(context);
    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (c) => SafeArea(
        child: ListenableBuilder(
          listenable: m,
          builder: (c, _) => ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            children: [
              Text(Tr.t('تفاصيل المزامنة'), style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
              MilanoRow('آخر مزامنة كاملة', MilanoUi.time(m.store.lastFullSyncAt)),
              MilanoRow('آخر إرسال للسيرفر', MilanoUi.time(m.store.lastFlushAt)),
              MilanoRow('مصدر بيانات السيرفر', MilanoUi.time(m.status?.dataSourceUpdatedAt)),
              MilanoRow('عمليات بالصندوق', '${m.pendingOps}'),
              for (final o in m.rejectedOps)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.report_outlined, color: sc.warn),
                  title: Text(switch (o['kind']) {
                    'enqueue' => 'إرسال رسالة مرفوض',
                    'cancel' => 'طلب إلغاء مرفوض',
                    'sync' => 'مزامنة مرفوضة',
                    _ => '${o['kind']}',
                  }),
                  subtitle: Text('${o['error'] ?? ''}'),
                  trailing: TextButton(
                      onPressed: () => m.dropRejected('${o['id']}'), child: Text(Tr.t('شيلها'))),
                ),
              const SizedBox(height: 8),
              FilledButton.icon(
                onPressed: m.synchronizing || m.busy ? null : () => _syncCenter(m),
                icon: const Icon(Icons.cloud_download_outlined),
                label: Text(Tr.t('مزامنة الآن')),
              ),
              OutlinedButton(
                onPressed: m.synchronizing || m.busy ? null : () => _syncCenter(m, full: true),
                child: Text(Tr.t('مزامنة كاملة')),
              ),
              const SizedBox(height: 6),
              OutlinedButton.icon(
                onPressed: () => m.reconnect(),
                icon: const Icon(Icons.link_rounded),
                label: Text(Tr.t('إعادة الربط')),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _StatTile extends StatelessWidget {
  final String label, value;
  final Color tone;
  final VoidCallback onTap;
  const _StatTile(this.label, this.value, this.tone, this.onTap);
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Material(
      color: cs.surfaceContainerLow,
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: cs.outlineVariant.withOpacity(.7))),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(value, style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: tone)),
            Text(label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
          ]),
        ),
      ),
    );
  }
}

// ───────────────────────── الطابور ─────────────────────────
class _QueueTab extends StatefulWidget {
  final MilanoConnect m;
  final ValueNotifier<String?> queueFilterRequest;
  const _QueueTab(this.m, this.queueFilterRequest);
  @override
  State<_QueueTab> createState() => _QueueTabState();
}

class _QueueTabState extends State<_QueueTab> with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  ValueNotifier<String?> get queueFilterRequest => widget.queueFilterRequest;
  /// upcoming | attention | review | sent | all | <اسم حالة>
  String f = 'upcoming';
  String type = '';
  int days = 0; // 0 = الكل، 1 = اليوم، 7 = أسبوع
  final _search = TextEditingController();
  MilanoConnect get m => widget.m;

  @override
  void initState() {
    super.initState();
    f = queueFilterRequest.value ?? f;
    queueFilterRequest.addListener(_take);
  }

  void _take() {
    final v = queueFilterRequest.value;
    if (v != null) {
      queueFilterRequest.value = null;
      if (mounted) setState(() => f = v);
    }
  }

  @override
  void dispose() {
    queueFilterRequest.removeListener(_take);
    _search.dispose();
    super.dispose();
  }

  bool _match(QueueItem q) {
    final ok = switch (f) {
      'upcoming' => q.status == MessageStatus.scheduled ||
          q.status == MessageStatus.queued ||
          q.status == MessageStatus.sending,
      'attention' => q.needsAttention,
      'review' => q.local?.needsReview == true || q.manualOnly,
      'sent' => q.status.done,
      'all' => true,
      _ => q.local == null && q.status.name == f,
    };
    if (!ok) return false;
    if (type.isNotEmpty && q.eventType != type) return false;
    final s = _search.text.trim();
    if (s.isNotEmpty && !q.name.contains(s) && !q.subscriberId.contains(s)) return false;
    if (days > 0) {
      final at = q.at;
      if (at == null) return false;
      final d = Baghdad.daysBetween(m.now(), at).abs();
      if (d >= days) return false;
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final queue = m.queue;
    final items = queue.where(_match).toList();
    final next = queue.where((q) => q.at?.isAfter(m.now()) == true &&
        q.status == MessageStatus.scheduled).firstOrNull;
    final skips = <String, int>{};
    for (final s in m.skipped) {
      skips[s.reason] = (skips[s.reason] ?? 0) + 1;
    }
    final showSkips = f == 'attention' || items.isEmpty;
    const filters = <(String, String)>[
      ('upcoming', 'القادمة'),
      ('attention', 'تحتاج انتباه'),
      ('review', 'المراجعة'),
      ('held', 'محجوزة'),
      ('failed', 'فاشلة'),
      ('sent', 'المرسلة'),
      ('unknown', 'مجهولة'),
      ('simulated', 'محاكاة'),
      ('cancelled', 'ملغاة'),
      ('all', 'الكل'),
    ];
    return Column(children: [
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
          TextButton.icon(
            onPressed: m.busy || m.synchronizing ? null : () => _syncCenter(m),
            icon: const Icon(Icons.refresh),
            label: Text(Tr.t('فحص القواعد وتحديث الطابور')),
          ),
          Text(Tr.p('مؤهلون {0} · مستبعدون {1} · للمراجعة {2}', [m.eligibleSubscribers, m.excludedSubscribers, m.review.where((c) => c.needsReview || c.manualOnly).length])),
          if (next != null)
            Text(Tr.p('القادمة · {0} · {1} · {2} بغداد', [next.name, MilanoCatalog.label(next.eventType), Baghdad.local(next.at!).toIso8601String().substring(0, 16).replaceFirst('T', ' ')])),
        ]),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
        child: TextField(
          controller: _search,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            isDense: true,
            prefixIcon: Icon(Icons.search_rounded),
            hintText: Tr.t('ابحث باسم المشترك'),
            border: OutlineInputBorder(),
          ),
        ),
      ),
      SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 2),
        child: Row(children: [
          for (final (v, t) in filters)
            Padding(
              padding: const EdgeInsetsDirectional.only(end: 6),
              child: ChoiceChip(
                  label: Text(t), selected: f == v, onSelected: (_) => setState(() => f = v)),
            ),
        ]),
      ),
      Padding(
        padding: EdgeInsets.fromLTRB(12, 2, 12, 0),
        child: Row(children: [
          Expanded(
            child: DropdownButton<String>(
              isExpanded: true,
              value: type,
              items: [
                DropdownMenuItem(value: '', child: Text(Tr.t('كل الأنواع'))),
                for (final k in MilanoCatalog.kinds)
                  DropdownMenuItem(value: k.type, child: Text(k.label)),
              ],
              onChanged: (v) => setState(() => type = v ?? ''),
            ),
          ),
          SizedBox(width: 8),
          DropdownButton<int>(
            value: days,
            items: [
              DropdownMenuItem(value: 0, child: Text(Tr.t('كل التواريخ'))),
              DropdownMenuItem(value: 1, child: Text(Tr.t('اليوم'))),
              DropdownMenuItem(value: 7, child: Text(Tr.t('أسبوع'))),
            ],
            onChanged: (v) => setState(() => days = v ?? 0),
          ),
        ]),
      ),
      Expanded(
        child: RefreshIndicator(
          onRefresh: () => m.refresh(),
          child: ListView.builder(
            key: const PageStorageKey<String>('milano-message-queue'),
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(12, 6, 12, 24),
            itemCount: items.length + 1 + (showSkips ? skips.length : 0),
            itemBuilder: (context, i) {
              if (i == 0) {
                return items.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.all(16),
                        child: Text(m.busy
                            ? 'جارٍ تحديث الطابور…'
                            : m.lastError != null
                              ? 'تعذّر تحديث الطابور. اسحب لإعادة المحاولة.'
                              : m.mode == SendMode.off
                            ? 'وضع الإرسال متوقف.'
                            : m.evaluatedSubscribers == 0
                              ? 'لم تتوفر بيانات مشتركين للفحص.'
                              : Tr.p('لا توجد رسائل مطابقة للعرض من بين {0} مشترك. راجع أيام القواعد والفلاتر وأسباب الاستبعاد.', [m.evaluatedSubscribers])),
                      )
                    : const SizedBox.shrink();
              }
              final k = i - 1;
              if (k < items.length) return QueueTile(m, items[k]);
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
      await _syncCenter(m);
    case HoldFix.editTemplate:
      DefaultTabController.maybeOf(context)?.animateTo(CenterTab.templates);
    case HoldFix.reviewSchedule:
      DefaultTabController.maybeOf(context)?.animateTo(CenterTab.rules);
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
    _toast(context, 'المشترك مو موجود بالبيانات الحالية');
    return;
  }
  Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => SubscriberDetailScreen(sub: Subscriber.fromPortal(row.first))));
}

/// بعد فتح واتساب يدوياً: نسأل إذا انرسلت فعلاً (فتح واتساب مو دليل إرسال).
Future<void> askManualSent(BuildContext context, MilanoConnect m, String subId, String type) async {
  final yes = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(Tr.t('انرسلت الرسالة فعلاً؟')),
      content: Text(Tr.t('نسجّلها بسجل التواصل (و«آخر تذكير» إذا كانت تذكير) بس بعد تأكيدك.')),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: Text(Tr.t('لا، ما انرسلت'))),
        FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(Tr.t('إي، انرسلت'))),
      ],
    ),
  );
  if (yes == true) await m.confirmManualSent(subId, type);
}

class QueueTile extends StatelessWidget {
  final MilanoConnect m;
  final QueueItem q;
  const QueueTile(this.m, this.q, {super.key});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final sc = SemanticColors.of(context);
    final local = q.local;
    final color = local != null
        ? (q.manualOnly ? sc.warn : sc.info)
        : MilanoUi.statusColor(context, q.status);
    final label = q.preview
        ? 'موعد متوقع · يُعاد التحقق قبل الإرسال'
        : local == null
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
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
              ),
            ),
            MilanoPill(label, color),
          ]),
          const SizedBox(height: 3),
          Text('${MilanoCatalog.label(q.eventType)} • ${MilanoUi.time(q.at)}',
              style: TextStyle(color: cs.onSurfaceVariant, fontSize: 12.5)),
          if (srv != null && srv.status == MessageStatus.queued)
            Text(Tr.t('السيرفر استلمها بس، هذا مو دليل إرسال.'),
                style: TextStyle(color: cs.onSurfaceVariant, fontSize: 11.5)),
          if (srv != null && srv.status == MessageStatus.unknown)
            Text(Tr.t('حالتها مجهولة (يمكن انقطع البرنامج أثناء الإرسال) — ما تنعاد تلقائياً.'),
                style: TextStyle(color: sc.warn, fontSize: 11.5)),
          if (hold != null) ...[
            const SizedBox(height: 6),
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                  color: sc.warn.withOpacity(.08), borderRadius: BorderRadius.circular(10)),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Text(Tr.p('ليش متوقفة: {0}', [hold.title]),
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
              child: Text(Tr.p('السبب: {0}', [q.error]), style: TextStyle(color: sc.bad, fontSize: 12.5)),
            ),
          Wrap(spacing: 4, alignment: WrapAlignment.end, children: [
            if (local != null) ...[
              TextButton.icon(
                onPressed: () => _preview(context, local.message.text),
                icon: const Icon(Icons.visibility_outlined, size: 18),
                label: Text(Tr.t('النص')),
              ),
              TextButton.icon(
                onPressed: () async {
                  final ok = await m.sendManually(local);
                  if (!context.mounted) return;
                  if (!ok) {
                    _toast(context, 'ما نجح فتح واتساب أو الرقم غير صالح');
                  } else {
                    await askManualSent(context, m, local.message.subscriberId, local.message.eventType);
                  }
                },
                icon: const Icon(Icons.open_in_new_rounded, size: 18),
                label: Text(Tr.t('افتح واتساب')),
              ),
              if (!q.manualOnly && m.configured && !m.emergency)
                TextButton.icon(
                  onPressed: () async {
                    final e = await m.approve(local);
                    if (e != null && context.mounted) _toast(context, e);
                  },
                  icon: const Icon(Icons.send_rounded, size: 18),
                  label: Text(local.message.dryRun ? 'جرّبها' : 'أرسل عبر السيرفر'),
                ),
              TextButton(onPressed: () => m.dismiss(local), child: Text(Tr.t('تجاهل'))),
            ],
            if (srv != null && srv.status.cancellable && m.supports('cancel'))
              TextButton.icon(
                onPressed: () async {
                  final e = await m.cancelServer(srv);
                  if (e != null && context.mounted) _toast(context, e);
                },
                icon: const Icon(Icons.cancel_outlined, size: 18),
                label: Text(Tr.t('إلغاء')),
              ),
            if (srv != null && srv.status.retryable)
              TextButton.icon(
                onPressed: m.supports('retry')
                    ? () async {
                        final e = await m.retryServer(srv);
                        if (e != null && context.mounted) _toast(context, e);
                      }
                    : null,
                icon: const Icon(Icons.replay_rounded, size: 18),
                label: Text(m.supports('retry') ? 'إعادة المحاولة' : 'إعادة المحاولة (السيرفر ما يدعمها)'),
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
        title: Text(Tr.p('مستبعدة: {0} ({1})', [h.title, count])),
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

// ───────────────────────── السجل العام ─────────────────────────
class _LogTab extends StatefulWidget {
  final MilanoConnect m;
  const _LogTab(this.m);
  @override
  State<_LogTab> createState() => _LogTabState();
}

class _LogTabState extends State<_LogTab> {
  final _search = TextEditingController();
  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final m = widget.m;
    final q = _search.text.trim();
    final all = m.allComm();
    final items = q.isEmpty
        ? all
        : [for (final e in all) if (m.nameOf(e.$1).contains(q) || e.$1.contains(q)) e];
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
        child: TextField(
          controller: _search,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            isDense: true,
            prefixIcon: Icon(Icons.search_rounded),
            hintText: Tr.t('ابحث باسم المشترك'),
            border: OutlineInputBorder(),
          ),
        ),
      ),
      Expanded(
        child: items.isEmpty
            ? Center(child: Text(Tr.t('ماكو مراسلات مسجّلة بعد')))
            : ListView.builder(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
                itemCount: items.length,
                itemBuilder: (context, i) {
                  final (id, e) = items[i];
                  return ListTile(
                    dense: true,
                    leading: Icon(MilanoUi.commIcon(e.channel)),
                    title: Text(m.nameOf(id), maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: Text(
                        '${e.eventType.isEmpty ? '' : '${MilanoCatalog.label(e.eventType)} — '}'
                        '${MilanoUi.comm(e.status)}\n${MilanoUi.time(e.at)}'),
                    isThreeLine: true,
                    onTap: () => openSubscriber(context, id),
                  );
                },
              ),
      ),
    ]);
  }
}

// ───────────────────────── القواعد ─────────────────────────
class _RulesTab extends StatelessWidget {
  final MilanoConnect m;
  const _RulesTab(this.m);

  String _hm(int minutes) {
    final h = minutes ~/ 60, mm = minutes % 60;
    final h12 = h % 12 == 0 ? 12 : h % 12;
    return '$h12:${mm.toString().padLeft(2, '0')} ${h < 12 ? 'ص' : 'م'}';
  }

  Future<int?> _pick(BuildContext context, int minutes) async {
    final t = await showTimePicker(
        context: context, initialTime: TimeOfDay(hour: minutes ~/ 60, minute: minutes % 60));
    return t == null ? null : t.hour * 60 + t.minute;
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final st = m.store;
    final groups = <String, List<EventKind>>{};
    for (final k in MilanoCatalog.kinds) {
      groups.putIfAbsent(k.group, () => []).add(k);
    }
    return ListView(padding: const EdgeInsets.fromLTRB(12, 8, 12, 24), children: [
      Text(
        'كل المشتركين يدخلون تلقائياً. كل القواعد متوقفة بالبداية. القاعدة «تلقائي» ترسل بس إذا وضع الإرسال تلقائي '
        'والمشترك موافق على نوعها؛ غير هيج تطلع للمراجعة. التسديد والتجديد يلغون التذكيرات المعلّقة دائماً. '
        'كل الأوقات بتوقيت بغداد.',
        style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
      ),
      const SizedBox(height: 8),
      MilanoCard(
        title: Tr.t('ساعات الهدوء'),
        icon: Icons.bedtime_outlined,
        trailing: Switch(
            value: st.quietEnabled, onChanged: (v) => m.setQuietHours(enabled: v)),
        children: [
          Row(children: [
            Expanded(
              child: OutlinedButton(
                onPressed: () async {
                  final v = await _pick(context, st.quietStart);
                  if (v != null) m.setQuietHours(enabled: st.quietEnabled, start: v);
                },
                child: Text(Tr.p('من {0}', [_hm(st.quietStart)])),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton(
                onPressed: () async {
                  final v = await _pick(context, st.quietEnd);
                  if (v != null) m.setQuietHours(enabled: st.quietEnabled, end: v);
                },
                child: Text(Tr.p('إلى {0}', [_hm(st.quietEnd)])),
              ),
            ),
          ]),
          const SizedBox(height: 4),
          Text(Tr.t('أي رسالة وقتها داخل الفترة تتأجل لنهايتها.'),
              style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
        ],
      ),
      for (final g in groups.entries) ...[
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 10, 4, 4),
          child: Text(g.key, style: const TextStyle(fontWeight: FontWeight.w800)),
        ),
        for (final k in g.value) _RuleTile(m, k, _hm),
      ],
    ]);
  }
}

class _RuleTile extends StatelessWidget {
  final MilanoConnect m;
  final EventKind k;
  final String Function(int) hm;
  const _RuleTile(this.m, this.k, this.hm);

  @override
  Widget build(BuildContext context) {
    final r = m.store.rules[k.type]!;
    final parts = <String>[
      MilanoUi.ruleMode(r.mode),
      if (k.timed) hm(r.sendAtMinutes),
      if (k.timed) Tr.p('{0} أيام', [r.days.length]),
      if (k.type == 'debtReminder') Tr.p('كل {0} يوم، من {1} د.ع', [r.dedupeHours ~/ 24, r.minDebt.toStringAsFixed(0)]),
      if (k.type == 'afterExpiry')
        r.afterDays > 0 ? Tr.p('بعد {0} يوم من الانتهاء', [r.afterDays]) : 'حدد عدد الأيام',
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
  late String variant = widget.m.activeVariant(widget.k.type);
  late final _minDebt = SmartAmountController(dinars: widget.r.minDebt);
  bool _missingMinimum = false;

  @override
  void dispose() {
    _minDebt.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final k = widget.k;
    final m = widget.m;
    final cs = Theme.of(context).colorScheme;
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(16, 0, 16, 16 + MediaQuery.of(context).viewInsets.bottom),
        child: SingleChildScrollView(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(k.label, style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
            Text(k.hint, style: TextStyle(color: cs.onSurfaceVariant)),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(Tr.t('القاعدة مفعّلة')),
              value: r.enabled,
              onChanged: (v) => setState(() => r = r.copyWith(enabled: v)),
            ),
            Text(Tr.t('طريقة الإرسال'), style: TextStyle(fontWeight: FontWeight.w700)),
            SizedBox(height: 6),
            SegmentedButton<RuleMode>(
              segments: [
                ButtonSegment(value: RuleMode.review, label: Text(Tr.t('مراجعة'))),
                ButtonSegment(value: RuleMode.auto, label: Text(Tr.t('تلقائي'))),
                ButtonSegment(value: RuleMode.off, label: Text(Tr.t('متوقفة'))),
              ],
              selected: {r.mode},
              onSelectionChanged: (v) => setState(() => r = r.copyWith(mode: v.first)),
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              value: variant,
              decoration: InputDecoration(labelText: Tr.t('القالب المستخدم')),
              items: [
                DropdownMenuItem(value: 'default', child: Text(Tr.t('الافتراضي'))),
                for (final v in m.variantsOf(k.type))
                  DropdownMenuItem(value: v.id, child: Text(v.name)),
              ],
              onChanged: (v) => setState(() => variant = v ?? 'default'),
            ),
            if (k.timed) ...[
              SizedBox(height: 12),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.schedule_rounded),
                title: Text(Tr.t('وقت الإرسال (بغداد)')),
                trailing: Text(
                    '${(r.sendAtMinutes ~/ 60).toString().padLeft(2, '0')}:${(r.sendAtMinutes % 60).toString().padLeft(2, '0')}'),
                onTap: () async {
                  final t = await showTimePicker(
                      context: context,
                      initialTime: TimeOfDay(hour: r.sendAtMinutes ~/ 60, minute: r.sendAtMinutes % 60));
                  if (t != null) setState(() => r = r.copyWith(sendAtMinutes: t.hour * 60 + t.minute));
                },
              ),
              Text(Tr.t('أيام الإرسال'), style: TextStyle(fontWeight: FontWeight.w700)),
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
            if (k.type == 'afterExpiry') ...[
              SizedBox(height: 12),
              DropdownButtonFormField<int>(
                value: r.afterDays > 0 ? r.afterDays : 1,
                decoration: InputDecoration(labelText: Tr.t('الإرسال بعد الانتهاء بعدد أيام')),
                items: [
                  for (var d = 1; d <= RuleConfig.maxAfterDays; d++)
                    DropdownMenuItem(value: d, child: Text('$d')),
                ],
                onChanged: (v) => setState(() => r = r.copyWith(afterDays: v)),
              ),
            ],
            if (k.type == 'debtReminder') ...[
              SizedBox(height: 12),
              DropdownButtonFormField<int>(
                value: [24, 48, 72, 168, 336].contains(r.dedupeHours) ? r.dedupeHours : 168,
                decoration: InputDecoration(labelText: Tr.t('ما يتكرر التذكير قبل')),
                items: [
                  DropdownMenuItem(value: 24, child: Text(Tr.t('يوم'))),
                  DropdownMenuItem(value: 48, child: Text(Tr.t('يومين'))),
                  DropdownMenuItem(value: 72, child: Text(Tr.t('3 أيام'))),
                  DropdownMenuItem(value: 168, child: Text(Tr.t('أسبوع'))),
                  DropdownMenuItem(value: 336, child: Text(Tr.t('أسبوعين'))),
                ],
                onChanged: (v) => setState(() => r = r.copyWith(dedupeHours: v)),
              ),
              SizedBox(height: 8),
              SmartAmountField(
                controller: _minDebt,
                decoration: InputDecoration(
                  labelText: Tr.t('أقل دين لإرسال التذكير'),
                  errorText: _missingMinimum ? 'أدخل الحد الأدنى، أو صفر لإلغاء الحد' : null,
                ),
                onChanged: (_) {
                  if (_missingMinimum) setState(() => _missingMinimum = false);
                },
              ),
            ],
            SizedBox(height: 12),
            DropdownButtonFormField<int>(
              value: [60, 180, 360, 720, 1440].contains(r.maxDataAgeMinutes) ? r.maxDataAgeMinutes : 720,
              decoration: InputDecoration(labelText: Tr.t('أقصى عمر لبيانات المشترك قبل الإرسال')),
              items: [
                DropdownMenuItem(value: 60, child: Text(Tr.t('ساعة'))),
                DropdownMenuItem(value: 180, child: Text(Tr.t('3 ساعات'))),
                DropdownMenuItem(value: 360, child: Text(Tr.t('6 ساعات'))),
                DropdownMenuItem(value: 720, child: Text(Tr.t('12 ساعة'))),
                DropdownMenuItem(value: 1440, child: Text(Tr.t('يوم'))),
              ],
              onChanged: (v) => setState(() => r = r.copyWith(maxDataAgeMinutes: v)),
            ),
            const SizedBox(height: 6),
            Text(
              'الاستبعاد التلقائي: المشترك الرافض أو الموقوفة مراسلاته، الرقم غير الصالح'
              '${financialEventTypes.contains(k.type) ? '، الهوية غير المؤكدة، وبيانات أقدم من الحد. رسالة مالية: ما ينفع تتجاوز التحقق.' : '، وبيانات أقدم من الحد.'}'
              '${broadcastEventTypes.contains(k.type) ? ' رسالة إعلانية: للموافقين عليها صراحةً فقط.' : ''}',
              style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
            ),
            const SizedBox(height: 14),
            FilledButton(
              onPressed: () {
                if (k.type == 'debtReminder') {
                  final minimum = _minDebt.amount;
                  if (minimum == null) {
                    setState(() => _missingMinimum = true);
                    return;
                  }
                  r = r.copyWith(minDebt: minimum);
                }
                m.setRule(r);
                if (variant != m.activeVariant(k.type)) m.activateVariant(k.type, variant);
                Navigator.pop(context);
              },
              child: Text(Tr.t('حفظ القاعدة')),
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
      Row(children: [
        Expanded(
          child: FilledButton.icon(
            onPressed: () => adoptOfficialTemplates(context, m),
            icon: const Icon(Icons.verified_outlined, size: 18),
            label: Text(Tr.t('اعتماد القوالب الرسمية')),
          ),
        ),
        const SizedBox(width: 8),
        OutlinedButton.icon(
          onPressed: MessageTemplates.backups().isEmpty
              ? null
              : () => restorePreviousTemplates(context, m),
          icon: const Icon(Icons.restore_rounded, size: 18),
          label: Text(Tr.t('استعادة السابقة')),
        ),
      ]),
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
              subtitle: Text('${k.group} • $name${m.variantsOf(k.type).isEmpty ? '' : Tr.p(' • {0} نسخ', [m.variantsOf(k.type).length + 1])}'),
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

// ───────────────────────── المكتب ─────────────────────────
class _OfficeFieldDialog extends StatefulWidget {
  const _OfficeFieldDialog(this.label, this.current);
  final String label;
  final String current;

  @override
  State<_OfficeFieldDialog> createState() => _OfficeFieldDialogState();
}

class _OfficeFieldDialogState extends State<_OfficeFieldDialog> {
  late final _controller = TextEditingController(text: widget.current);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(widget.label),
        content: TextField(controller: _controller, minLines: 1, maxLines: 4, autofocus: true),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: Text(Tr.t('إلغاء'))),
          FilledButton(onPressed: () => Navigator.pop(context, _controller.text.trim()), child: Text(Tr.t('حفظ'))),
        ],
      );
}

class _OfficeTab extends StatelessWidget {
  const _OfficeTab();

  static const _fields = <(String, String, IconData)>[
    ('officeName', 'اسم المكتب', Icons.store_outlined),
    ('officePhone', 'هاتف المكتب', Icons.phone_outlined),
    ('officeOpen', 'بداية الدوام', Icons.schedule_outlined),
    ('officeClose', 'نهاية الدوام', Icons.schedule_outlined),
    ('officeAddress', 'العنوان', Icons.location_on_outlined),
    ('officeLocation', 'رابط الموقع على الخريطة', Icons.map_outlined),
    ('officeClosedInstructions', 'تعليمات التسديد خارج الدوام', Icons.info_outline_rounded),
  ];

  Future<void> _edit(BuildContext context, String key, String label, String current) async {
    final v = await showDialog<String>(
      context: context,
      builder: (_) => _OfficeFieldDialog(label, current),
    );
    if (v != null && context.mounted) await AppState.i.setSetting(key, v);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: AppState.i,
      builder: (context, _) {
        final st = AppState.i.settings;
        final shown = MessageTemplates.officeValues();
        return ListView(padding: const EdgeInsets.fromLTRB(12, 8, 12, 24), children: [
          Text(
            'نفس بيانات المكتب المستعملة بكل الرسائل (القديمة والجديدة). الحقل الفارغ يستعمل القيمة الافتراضية، '
            'والسطر اللي متغيره فارغ ينخفي من الرسالة.',
            style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
          ),
          const SizedBox(height: 8),
          for (final (key, label, icon) in _fields)
            Card(
              margin: EdgeInsets.only(bottom: 6),
              child: ListTile(
                leading: Icon(icon),
                title: Text('$label  {$key}'),
                subtitle: Text(
                    '${st[key] ?? ''}'.trim().isEmpty
                        ? (shown[key]?.isNotEmpty == true ? Tr.p('{0} (افتراضي)', [shown[key]]) : 'غير محدد')
                        : '${st[key]}',
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis),
                trailing: Icon(Icons.edit_outlined),
                onTap: () => _edit(context, key, label, '${st[key] ?? ''}'),
              ),
            ),
          SizedBox(height: 14),
          Text(Tr.t('طرق الدفع'),
              key: ValueKey('payment-methods-title'),
              style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15.5)),
          SizedBox(height: 4),
          Text(
            'تعليمات دفع تظهر بالرسائل اللي بيها مستحقات فقط (مو بتأكيد التسديد الكامل ولا بالأعطال). '
            'الطريقة المعطلة أو اللي بلا رقم ما تظهر. للعرض فقط: ما ينحفظ CVV ولا رقم سري ولا بيانات دخول مصرفية.',
            style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
          ),
          SizedBox(height: 6),
          _payCard(context, st, 'ماستر كارد Mastercard', Icons.credit_card_rounded,
              PaymentMethods.mcOn, PaymentMethods.mcNumber, PaymentMethods.mcName,
              'رقم أو معرّف استلام التحويل', 'اسم صاحب الحساب (اختياري)'),
          _payCard(context, st, 'زين كاش ZainCash', Icons.account_balance_wallet_outlined,
              PaymentMethods.zcOn, PaymentMethods.zcNumber, PaymentMethods.zcName,
              'رقم المحفظة', 'اسم صاحب المحفظة (اختياري)'),
          Card(
            margin: EdgeInsets.only(bottom: 6),
            child: SwitchListTile(
              secondary: Icon(Icons.payments_outlined),
              title: Text(Tr.t('الدفع النقدي')),
              subtitle: Text(Tr.t('التسديد مباشرةً في المكتب خلال أوقات الدوام، '
                  'ومع تعليمات خارج الدوام إذا المكتب مغلق.')),
              value: st[PaymentMethods.cashOn] != false,
              onChanged: (v) => AppState.i.setSetting(PaymentMethods.cashOn, v),
            ),
          ),
          const SizedBox(height: 8),
          Text(Tr.t('معاينة قسم طرق الدفع'), style: TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(height: 6),
          Builder(builder: (_) {
            final block = PaymentMethods.block(shown, template: '');
            return block.isEmpty
                ? Text(Tr.t('ماكو طريقة دفع مفعّلة ومكتملة، فالقسم ما يظهر بالرسائل.'),
                    style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant))
                : WhatsAppBubblePreview(block);
          }),
        ]);
      },
    );
  }

  Widget _payCard(BuildContext context, Map<String, dynamic> st, String title, IconData icon,
      String onKey, String numberKey, String nameKey, String numberLabel, String nameLabel) {
    final cs = Theme.of(context).colorScheme;
    final on = st[onKey] != false;
    final number = '${st[numberKey] ?? ''}'.trim();
    final name = '${st[nameKey] ?? ''}'.trim();
    return Card(
      margin: const EdgeInsets.only(bottom: 6),
      child: Column(children: [
        SwitchListTile(
          secondary: Icon(icon),
          title: Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
          subtitle: Text(!on
              ? 'معطّلة — ما تظهر بالرسائل'
              : number.isEmpty
                  ? 'غير مكتملة: أضف الرقم حتى تظهر'
                  : 'مفعّلة وتظهر بالرسائل'),
          value: on,
          onChanged: (v) => AppState.i.setSetting(onKey, v),
        ),
        ListTile(
          dense: true,
          title: Text(numberLabel),
          subtitle: Text(number.isEmpty ? 'غير محدد' : number,
              style: TextStyle(color: number.isEmpty ? cs.onSurfaceVariant : null)),
          trailing: const Icon(Icons.edit_outlined, size: 20),
          onTap: () => _edit(context, numberKey, numberLabel, number),
        ),
        ListTile(
          dense: true,
          title: Text(nameLabel),
          subtitle: Text(name.isEmpty ? 'غير محدد' : name),
          trailing: const Icon(Icons.edit_outlined, size: 20),
          onTap: () => _edit(context, nameKey, nameLabel, name),
        ),
      ]),
    );
  }
}

/// اعتماد القوالب الرسمية للكل (يدوي وتلقائي) بعد حفظ نسخة احتياطية من القوالب المخصّصة.
Future<void> adoptOfficialTemplates(BuildContext context, MilanoConnect m) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (d) => AlertDialog(
      title: Text(Tr.t('اعتماد القوالب الرسمية؟')),
      content: const Text(
          'كل الرسائل (اليدوية والتلقائية) راح تستعمل القوالب الرسمية الجديدة. قوالبك المخصّصة تنحفظ '
          'نسخة احتياطية وتكدر ترجعها بأي وقت من «استعادة السابقة». نسخ MILANO المحفوظة ما تنحذف. '
          'الرسائل القديمة ما تنرسل من جديد.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(d, false), child: Text(Tr.t('إلغاء'))),
        FilledButton(onPressed: () => Navigator.pop(d, true), child: Text(Tr.t('اعتماد'))),
      ],
    ),
  );
  if (ok != true) return;
  final active = m.resetActiveTemplates();
  await MessageTemplates.adoptOfficial(extra: {'milanoActive': active});
  if (context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(Tr.t('تم اعتماد القوالب الرسمية (نسختك السابقة محفوظة)'))));
  }
}

/// استعادة آخر نسخة من القوالب قبل اعتماد القوالب الرسمية.
Future<void> restorePreviousTemplates(BuildContext context, MilanoConnect m) async {
  final b = await MessageTemplates.restoreLastBackup();
  final active = b?['milanoActive'];
  if (active is Map) m.restoreActiveTemplates(Map<String, dynamic>.from(active));
  if (context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(b == null ? 'ماكو نسخة محفوظة' : 'رجعت قوالبك السابقة')));
  }
}

// ───────────────────────── السيرفرات والربط ─────────────────────────
class _ServersTab extends StatelessWidget {
  final MilanoConnect m;
  const _ServersTab(this.m);

  Future<void> _edit(BuildContext context, [GatewayServer? s]) async {
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _ServerEditor(m, s),
    );
  }

  Future<void> _makePrimary(BuildContext context, GatewayServer s) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(Tr.p('خلّي «{0}» الرئيسي؟', [s.name])),
        content: const Text(
            'سيرفر واحد بس يرسل. راح نوقف إرسال الرئيسي الحالي أولاً؛ الرسائل اللي وصلته تبقى عنده موقوفة '
            'وما تنعاد للجديد، والرسائل اللي بالصندوق تروح للجديد بس. ما يصير إرسال مزدوج.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: Text(Tr.t('لا'))),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(Tr.t('بدّل'))),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    var r = await m.makePrimary(s.id);
    if (r == 'old_unreachable' && context.mounted) {
      final off = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text(Tr.t('الرئيسي الحالي ما يستجيب')),
          content: const Text(
              'ما كدرنا نوقف إرساله. تأكد إن البرنامج على الحاسبة الثانية مسكّر أو مفصول عن واتساب قبل التبديل، '
              'حتى ما يرسل الحاسبتين.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: Text(Tr.t('رجوع'))),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(Tr.t('متأكد إنه طافي'))),
          ],
        ),
      );
      if (off == true && context.mounted) r = await m.makePrimary(s.id, oldIsOff: true);
    }
    if (r != null && r != 'old_unreachable' && context.mounted) _toast(context, r);
  }

  @override
  Widget build(BuildContext context) {
    final sc = SemanticColors.of(context);
    final cs = Theme.of(context).colorScheme;
    return ListView(padding: const EdgeInsets.fromLTRB(12, 8, 12, 24), children: [
      for (final s in m.store.servers)
        Builder(builder: (context) {
          final st = m.serverStates[s.id];
          final ok = st?.status != null && st?.error == null;
          final tone = !m.hasTokenFor(s.id)
              ? cs.onSurfaceVariant
              : ok
                  ? sc.ok
                  : (st?.error != null ? sc.bad : cs.onSurfaceVariant);
          final wa = st?.status?.whatsapp;
          return MilanoCard(
            title: s.name,
            icon: s.role == 'primary' ? Icons.star_rounded : Icons.computer_outlined,
            tone: tone,
            onTap: () => _edit(context, s),
            trailing: MilanoPill(
                s.role == 'primary' ? 'رئيسي (يرسل)' : s.role == 'backup' ? 'احتياطي (مراقبة)' : 'متوقف',
                s.role == 'primary' ? sc.ok : sc.info),
            children: [
              MilanoRow('العنوان', s.url.isEmpty ? '—' : s.url),
              MilanoRow('المفتاح', m.hasTokenFor(s.id) ? 'محفوظ بالـ Keychain' : 'ماكو'),
              MilanoRow('الاتصال', st == null ? 'ما انفحص' : (ok ? 'متصل' : (st.error?.message ?? '—')),
                  color: tone),
              MilanoRow('واتساب', switch (wa) {
                WaSessionState.connected => 'متصل',
                WaSessionState.qrRequired => 'يحتاج QR',
                WaSessionState.disconnected => 'مفصول',
                WaSessionState.restricted => 'مقيّد',
                _ => '—',
              }),
              MilanoRow('آخر مزامنة', MilanoUi.ago(st?.status?.lastSyncAt, m.now())),
              MilanoRow('آخر فحص', MilanoUi.ago(st?.checkedAt, m.now())),
              if (st?.status != null)
                MilanoRow('القدرات', st!.status!.capabilities.isEmpty ? '—' : st.status!.capabilities.join('، ')),
              Wrap(spacing: 4, alignment: WrapAlignment.end, children: [
                if (s.role != 'primary')
                  TextButton(onPressed: () => _makePrimary(context, s), child: Text(Tr.t('خلّيه الرئيسي'))),
                TextButton(onPressed: () => _edit(context, s), child: Text(Tr.t('تعديل واختبار'))),
              ]),
            ],
          );
        }),
      FilledButton.icon(
        onPressed: () => _edit(context),
        icon: const Icon(Icons.add_rounded),
        label: Text(m.store.servers.isEmpty ? 'ضيف سيرفر (حاسبة البيت أو العمل)' : 'ضيف سيرفر احتياطي'),
      ),
      const SizedBox(height: 6),
      OutlinedButton.icon(
        onPressed: () => m.reconnect(),
        icon: const Icon(Icons.link_rounded),
        label: Text(Tr.t('إعادة الربط وفحص الكل')),
      ),
      const SizedBox(height: 12),
      MilanoCard(
        title: Tr.t('حدود المرحلة الحالية'),
        icon: Icons.info_outline_rounded,
        tone: sc.warn,
        children: [
          for (final t in const [
            'سيرفر رئيسي واحد بس يرسل فعلاً. الاحتياطي للمراقبة واختبار الاتصال فقط.',
            'التحويل التلقائي بين السيرفرات غير مدعوم حالياً — التبديل يدوي ويوقف القديم أولاً.',
            'التشغيل المستقل الكامل (الآيفون مسكّر لأيام) يحتاج مصدر بيانات مباشر للسيرفر؛ هسه البيانات تجي من التطبيق.',
          ])
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text('• $t', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
            ),
        ],
      ),
      MilanoCard(
        title: Tr.t('ملاحظات الأمان'),
        icon: Icons.verified_user_outlined,
        children: [
          for (final t in const [
            'المفاتيح تنحفظ بسلسلة مفاتيح الآيفون (Keychain) فقط، وما تنكتب بأي سجل.',
            'العنوان لازم يكون HTTPS. الـ http مسموح بس لعنوان شبكة محلية (مثل 192.168.x.x).',
            'عن طريق Tailscale استخدم عنوان HTTPS الخاص بالجهاز (ts.net). لا تفتح منافذ للإنترنت.',
            'جلسة واتساب محفوظة ببرنامج الويندوز فقط. الربط عبر واتساب ويب غير رسمي وممكن الحساب يتقيد أو ينحظر.',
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

class _ServerEditor extends StatefulWidget {
  final MilanoConnect m;
  final GatewayServer? s;
  const _ServerEditor(this.m, this.s);
  @override
  State<_ServerEditor> createState() => _ServerEditorState();
}

class _ServerEditorState extends State<_ServerEditor> {
  late final _name = TextEditingController(text: widget.s?.name ?? '');
  late final _url = TextEditingController(text: widget.s?.url ?? '');
  final _token = TextEditingController();
  late final _alt = TextEditingController(text: widget.s?.altUrl ?? '');
  bool _hide = true, _busy = false;
  ({bool ok, String text})? _result;

  @override
  void dispose() {
    _name.dispose();
    _url.dispose();
    _token.dispose();
    _alt.dispose();
    super.dispose();
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final p = PairingLink.parse(data?.text ?? '');
    if (!mounted) return;
    if (p == null) {
      setState(() => _result = (ok: false, text: 'رابط الربط غير صالح أو منتهي. أنشئ رابطاً جديداً'));
      return;
    }
    setState(() {
      _url.text = p.url;
      _alt.text = p.altUrl;
      _token.text = p.key;
      _result = (ok: true, text: 'تم تعبئة بيانات الربط. اضغط حفظ لاختبارها وحفظها');
    });
    unawaited(Clipboard.setData(const ClipboardData(text: ''))); // لا يبقى المفتاح بالحافظة
  }

  Future<void> _test() async {
    setState(() {
      _busy = true;
      _result = null;
    });
    final r = await widget.m.testConnection(_url.text, _token.text, serverId: widget.s?.id);
    if (mounted) {
      setState(() {
        _busy = false;
        _result = r;
      });
    }
  }

  Future<void> _save() async {
    setState(() => _busy = true);
    final r = await widget.m.testConnection(_url.text, _token.text, serverId: widget.s?.id);
    if (!mounted) return;
    if (!r.ok) {
      setState(() {
        _busy = false;
        _result = r;
      });
      return;
    }
    await widget.m.saveServer(
        id: widget.s?.id, name: _name.text, url: _url.text, token: _token.text, altUrl: _alt.text);
    if (mounted) Navigator.pop(context);
    await widget.m.refresh();
  }

  @override
  Widget build(BuildContext context) {
    final sc = SemanticColors.of(context);
    final m = widget.m;
    final s = widget.s;
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(16, 0, 16, 16 + MediaQuery.of(context).viewInsets.bottom),
        child: SingleChildScrollView(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(s == null ? 'سيرفر جديد' : Tr.p('تعديل {0}', [s.name]),
                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
            const SizedBox(height: 10),
            TextField(
              controller: _name,
              decoration: InputDecoration(
                  labelText: Tr.t('اسم السيرفر'), hintText: Tr.t('حاسبة البيت'), border: OutlineInputBorder()),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _url,
              keyboardType: TextInputType.url,
              textDirection: TextDirection.ltr,
              autocorrect: false,
              decoration: InputDecoration(
                labelText: Tr.t('عنوان الاتصال'),
                hintText: 'https://milano-pc.tail1234.ts.net:8443',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _alt,
              keyboardType: TextInputType.url,
              textDirection: TextDirection.ltr,
              autocorrect: false,
              decoration: InputDecoration(
                labelText: Tr.t('عنوان ثانٍ لنفس السيرفر (اختياري)'),
                hintText: Tr.t('http://192.168.1.10:8443 أو https://…ts.net'),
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
                labelText: Tr.t('مفتاح المصادقة'),
                hintText: s != null && m.hasTokenFor(s.id)
                    ? 'محفوظ — اتركه فارغ حتى يبقى نفسه'
                    : 'انسخه من برنامج الويندوز',
                border: const OutlineInputBorder(),
                suffixIcon: IconButton(
                  icon: Icon(_hide ? Icons.visibility_outlined : Icons.visibility_off_outlined),
                  onPressed: () => setState(() => _hide = !_hide),
                ),
              ),
            ),
            const SizedBox(height: 12),
            TextButton.icon(
              onPressed: _busy ? null : _paste,
              icon: const Icon(Icons.qr_code_2_rounded),
              label: Text(Tr.t('لصق رابط الربط (من QR)')),
            ),
            Row(children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _busy ? null : _test,
                  icon: const Icon(Icons.network_check_rounded),
                  label: Text(Tr.t('اختبار الاتصال')),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: FilledButton.icon(
                  onPressed: _busy ? null : _save,
                  icon: const Icon(Icons.save_outlined),
                  label: Text(Tr.t('حفظ')),
                ),
              ),
            ]),
            if (_busy) const Padding(padding: EdgeInsets.only(top: 10), child: LinearProgressIndicator()),
            if (_result != null)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: MilanoPill(_result!.text, _result!.ok ? sc.ok : sc.bad),
              ),
            if (s != null) ...[
              const SizedBox(height: 10),
              TextButton.icon(
                onPressed: () async {
                  final ok = await showDialog<bool>(
                    context: context,
                    builder: (c) => AlertDialog(
                      title: Text(Tr.p('حذف «{0}»؟', [s.name])),
                      content: Text(s.role == 'primary'
                          ? 'هذا الرئيسي: الإرسال عبر السيرفر يتوقف لحد ما تختار رئيسي ثاني. ما ينحذف أي شي ثاني.'
                          : 'ينحذف السيرفر ومفتاحه من الآيفون بس.'),
                      actions: [
                        TextButton(onPressed: () => Navigator.pop(c, false), child: Text(Tr.t('لا'))),
                        FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(Tr.t('احذف'))),
                      ],
                    ),
                  );
                  if (ok == true) {
                    await m.removeServer(s.id);
                    if (context.mounted) Navigator.pop(context);
                  }
                },
                icon: Icon(Icons.delete_outline_rounded, color: sc.bad),
                label: Text(Tr.t('حذف السيرفر'), style: TextStyle(color: sc.bad)),
              ),
            ],
          ]),
        ),
      ),
    );
  }
}
