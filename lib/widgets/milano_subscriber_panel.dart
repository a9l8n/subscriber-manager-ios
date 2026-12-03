import 'package:flutter/material.dart';

import '../core/semantic_colors.dart';
import '../screens/milano/milano_ui.dart';
import '../services/messaging/gateway_models.dart';
import '../services/messaging/milano_catalog.dart';
import '../services/messaging/milano_connect.dart';
import 'blade_detail.dart';

/// لوحة المراسلات داخل تفاصيل المشترك: الموافقة (بتاريخها ومصدرها)، إيقاف المراسلات، و«سجل التواصل».
class MilanoSubscriberPanel extends StatefulWidget {
  final String subscriberId;
  final MilanoConnect? controller;
  const MilanoSubscriberPanel({super.key, required this.subscriberId, this.controller});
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
                Text('التاريخ: ${MilanoUi.time(m.now())} (ينحفظ تلقائياً)',
                    style: TextStyle(color: Theme.of(c).colorScheme.onSurfaceVariant)),
                const SizedBox(height: 10),
                TextField(
                  controller: source,
                  decoration: const InputDecoration(
                      labelText: 'المصدر (منين جت الموافقة)', border: OutlineInputBorder()),
                ),
                const SizedBox(height: 6),
                Wrap(spacing: 6, children: [
                  for (final s in const ['بالمكتب', 'مكالمة', 'رسالة واتساب', 'استمارة'])
                    ActionChip(label: Text(s), onPressed: () => set(() => source.text = s)),
                ]),
                if (status == 'granted') ...[
                  const SizedBox(height: 12),
                  const Text('أنواع الرسائل الموافق عليها',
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
                  Text('الأنواع غير المحددة تبقى للمراجعة والإرسال اليدوي فقط.',
                      style: TextStyle(fontSize: 12, color: Theme.of(c).colorScheme.onSurfaceVariant)),
                ] else if (status == 'denied') ...[
                  const SizedBox(height: 10),
                  const Text('ما ينرسل له أي شي من النظام، والرسائل المعلّقة تنلغي فوراً.'),
                ],
                const SizedBox(height: 14),
                FilledButton(
                  onPressed: source.text.trim().isEmpty && status != 'unknown'
                      ? null
                      : () => Navigator.pop(c, true),
                  child: const Text('حفظ'),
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
              const Text('موافقة المشترك: ', style: TextStyle(fontWeight: FontWeight.w700)),
              MilanoPill(MilanoUi.consent(c.status), tone),
              const Spacer(),
              PopupMenuButton<String>(
                tooltip: 'تعديل الموافقة',
                onSelected: _consentSheet,
                itemBuilder: (_) => [
                  const PopupMenuItem(value: 'granted', child: Text('سجّل موافقة')),
                  const PopupMenuItem(value: 'denied', child: Text('سجّل رفض / ألغِ الموافقة')),
                  if (c.status != 'unknown')
                    const PopupMenuItem(value: 'unknown', child: Text('رجّعها غير محددة')),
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
                '${c.status == 'granted' ? ' • ${c.types.length} نوع' : ''}',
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
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: const Text('إيقاف المراسلات لهذا المشترك'),
              subtitle: const Text('يلغي الرسائل المعلّقة وما ينرسل له شي لحد ما ترجعها'),
              value: stopped,
              onChanged: (v) => m.setStopped(id, v),
            ),
            const Divider(),
            Row(children: [
              const Expanded(
                  child: Text('سجل التواصل', style: TextStyle(fontWeight: FontWeight.w800))),
              if (m.configured)
                TextButton(
                  onPressed: _loadingServer ? null : _loadServer,
                  child: Text(_loadingServer ? 'جاري...' : 'من السيرفر'),
                ),
            ]),
            if (log.isEmpty && (_server == null || _server!.isEmpty))
              Text('ماكو تواصل مسجّل بعد', style: TextStyle(color: cs.onSurfaceVariant)),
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
                  child: Text(_all ? 'أقل' : 'عرض الكل (${log.length})')),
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
                title: const Text('تاريخ الموافقة', style: TextStyle(fontSize: 14)),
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
