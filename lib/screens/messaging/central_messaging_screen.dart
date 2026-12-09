import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';

import '../../core/i18n.dart';
import '../../core/user_error.dart';
import '../../services/app_state.dart';
import '../../services/central/central_bootstrap.dart';
import '../../services/central/central_workspace.dart';
import '../../services/finance/finance_ids.dart';
import '../../widgets/zeus_kit.dart';
import '../central_connect_screen.dart';

/// واتساب والإشعارات: الإرسال يتم من السيرفر المركزي فقط.
/// قرار المالك (V8): الإرسال تلقائي وحصراً من السيرفر المركزي على حاسبة Windows.
/// - الموبايل: مراقبة فقط (حالة الخدمة والطابور) بلا إرسال يدوي ولا إيقاف طارئ.
/// - لوحة Windows (مضيف السيرفر): تحكم كامل بالطابور والإيقاف الطارئ.
class CentralMessagingScreen extends StatefulWidget {
  const CentralMessagingScreen({super.key, this.workspace, this.manage});
  final CentralWorkspace? workspace;

  /// null = تلقائي: التحكم فقط على Windows.
  final bool? manage;
  bool get canManage => manage ?? (!kIsWeb && Platform.isWindows);

  @override
  State<CentralMessagingScreen> createState() => _CentralMessagingScreenState();
}

class _CentralMessagingScreenState extends State<CentralMessagingScreen> {
  CentralMessaging? _m;
  late Future<(Map<String, dynamic>, Map<String, dynamic>)> _data;

  @override
  void initState() {
    super.initState();
    final space = widget.workspace ??
        (CentralBootstrap.instance.repos == null || !AppState.i.centralMode
            ? null
            : CentralWorkspace(CentralBootstrap.instance.repos!));
    _m = space == null ? null : CentralMessaging(space);
    _data = _load();
  }

  Future<(Map<String, dynamic>, Map<String, dynamic>)> _load() async {
    final m = _m;
    if (m == null) return (const <String, dynamic>{}, const <String, dynamic>{});
    return (await m.state(), await m.outbox());
  }

  void _reload() => setState(() => _data = _load());

