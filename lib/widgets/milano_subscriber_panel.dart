import 'package:flutter/material.dart';
import '../core/i18n.dart';

import '../screens/milano/whatsapp_center_screen.dart' show askManualSent;
import '../services/reminder_log.dart';

import '../core/semantic_colors.dart';
import '../screens/milano/milano_ui.dart';
import '../services/messaging/gateway_models.dart';
import '../services/messaging/milano_catalog.dart';
import '../services/messaging/milano_connect.dart';
import '../services/messaging/milano_store.dart';
import '../services/messaging/rules_engine.dart';
import 'blade_detail.dart';

/// لوحة المراسلات داخل تفاصيل المشترك: الموافقة (بتاريخها ومصدرها)، إيقاف المراسلات، و«سجل التواصل».
class MilanoSubscriberPanel extends StatefulWidget {
  final String subscriberId;

  /// رقم المشترك من شاشة التفاصيل (للإرسال اليدوي حتى لو بيانات المركز ما تحمّلت بعد).
  final String phone;
  final MilanoConnect? controller;

  /// للاختبارات: «آخر تذكير» من السجل القديم (بالتطبيق: ReminderLog).
  final DateTime? Function(String id)? lastReminderOf;
  const MilanoSubscriberPanel(
      {super.key,
      required this.subscriberId,
      this.phone = '',
      this.controller,
      this.lastReminderOf});
  @override
  State<MilanoSubscriberPanel> createState() => _MilanoSubscriberPanelState();
}

class _MilanoSubscriberPanelState extends State<MilanoSubscriberPanel> {
  late final MilanoConnect m = widget.controller ?? MilanoConnect.i;
  bool _all = false;
  bool _loadingServer = false;
  List<GatewayMessage>? _server;

  String get id => widget.subscriberId;

  @override
  void initState() {
    super.initState();
    m.init();
  }

  Future<void> _loadServer() async {
    setState(() => _loadingServer = true);
    final l = await m.serverHistory(id);
    if (mounted) {
      setState(() {
        _server = l;
        _loadingServer = false;
      });
    }
  }

