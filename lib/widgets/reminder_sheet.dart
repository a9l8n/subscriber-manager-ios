import 'package:flutter/material.dart';
import '../core/i18n.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/subscriber.dart';
import '../services/message_templates.dart';
import '../services/messaging/milano_connect.dart';
import '../services/reminder_flow.dart';
import '../services/reminder_log.dart';

/// «دز تذكير»: نافذة التذكير للمشترك نفسه.
/// 1) قالب مناسب لحالته 2) مراجعة الرسالة وتعديلها 3) فتح واتساب 4) سؤال تأكيد الإرسال
/// 5) تسجيل التذكير بسجل المشترك فقط بعد تأكيد المستخدم (فتح واتساب وحده ليس إرسالاً).
/// يرجع true إذا أكّد المستخدم الإرسال وسُجّل التذكير.
Future<bool> showReminderSheet(
  BuildContext context, {
  required Subscriber sub,
  String? templateKey,
  Future<void> Function()? ensurePhone,
  DateTime? now,
  bool Function(String template)? stillEligible,
}) async {
  if (ensurePhone != null) await ensurePhone();
  if (!context.mounted) return false;
  final phone = ReminderFlow.normalizePhone(sub.phone);
  if (phone == null) {
    await showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(Tr.t('ماكو رقم هاتف')),
        content: const Text(
            'هذا المشترك ما عنده رقم هاتف محفوظ، ما نكدر نفتح واتساب. ضيف الرقم من تعديل بيانات المشترك.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(c), child: Text(Tr.t('تمام')))
        ],
      ),
    );
    return false;
  }
  final res = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (c) => _ReminderBody(
        sub: sub,
        phone: phone,
        templateKey: templateKey,
        now: now,
        stillEligible: stillEligible),
  );
  return res == true;
}

String reminderTemplateFor(Subscriber s) => s.debt > 0
    ? MessageTemplates.debtReminder
    : MessageTemplates.expiryReminder;

class _ReminderBody extends StatefulWidget {
  const _ReminderBody(
      {required this.sub,
      required this.phone,
      this.templateKey,
      this.now,
      this.stillEligible});
  final Subscriber sub;
  final String phone;
  final String? templateKey;
  final DateTime? now;
  final bool Function(String template)? stillEligible;

  @override
  State<_ReminderBody> createState() => _ReminderBodyState();
}

class _ReminderBodyState extends State<_ReminderBody> {
  late String _key = widget.templateKey ?? reminderTemplateFor(widget.sub);
  late final TextEditingController _text =
      TextEditingController(text: _render(_key));
  bool _launched = false;
  bool _force = false;
  String? _error;

  DateTime get _now => widget.now ?? DateTime.now();