  void _toast(String msg) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        content: Text(msg)));

  Future<void> _do(Future<void> Function() op, String ok) async {
    try {
      await op();
      if (mounted) _toast(ok);
      _reload();
    } catch (e) {
      if (mounted) _toast(userError(e));
    }
  }

  String _kind(String k) => switch (k) {
        'debt_reminder' => Tr.t('تذكير دين'),
        'renewal' => Tr.t('تجديد اشتراك'),
        'receipt' => Tr.t('وصل استلام'),
        'free' => Tr.t('رسالة حرة'),
        _ => k,
      };

  (String, Color, IconData) _status(ZTone t, String s) => switch (s) {
        'queued' || 'pending' => (Tr.t('بانتظار الإرسال'), t.info, Icons.schedule_rounded),
        'sent' => (Tr.t('أُرسلت'), t.ok, Icons.check_circle_outline_rounded),
        'failed' => (Tr.t('فشلت'), t.bad, Icons.error_outline_rounded),
        'cancelled' => (Tr.t('أُلغيت'), t.muted, Icons.block_rounded),
        'sending' => (Tr.t('قيد الإرسال'), t.info, Icons.send_rounded),
        'held' => (Tr.t('موقوفة مؤقتاً'), t.warn, Icons.pause_circle_outline_rounded),
        'needs_review' => (Tr.t('تحتاج مراجعة'), t.warn, Icons.rule_rounded),
        'expired' => (Tr.t('منتهية الصلاحية'), t.muted, Icons.timer_off_outlined),
        _ => (Tr.t('حالة غير معروفة'), t.muted, Icons.help_outline_rounded),
      };

  /// أكواد الأعطال التقنية من السيرفر → نص عربي مفهوم (الكود الخام لا يُعرض).
  String _reason(String code) => switch (code) {
        'retry_limit' => Tr.t('استُنفدت محاولات الإرسال؛ تحتاج مراجعة.'),
        'interrupted' => Tr.t('انقطع الإرسال قبل التأكد من النتيجة؛ لن تُعاد تلقائياً منعاً للتكرار.'),
        'invalid_payload' => Tr.t('محتوى الرسالة غير صالح.'),
        'phone_mismatch' => Tr.t('رقم الهاتف لا يطابق المشترك.'),
        'dispatch_enabled' || 'dispatch_disabled' => Tr.t('الإرسال متوقف من إعدادات السيرفر.'),
        'write_fenced' || 'backup_role' => Tr.t('هذا السيرفر ليس الكاتب الرئيسي حالياً.'),
        'gateway_failed' => Tr.t('فشل الإرسال من بوابة الواتساب.'),
        'gateway_held' => Tr.t('بوابة الواتساب أوقفت الرسالة مؤقتاً.'),
        'gateway_unknown' => Tr.t('نتيجة الإرسال غير مؤكدة؛ تحتاج مراجعة.'),
        'gateway_cancelled' => Tr.t('أُلغيت الرسالة في بوابة الواتساب.'),
        'expired' => Tr.t('انتهت صلاحية الرسالة.'),
        '' => '',
        _ => Tr.t('تعذّر الإرسال (سبب تقني).'),
      };

  @override
  Widget build(BuildContext context) {
    final m = _m;
    final t = ZTone(context);
    return Scaffold(
      body: ZBackdrop(
        child: SafeArea(
          child: ZPage(
            maxWidth: 900,
            child: Column(children: [
              ZHeader(
                title: Tr.t('واتساب والإشعارات'),
                subtitle: Tr.t('الإرسال يتم من السيرفر المركزي'),
                leading: Navigator.of(context).canPop()
                    ? IconButton(icon: const Icon(Icons.arrow_back_rounded), onPressed: () => Navigator.of(context).maybePop())
                    : null,
                actions: [IconButton(tooltip: Tr.t('تحديث'), icon: const Icon(Icons.refresh_rounded), onPressed: m == null ? null : _reload)],
              ),
              Expanded(
                child: m == null
                    ? ZEmpty(
                        icon: Icons.cloud_off_rounded,
                        text: Tr.t('اربط الجهاز بالسيرفر المركزي أولاً.'),
                        action: ZButton(Tr.t('السيرفر المركزي'),
                            icon: Icons.link_rounded,
                            onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const CentralConnectScreen()))))
                    : Theme(
                        data: zForm(context),
                        child: FutureBuilder<(Map<String, dynamic>, Map<String, dynamic>)>(
                          future: _data,
                          builder: (c, s) {
                            if (s.connectionState != ConnectionState.done) {
                              return const Center(child: CircularProgressIndicator(strokeWidth: 3));
                            }
                            if (s.hasError) {
                              final e = s.error!;
                              return ZEmpty(
                                icon: Icons.cloud_off_rounded,
                                text: userError(e),
                                hint: Tr.t('تعذّر تحميل البيانات. الكتابة متوقفة حتى تتحدث البيانات.'),
                                action: ZButton(Tr.t('إعادة المحاولة'), icon: Icons.refresh_rounded, compact: true, onPressed: _reload),
                              );
                            }
                            final (state, outbox) = s.data!;
                            final stopped = state['emergencyStop'] != null && '${state['emergencyStop']}'.isNotEmpty && '${state['emergencyStop']}' != 'false';
                            final items = [for (final i in (outbox['items'] as List? ?? const [])) if (i is Map) Map<String, dynamic>.from(i)];
                            final pending = outbox['pending'] ?? items.length;
                            return ListView(padding: const EdgeInsets.fromLTRB(16, 6, 16, 28), children: [
                              ZCard(
                                hero: true,
                                padding: const EdgeInsets.all(18),
                                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                                  Row(children: [
                                    ZIconChip(stopped ? Icons.pause_circle_outline_rounded : Icons.forum_outlined, size: 48, color: stopped ? t.bad : t.ok),
                                    const SizedBox(width: 14),
                                    Expanded(child: ZStat(label: Tr.t('حالة الإرسال'), value: stopped ? Tr.t('متوقف') : Tr.t('يعمل'), color: stopped ? t.bad : t.ok)),
                                    ZStat(label: Tr.t('طابور الرسائل'), value: '$pending'),
                                  ]),
                                  const SizedBox(height: 14),
                                  if (widget.canManage)
                                    ZButton(stopped ? Tr.t('رفع الإيقاف الطارئ') : Tr.t('إيقاف طارئ'),
                                        primary: stopped,
                                        icon: stopped ? Icons.play_arrow_rounded : Icons.stop_circle_outlined,
                                        onPressed: () => _do(() async => m.emergencyStop({'active': !stopped, 'reason': 'app'}, key: FinanceIds.next()), Tr.t('تم')))
                                  else
                                    Row(children: [
                                      Icon(Icons.visibility_outlined, size: 18, color: t.muted),
                                      const SizedBox(width: 8),
                                      Expanded(child: Text(Tr.t('مراقبة فقط — الإرسال يتم تلقائياً من السيرفر على حاسبة Windows'), style: TextStyle(color: t.muted, fontSize: 12.5))),
                                    ]),
                                ]),
                              ),
                              ZSection(Tr.t('طابور الرسائل')),
                              if (items.isEmpty)
                                SizedBox(height: 220, child: ZEmpty(icon: Icons.mark_email_read_outlined, text: Tr.t('لا رسائل معلقة')))
                              else
                                LayoutBuilder(builder: (c, box) {
                                  final cols = box.maxWidth >= 720 ? 2 : 1;
                                  final w = (box.maxWidth - (cols - 1) * 12) / cols;
                                  return Wrap(spacing: 12, runSpacing: 12, children: [
                                    for (final i in items)
                                      SizedBox(
                                        width: w,
                                        child: Builder(builder: (c) {
                                          final (label, color, icon) = _status(t, '${i['status']}');
                                          final err = '${i['error'] ?? ''}';
                                          return ZCard(
                                            accentEdge: color,
                                            padding: const EdgeInsets.fromLTRB(16, 12, 10, 12),
                                            child: Row(children: [
                                              ZIconChip(icon, size: 40, color: color),
                                              const SizedBox(width: 12),
                                              Expanded(
                                                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                                  Text(_kind('${i['kind']}'), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                                                  const SizedBox(height: 4),
                                                  ZPill(label, color: color),
                                                  if (err.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 4), child: Text(_reason(err), maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(color: t.muted, fontSize: 11.5))),
                                                ]),
                                              ),
                                              if (widget.canManage) IconButton(tooltip: Tr.t('إرسال'), icon: Icon(Icons.send_rounded, color: t.accent), onPressed: () => _do(() async => m.send('${i['opId']}', key: FinanceIds.next()), Tr.t('تم الإرسال'))),
                                              if (widget.canManage) IconButton(tooltip: Tr.t('إلغاء'), icon: Icon(Icons.close_rounded, color: t.bad), onPressed: () => _do(() async => m.cancel('${i['opId']}', key: FinanceIds.next()), Tr.t('تم الإلغاء'))),
                                            ]),
                                          );
                                        }),
                                      ),
                                  ]);
                                }),
                            ]);
                          },
                        ),
                      ),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}