  Future<void> _compose() async {
    final ctrl = TextEditingController();
    var type = 'notice';
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (c) => StatefulBuilder(
        builder: (c, set) {
          final f = m.factsOf(id);
          final debtType = 'debtReminder';
          final expType = () {
            final e = f?.expiresAt;
            if (e == null) return 'expiryDay';
            final d = Baghdad.daysBetween(m.now(), e);
            return d >= 3 ? 'expiry3d' : d >= 1 ? 'expiry1d' : d == 0 ? 'expiryDay' : 'afterExpiry';
          }();
          void pick(String t) => set(() {
                type = t;
                ctrl.text = t == 'notice' ? '' : m.renderFor(id, t);
              });
          final viaServer = m.canSendViaServer(id, type);
          return SafeArea(
            child: Padding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, 16 + MediaQuery.of(c).viewInsets.bottom),
              child: SingleChildScrollView(
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Text(Tr.t('رسالة جديدة'), style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
                  const SizedBox(height: 8),
                  Wrap(spacing: 6, children: [
                    ChoiceChip(label: Text(Tr.t('رسالة حرة')), selected: type == 'notice', onSelected: (_) => pick('notice')),
                    ChoiceChip(label: Text(Tr.t('تذكير دين')), selected: type == debtType, onSelected: (_) => pick(debtType)),
                    ChoiceChip(label: Text(Tr.t('تذكير اشتراك')), selected: type == expType, onSelected: (_) => pick(expType)),
                  ]),
                  const SizedBox(height: 8),
                  TextField(
                    controller: ctrl,
                    minLines: 4,
                    maxLines: 10,
                    onChanged: (_) => set(() {}),
                    decoration: InputDecoration(border: OutlineInputBorder(), labelText: Tr.t('النص')),
                  ),
                  const SizedBox(height: 8),
                  WhatsAppBubblePreview(ctrl.text),
                  const SizedBox(height: 10),
                  FilledButton.icon(
                    onPressed: ctrl.text.trim().isEmpty
                        ? null
                        : () async {
                            final phone = f?.phone.isNotEmpty == true ? f!.phone : widget.phone;
                            final ok = await m.openManual(phone, ctrl.text);
                            if (!c.mounted) return;
                            Navigator.pop(c);
                            if (!ok) {
                              _toast('ما نجح فتح واتساب أو الرقم غير صالح');
                            } else if (mounted) {
                              await askManualSent(context, m, id, type);
                            }
                          },
                    icon: const Icon(Icons.open_in_new_rounded),
                    label: Text(Tr.t('افتح واتساب (يدوي)')),
                  ),
                  const SizedBox(height: 6),
                  OutlinedButton.icon(
                    onPressed: !viaServer || ctrl.text.trim().isEmpty
                        ? null
                        : () async {
                            final e = await m.sendViaServer(id, type, ctrl.text);
                            if (!c.mounted) return;
                            Navigator.pop(c);
                            _toast(e ?? 'انحطت بالطابور — «انرسلت» تبين بس بعد تأكيد السيرفر');
                          },
                    icon: const Icon(Icons.send_rounded),
                    label: Text(viaServer
                        ? 'أرسل عبر MILANO Connect'
                        : 'عبر السيرفر: يحتاج ربط وموافقة المشترك على النوع'),
                  ),
                ]),
              ),
            ),
          );
        },
      ),
    );
    ctrl.dispose();
  }

  void _toast(String t) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t)));
  }

  Future<void> _consentSheet(String status) async {
    final cur = m.consentOf(id);
    final types = <String>{
      ...(cur.status == 'granted' && cur.types.isNotEmpty
          ? cur.types
          : consentableEventTypes.where((t) => t != 'broadcast'))
    };
    final source = TextEditingController(text: cur.source);
    final ok = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => SafeArea(
          child: Padding(
            padding: EdgeInsets.fromLTRB(16, 0, 16, 16 + MediaQuery.of(c).viewInsets.bottom),
            child: SingleChildScrollView(
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Text(
                  status == 'granted'
                      ? 'تسجيل موافقة المشترك'
                      : status == 'denied'
                          ? 'تسجيل رفض / إلغاء الموافقة'
                          : 'إرجاع الموافقة لغير محددة',
                  style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 4),
                Text(Tr.p('التاريخ: {0} (ينحفظ تلقائياً)', [MilanoUi.time(m.now())]),
                    style: TextStyle(color: Theme.of(c).colorScheme.onSurfaceVariant)),
                const SizedBox(height: 10),
                TextField(
                  controller: source,
                  decoration: InputDecoration(
                      labelText: Tr.t('المصدر (منين جت الموافقة)'), border: OutlineInputBorder()),
                ),
                const SizedBox(height: 6),
                Wrap(spacing: 6, children: [
                  for (final s in const ['بالمكتب', 'مكالمة', 'رسالة واتساب', 'استمارة'])
                    ActionChip(label: Text(s), onPressed: () => set(() => source.text = s)),
                ]),
                if (status == 'granted') ...[
                  const SizedBox(height: 12),
                  Text(Tr.t('أنواع الرسائل الموافق عليها'),
                      style: TextStyle(fontWeight: FontWeight.w700)),
                  Wrap(spacing: 6, runSpacing: 2, children: [
                    for (final k in MilanoCatalog.kinds.where((k) => consentableEventTypes.contains(k.type)))
                      FilterChip(
                        label: Text(k.label),
                        selected: types.contains(k.type),
                        onSelected: (on) => set(() => on ? types.add(k.type) : types.remove(k.type)),
                      ),
                  ]),
                  const SizedBox(height: 4),
                  Text(Tr.t('الأنواع غير المحددة تبقى للمراجعة والإرسال اليدوي فقط.'),
                      style: TextStyle(fontSize: 12, color: Theme.of(c).colorScheme.onSurfaceVariant)),
                ] else if (status == 'denied') ...[
                  const SizedBox(height: 10),
                  Text(Tr.t('ما ينرسل له أي شي من النظام، والرسائل المعلّقة تنلغي فوراً.')),
                ],
                const SizedBox(height: 14),
                FilledButton(
                  onPressed: source.text.trim().isEmpty && status != 'unknown'
                      ? null
                      : () => Navigator.pop(c, true),
                  child: Text(Tr.t('حفظ')),
                ),
              ]),
            ),
          ),
        ),
      ),
    );
    if (ok == true) {
      await m.setConsent(id, status, types, source.text);
    }
    source.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final sc = SemanticColors.of(context);
    final cs = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: m,
      builder: (context, _) {
        if (!m.ready) return const SizedBox.shrink();
        final c = m.consentOf(id);
        final stopped = m.isStopped(id);
        final tone = switch (c.status) {
          'granted' => sc.ok,
          'denied' => sc.bad,
          _ => sc.warn,
        };
        final log = m.commOf(id);
        final shown = _all ? log : log.take(5).toList();
        final history = m.consentHistoryOf(id);
        return BladePanel(
          // Material شفاف: ListTile/SwitchListTile داخل لوحة مزخرفة يحتاجه للرسم الصحيح
          child: Material(
            type: MaterialType.transparency,
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const BladeLabel('WHATSAPP', note: 'المراسلات وسجل التواصل'),
            const SizedBox(height: 8),
            Row(children: [
              Text(Tr.t('موافقة المشترك: '), style: TextStyle(fontWeight: FontWeight.w700)),
              MilanoPill(MilanoUi.consent(c.status), tone),
              const Spacer(),
              PopupMenuButton<String>(
                tooltip: Tr.t('تعديل الموافقة'),
                onSelected: _consentSheet,
                itemBuilder: (_) => [
                  PopupMenuItem(value: 'granted', child: Text(Tr.t('سجّل موافقة'))),
                  PopupMenuItem(value: 'denied', child: Text(Tr.t('سجّل رفض / ألغِ الموافقة'))),
                  if (c.status != 'unknown')
                    PopupMenuItem(value: 'unknown', child: Text(Tr.t('رجّعها غير محددة'))),
                ],
                child: const Padding(
                  padding: EdgeInsets.all(6),
                  child: Icon(Icons.edit_note_rounded),
                ),
              ),
            ]),
            if (c.at != null)
              Text(
                '${MilanoUi.time(c.at)}${c.source.isEmpty ? '' : ' • ${c.source}'}'
                '${c.status == 'granted' ? Tr.p(' • {0} نوع', [c.types.length]) : ''}',
                style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
              ),
            Text(
              switch (c.status) {
                'granted' => 'ينرسل تلقائياً فقط ضمن الأنواع الموافق عليها.',
                'denied' => 'ممنوع الإرسال من النظام.',
                _ => 'الرسائل تتجهز للمراجعة والإرسال اليدوي فقط.',
              },
              style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
            ),
            const Divider(),
            ..._summary(context),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: Text(Tr.t('إيقاف المراسلات لهذا المشترك')),
              subtitle: Text(Tr.t('يلغي الرسائل المعلّقة وما ينرسل له شي لحد ما ترجعها')),
              value: stopped,
              onChanged: (v) => m.setStopped(id, v),
            ),
            const Divider(),
            Row(children: [
              Expanded(
                  child: Text(Tr.t('سجل التواصل'), style: TextStyle(fontWeight: FontWeight.w800))),
              TextButton.icon(
                onPressed: stopped ? null : _compose,
                icon: const Icon(Icons.edit_outlined, size: 18),
                label: Text(Tr.t('رسالة جديدة')),
              ),
              if (m.configured)
                TextButton(
                  onPressed: _loadingServer ? null : _loadServer,
                  child: Text(_loadingServer ? 'جاري...' : 'من السيرفر'),
                ),
            ]),
            if (log.isEmpty && (_server == null || _server!.isEmpty))
              Text(Tr.t('ماكو تواصل مسجّل بعد'), style: TextStyle(color: cs.onSurfaceVariant)),
            for (final e in shown)
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(MilanoUi.commIcon(e.channel), size: 20),
                title: Text(
                    '${e.eventType.isEmpty ? '' : '${MilanoCatalog.label(e.eventType)} — '}${MilanoUi.comm(e.status)}'),
                subtitle: Text(MilanoUi.time(e.at)),
              ),
            if (log.length > 5)
              TextButton(
                  onPressed: () => setState(() => _all = !_all),
                  child: Text(_all ? 'أقل' : Tr.p('عرض الكل ({0})', [log.length]))),
            if (_server != null)
              for (final g in _server!)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.dns_outlined, size: 20, color: MilanoUi.statusColor(context, g.status)),
                  title: Text('${MilanoCatalog.label(g.eventType)} — ${MilanoUi.status(g.status)}'),
                  subtitle: Text(MilanoUi.time(g.updatedAt ?? g.createdAt)),
                ),
            if (history.length > 1)
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: Text(Tr.t('تاريخ الموافقة'), style: TextStyle(fontSize: 14)),
                children: [
                  for (final h in history)
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text(MilanoUi.consent('${h['status']}')),
                      subtitle: Text(
                          '${MilanoUi.time(DateTime.tryParse('${h['at'] ?? ''}'))}${'${h['source'] ?? ''}'.isEmpty ? '' : ' • ${h['source']}'}'),
                    ),
                ],
              ),
          ]),
          ),
        );
      },
    );
  }
}