  String _render(String key) {
    final item = widget.sub;
    String d(DateTime x) => DateFormat('yyyy/MM/dd', 'en').format(x);
    final days = item.daysLeft;
    return MessageTemplates.render(
      key,
      name: item.name,
      phone: item.phone,
      startDate: d(item.start),
      endDate: d(item.end),
      remaining:
          days < 0 || item.status == SubStatus.expired ? 'منتهي' : Tr.p('{0} يوم', [days]),
      days: days,
      debt: item.debt,
      subscriptionAmount: item.price,
      amount: item.debt,
    );
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _open() async {
    if (widget.stillEligible?.call(_key) == false) {
      setState(() => _error = 'أهلية التذكير تغيّرت. ارجع وحدّث البيانات.');
      return;
    }
    final ok = await launchUrl(
      Uri.https('wa.me', '/${widget.phone}', {'text': _text.text}),
      mode: LaunchMode.externalApplication,
    );
    if (!mounted) return;
    setState(() {
      _launched = ok;
      _error = ok ? null : 'ما نجح فتح واتساب على هذا الجهاز';
    });
  }

  /// نوع الحدث المقابل بالنظام الجديد (MILANO Connect).
  String get _milanoType {
    if (_key == MessageTemplates.debtReminder) return 'debtReminder';
    final d = widget.sub.daysLeft;
    if (widget.sub.status == SubStatus.expired || d < 0) return 'afterExpiry';
    return d >= 3
        ? 'expiry3d'
        : d >= 1
            ? 'expiry1d'
            : 'expiryDay';
  }

  bool get _milanoReady {
    final m = MilanoConnect.i;
    return m.ready && m.canSendViaServer(widget.sub.id, _milanoType);
  }

  /// عبر MILANO Connect: «آخر تذكير» ما يتحدث هسه — يتحدث بس لمن يثبت السيرفر الإرسال.
  Future<void> _viaServer() async {
    final e = await MilanoConnect.i
        .sendViaServer(widget.sub.id, _milanoType, _text.text);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(e ??
            'انحط بطابور MILANO Connect — «آخر تذكير» يتحدث بعد ما يثبت الإرسال')));
    if (e == null) Navigator.pop(context, false);
  }

  Future<void> _confirmSent() async {
    await ReminderLog.record(widget.sub.id);
    if (mounted) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final last = ReminderLog.lastAt(widget.sub.id);
    final today = ReminderFlow.sentToday(last, _now);
    final blocked = today && !_force;
    return Padding(
      padding: EdgeInsets.fromLTRB(
          16, 0, 16, 16 + MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(children: [
              const Icon(Icons.notifications_active_outlined, size: 20),
              const SizedBox(width: 8),
              Expanded(
                  child: Text(Tr.p('دز تذكير — {0}', [widget.sub.name]),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 16, fontWeight: FontWeight.w800))),
            ]),
            const SizedBox(height: 4),
            Text(ReminderFlow.statusLabel(last, _now),
                key: const ValueKey('reminder-status'),
                style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
            const SizedBox(height: 10),
            Wrap(spacing: 8, children: [
              for (final e in const {
                MessageTemplates.expiryReminder: 'تذكير انتهاء',
                MessageTemplates.debtReminder: 'تذكير دين',
              }.entries)
                ChoiceChip(
                  key: ValueKey('tpl-${e.key}'),
                  label: Text(e.value),
                  selected: _key == e.key,
                  onSelected: _launched
                      ? null
                      : (_) => setState(() {
                            _key = e.key;
                            _text.text = _render(e.key);
                          }),
                ),
            ]),
            const SizedBox(height: 10),
            TextField(
              key: const ValueKey('reminder-text'),
              controller: _text,
              minLines: 4,
              maxLines: 9,
              enabled: !_launched,
              decoration: InputDecoration(
                  border: OutlineInputBorder(),
                  labelText: Tr.t('نص الرسالة (تكدر تعدّله)')),
            ),
            if (today)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Row(children: [
                  Expanded(
                      child: Text(
                          'انذكّر اليوم قبل شوية. لا ترسل تذكير مكرر إلا إذا تريد.',
                          style: TextStyle(
                              fontSize: 12, color: cs.onSurfaceVariant))),
                  Switch(
                      key: const ValueKey('reminder-force'),
                      value: _force,
                      onChanged:
                          _launched ? null : (v) => setState(() => _force = v)),
                ]),
              ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(_error!, style: TextStyle(color: cs.error)),
              ),
            const SizedBox(height: 12),
            if (!_launched)
              FilledButton.icon(
                key: const ValueKey('reminder-open'),
                onPressed: blocked ? null : _open,
                icon: const Icon(Icons.chat_rounded),
                label: Text(blocked ? 'انذكّر اليوم' : 'افتح واتساب'),
              ),
            if (!_launched && _milanoReady)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: OutlinedButton.icon(
                  key: const ValueKey('reminder-milano'),
                  onPressed: blocked ? null : _viaServer,
                  icon: const Icon(Icons.send_rounded),
                  label: Text(Tr.t('أرسل عبر MILANO Connect')),
                ),
              ),
            if (_launched) ...[
              Text(Tr.t('انرسلت الرسالة فعلاً؟'),
                  textAlign: TextAlign.center,
                  style: TextStyle(fontWeight: FontWeight.w800)),
              const SizedBox(height: 6),
              Row(children: [
                Expanded(
                    child: FilledButton(
                        key: const ValueKey('reminder-sent'),
                        onPressed: _confirmSent,
                        child: Text(Tr.t('إي، انرسلت')))),
                const SizedBox(width: 8),
                Expanded(
                    child: OutlinedButton(
                        key: const ValueKey('reminder-notsent'),
                        onPressed: () => setState(() => _launched = false),
                        child: Text(Tr.t('لا، ما انرسلت')))),
              ]),
            ],
          ],
        ),
      ),
    );
  }
}
