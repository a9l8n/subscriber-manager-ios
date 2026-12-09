import '../widgets/debt_retry.dart';
import '../core/i18n.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import '../services/messaging/milano_connect.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:url_launcher/url_launcher.dart';

import '../models/subscriber.dart';
import '../services/app_state.dart';
import '../services/message_templates.dart';
import '../services/local_auth.dart';
import '../widgets/add_debt_dialog.dart';
import '../widgets/fx.dart';

/// مراجعة التفعيلات التي تمت من خارج التطبيق (مثل متصفح أو تطبيق آخر).
class ExternalActivationsScreen extends StatefulWidget {
  const ExternalActivationsScreen({super.key});

  @override
  State<ExternalActivationsScreen> createState() => _ExternalActivationsScreenState();
}

class _ExternalActivationsScreenState extends State<ExternalActivationsScreen> {
  final _confirming = <String>{};

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: AppState.i,
        builder: (context, _) {
          final items = AppState.i.pendingExternal;
          final on = AppState.i.settings['notifyOnRenewal'] != false;
          return Scaffold(
            appBar: AppBar(title: Text(Tr.t('تفعيلات خارجية — مراجعة'))),
            body: ListView(
              padding: const EdgeInsets.all(14),
              children: [
                Card(
                  color: const Color(0xFF2FB36B).withOpacity(.10),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(18),
                    side: const BorderSide(color: Color(0xFF2FB36B), width: 1.5),
                  ),
                  child: SwitchListTile(
                    value: on,
                    onChanged: (v) =>
                        AppState.i.setSetting('notifyOnRenewal', v),
                    secondary: const Icon(Icons.chat_rounded,
                        color: Color(0xFF2FB36B)),
                    title: Text(Tr.t('إرسال رسالة التجديد عبر واتساب'),
                        style: TextStyle(fontWeight: FontWeight.w800)),
                    subtitle: Text(on
                        ? 'مفعّل — يفتح واتساب برسالة جاهزة عند كل تأكيد'
                        : 'متوقف'),
                  ),
                ),
                const SizedBox(height: 10),
                if (items.isEmpty)
                  Padding(
                    padding: EdgeInsets.only(top: 80),
                    child: Center(child: Text(Tr.t('ماكو تفعيلات خارجية للمراجعة'))),
                  ),
                for (final item in items) _card(context, item),
              ],
            ),
          );
        },
      );

  static DateTime? _d(Object? v) => DateTime.tryParse('$v');

  Widget _card(BuildContext context, Map<String, dynamic> item) {
    final sub = Subscriber.fromPortal(item);
    final busy = _confirming.contains(sub.portalId);
    final old = _d(item['_oldExpires']);
    final now = _d(item['expires']);
    final fmt = DateFormat('yyyy/MM/dd', 'en');
    final diff = (old != null && now != null) ? now.difference(old).inDays : 0;
    final colors = Theme.of(context).colorScheme;
    const orange = Color(0xFFF2A03D);
    Widget dateBox(String label, DateTime? d) => Expanded(
          child: Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: colors.surfaceContainerHighest.withOpacity(.5),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(children: [
              Text(label,
                  style:
                      TextStyle(fontSize: 11, color: colors.onSurfaceVariant)),
              const SizedBox(height: 4),
              Text(d == null ? '—' : fmt.format(d),
                  style: const TextStyle(
                      fontSize: 16, fontWeight: FontWeight.w800)),
            ]),
          ),
        );
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: FadeSlideIn(
        child: Card(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: BorderSide(color: orange.withOpacity(.6)),
          ),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(children: [
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: orange.withOpacity(.15),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(Tr.p('فرق {0} يوم', [diff]),
                        style: const TextStyle(
                            color: orange, fontWeight: FontWeight.w800)),
                  ),
                  const Spacer(),
                  Flexible(
                    child: Text(sub.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 16, fontWeight: FontWeight.w800)),
                  ),
                  const SizedBox(width: 6),
                  const Icon(Icons.cell_tower_rounded, color: orange),
                ]),
                const SizedBox(height: 8),
                Text(Tr.p('الهاتف: {0}', [sub.phone.isEmpty ? '—' : sub.phone])),
                Text(Tr.p('الباقة: {0}', [sub.planType])),
                const SizedBox(height: 10),
                Row(children: [
                  dateBox('التاريخ الحالي (السيرفر)', now),
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 8),
                    child: Icon(Icons.arrow_back_rounded, color: orange),
                  ),
                  dateBox('التاريخ السابق (محلياً)', old),
                ]),
                const SizedBox(height: 12),
                Row(children: [
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: busy ? null :
                          () => _confirm(context, item, sub, debt: true),
                      icon: const Icon(Icons.add_card_rounded),
                      label: Text(Tr.t('تأكيد وإضافة دين')),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: busy ? null : () =>
                          _confirm(context, item, sub, debt: false),
                      icon: const Icon(Icons.check_rounded),
                      label: Text(Tr.t('تأكيد بلا دين')),
                    ),
                  ),
                ]),
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    onPressed: busy ? null : () => _confirm(context, item, sub,
                        debt: false, company: true),
                    icon: const Icon(Icons.business_rounded),
                    label: Text(Tr.t('مفعّل من الشركة (بلا حساب فلوس)')),
                  ),
                ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    onPressed: busy ? null : () => AppState.i
                        .resolveExternal('${item['self']['id']}'),
                    child: Text(Tr.t('تجاهل')),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _confirm(BuildContext context, Map<String, dynamic> item,
      Subscriber sub,
      {required bool debt, bool company = false}) async {
    final id = '${item['self']['id']}';
    if (!_confirming.add(id)) return;
    setState(() {});
    try {
      await _saveConfirmation(context, item, sub, id, debt: debt, company: company);
    } finally {
      _confirming.remove(id);
      if (mounted) setState(() {});
    }
  }

  Future<void> _saveConfirmation(BuildContext context,
      Map<String, dynamic> item, Subscriber sub, String id,
      {required bool debt, required bool company}) async {
    final collector =
        '${AppState.i.settings['agentDisplayName'] ?? LocalAuthService.instance.username ?? ''}'
            .trim();
    double amount;
    var note = '';
    final previousDebt = AppState.i.debtFor(id, username: sub.username);
    if (debt) {
      final r = await showAddDebtDialog(context, previousDebt);
      if (r == null || !context.mounted) return;
      amount = r.amount;
      note = r.note;
    } else {
      final price = item['localPrice'];
      amount = price is num ? price.toDouble() : 0;
    }
    if (company) {
      amount = 0;
      await AppState.i.resolveExternal(id);
    } else {
      final saved = await saveConfirmedFinanceOperation(context,
          () => AppState.i.confirmExternalActivation(
        subscription: item,
        onDebt: debt,
        amount: amount,
        note: note,
        receivedFrom: sub.name,
        collectedBy: collector,
      ));
      if (!saved) return;
      // أرقام العملية المؤكدة بعد نجاح حفظ الحركة المالية: رسالة MILANO التلقائية
      // تقرأ منها المبلغ والدين الصحيحين بدل الصفر أو التخمين.
      final listed = item['localPrice'];
      final price = listed is num && listed > 0 ? listed.toDouble() : sub.price;
      MilanoConnect.i.noteOperation(id,
          type: 'activation',
          paidAmount: debt ? 0 : amount,
          subscriptionAmount: price,
          previousDebt: debt ? previousDebt : null,
          addedDebt: debt ? amount : null);
    }
    if (!context.mounted) return;
    unawaited(showSuccessCheck(
        context,
        company ? 'تم التأكيد بلا حساب' : debt ? 'تم تسجيل الدين' : 'تم تسجيل الدفعة',
        amount: amount > 0 ? amount : null));
    if (company) return;
    if (AppState.i.settings['notifyOnRenewal'] == false) return;
    var phone = sub.phone.replaceAll(RegExp(r'\D'), '');
    if (phone.startsWith('0')) phone = '964${phone.substring(1)}';
    if (phone.length < 8) return;
    String d(DateTime x) => DateFormat('yyyy/MM/dd', 'en').format(x);
    // سعر الاشتراك الحقيقي (السعر المحلي للباقة)، والمبلغ الواصل الفعلي: صفر بالدين
    final price = item['localPrice'] is num && (item['localPrice'] as num) > 0
        ? (item['localPrice'] as num).toDouble()
        : sub.price;
    final text = MessageTemplates.render(
      MessageTemplates.externalActivation,
      name: sub.name,
      phone: sub.phone,
      startDate: d(sub.periodBegin),
      endDate: d(sub.periodEnd),
      remaining: sub.status == SubStatus.expired ? 'منتهي' : Tr.p('{0} يوم', [sub.daysLeft]),
      days: sub.daysLeft,
      // الدين من البيانات المحلية بعد الحفظ (وليس من نسخة قديمة أو 0)
      debt: AppState.i.debtFor(id, username: sub.username),
      totalDebt: AppState.i.debtFor(id, username: sub.username),
      previousDebt: debt ? previousDebt : null,
      addedDebt: debt ? amount : null,
      amount: amount,
      subscriptionAmount: price,
      unpaid: debt,
      paidAmount: debt ? 0 : amount,
      eventType: 'activation',
    );
    await launchUrl(
      Uri.parse('https://wa.me/$phone?text=${Uri.encodeComponent(text)}'),
      mode: LaunchMode.externalApplication,
    );
  }
}