extension on _MilanoSubscriberPanelState {
  List<Widget> _summary(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final last = m.lastComm(id);
    final lastDebt = m.lastComm(id, types: const {'debtReminder', 'promiseDue'});
    final lastSub = m.lastComm(id, types: const {'expiry3d', 'expiry1d', 'expiryDay', 'afterExpiry'});
    final confirmed = (widget.lastReminderOf ?? ReminderLog.lastAt)(id);
    final next = m.nextReminder(id);
    final pending = m.review.where((c) => c.message.subscriberId == id).length +
        m.serverMessages
            .where((x) => x.subscriberId == id && (x.status == MessageStatus.scheduled || x.status == MessageStatus.queued || x.status == MessageStatus.held))
            .length;
    String fmt(CommEntry? e) => e == null
        ? '—'
        : '${e.eventType.isEmpty ? '' : '${MilanoCatalog.label(e.eventType)} — '}${MilanoUi.comm(e.status)} • ${MilanoUi.time(e.at)}';
    Widget row(String l, String v) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(width: 118, child: Text(l, style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant))),
            Expanded(child: Text(v, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600))),
          ]),
        );
    return [
      row('آخر رسالة', fmt(last)),
      row('آخر تذكير بالدين', fmt(lastDebt)),
      row('آخر تذكير بالاشتراك', fmt(lastSub)),
      row('آخر تذكير مؤكد', confirmed == null ? '—' : MilanoUi.time(confirmed.toUtc())),
      row('حالة الإرسال', pending == 0 ? 'ماكو رسائل معلّقة' : Tr.p('{0} رسالة معلّقة/مجدولة', [pending])),
      row('التذكير القادم',
          next == null ? '—' : '${MilanoCatalog.label(next.type)} • ${MilanoUi.time(next.at)}'),
    ];
  }
}
