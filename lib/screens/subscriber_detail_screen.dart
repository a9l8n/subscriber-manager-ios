import '../services/smart/debt_service_policy.dart';
import '../core/i18n.dart';
import '../services/messaging/operation_delivery.dart';
import '../services/notification_center.dart' show NotifType, NotifLink, NotifKind;
import '../services/debt_ops.dart';
import '../services/finance/finance_ids.dart';
import '../services/device_info.dart';
import '../widgets/debt_retry.dart';
import '../widgets/smart_amount_field.dart';
import '../services/finance/finance_engine.dart';
import '../services/net_probe.dart' show OnuSpec;
import '../services/smart/rx_sync.dart' show rxDeviceKey;
import '../widgets/blade_detail.dart';
import '../widgets/milano_subscriber_panel.dart';
import '../services/messaging/milano_connect.dart';
import '../core/semantic_colors.dart';
import '../core/status_palette.dart';
import '../services/smart/smart_engine.dart' show StatusKind;
import '../services/smart/signal_cache.dart';
import '../widgets/optical_radar.dart';
import '../widgets/service_control.dart';
import '../services/printing/print_docs.dart';
import 'print_preview_screen.dart';
import 'dart:async';
import 'dart:io' show Platform;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/subscriber.dart';
import '../services/app_state.dart';
import '../services/message_templates.dart';
import '../services/reminder_log.dart';
import '../services/ftth_api.dart';
import '../widgets/add_debt_dialog.dart';
import '../widgets/reminder_sheet.dart';
import '../widgets/direct_renew_dialog.dart';
import '../widgets/fx.dart';
import 'finance_detail_screen.dart';
import 'receipt_screen.dart';
import 'renew_webview_screen.dart';
import 'tabadul_payment_screen.dart';

class SubscriberDetailScreen extends StatefulWidget {
  final Subscriber sub;
  final ValueChanged<int>? onNavigate;
  final bool autoPayment;
  final bool autoRenew;
  final bool autoSuspendToggle;
  const SubscriberDetailScreen({
    super.key,
    required this.sub,
    this.onNavigate,
    this.autoPayment = false,
    this.autoRenew = false,
    this.autoSuspendToggle = false,
  });

  @override
  State<SubscriberDetailScreen> createState() => _SubscriberDetailScreenState();
}

class _SubscriberDetailScreenState extends State<SubscriberDetailScreen> {
  Map<String, dynamic>? _device;
  String? _ontStatus;
  double? _rxPower;
  bool _actionLoading = false;

  Subscriber get sub => widget.sub;
  Subscriber? _fresh; // بيانات المشترك بعد التجديد (تاريخ الانتهاء الجديد)

  /// يجلب بيانات المشترك الحديثة من البوابة بعد التجديد حتى تحمل الرسالة التاريخ الجديد.
  Future<void> _loadFreshAfterRenewal() async {
    final oldEnd = sub.end;
    for (var i = 0; i < 3; i++) {
      try {
        await AppState.i.refresh().timeout(const Duration(seconds: 20));
      } catch (_) {}
      for (final item in AppState.i.subs) {
        final self = item['self'];
        if (self is Map && '${self['id']}' == sub.portalId) {
          final f = Subscriber.fromPortal(item);
          if (f.end.isAfter(oldEnd)) {
            _fresh = f;
            return;
          }
        }
      }
      await Future.delayed(const Duration(seconds: 3));
    }
  }

  @override
  void initState() {
    super.initState();
    _refreshTechnical();
    _refreshSuspensionState();
    _refreshCustomerPhone();
    if (widget.autoPayment) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _payment();
      });
    } else if (widget.autoRenew) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _renewOrExtend();
      });
    } else if (widget.autoSuspendToggle) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _toggleSuspension(); // يعرض نافذة التأكيد الحالية قبل أي تنفيذ
      });
    }
  }

  String _findPhone(Object? value) {
    const phoneKeys = {
      'phone',
      'phonenumber',
      'mobile',
      'mobilenumber',
      'telephone',
      'telephonenumber',
      'contactnumber',
      'phones',
      'phonenumbers',
      'line',
    };
    if (value is Map) {
      for (final entry in value.entries) {
        final key = '${entry.key}'.toLowerCase().replaceAll('_', '');
        if (phoneKeys.contains(key)) {
          final phone = _findPhoneValue(entry.value);
          if (phone.isNotEmpty) return phone;
        }
      }
      for (final entry in value.entries) {
        if (entry.value is Map || entry.value is List) {
          final phone = _findPhone(entry.value);
          if (phone.isNotEmpty) return phone;
        }
      }
    } else if (value is List) {
      for (final item in value) {
        final phone = _findPhone(item);
        if (phone.isNotEmpty) return phone;
      }
    }
    return '';
  }

  String _findPhoneValue(Object? value) {
    if (value is Map) {
      for (final key in ['number', 'value', 'displayValue']) {
        final candidate = value[key];
        if (candidate != null && RegExp(r'\d{7,}').hasMatch('$candidate')) {
          return '$candidate'.trim();
        }
      }
      return _findPhone(value);
    }
    if (value is List) {
      for (final item in value) {
        final phone = _findPhoneValue(item);
        if (phone.isNotEmpty) return phone;
      }
      return '';
    }
    final phone = '${value ?? ''}'.trim();
    return RegExp(r'\d{7,}').hasMatch(phone) ? phone : '';
  }

  Future<void> _refreshCustomerPhone() async {
    if (cleanPhone(sub.phone).isNotEmpty ||
        sub.customerId.isEmpty ||
        sub.panelId == null) {
      return;
    }
    try {
      final customer = await AppState.i.api.customerDetails(sub.customerId);
      final phone = _findPhone(customer);
      if (phone.isEmpty || !mounted) return;
      sub.phone = phone;
      await AppState.i.savePortalCustomerPhone(
        portalSubscriptionId: sub.portalId,
        username: sub.username,
        name: sub.name,
        phone: phone,
      );
      if (mounted) setState(() {});
    } catch (_) {
      // The details remain usable when the portal does not return a phone.
    }
  }

  /// true = وصلت استجابة سليمة؛ false = فشل (تبقى القيم السابقة).
  Future<bool> _refreshTechnical() async {
    if (sub.panelId == null || sub.portalId.isEmpty) return false;
    try {
      final device = await AppState.i.api.deviceDetails(sub.portalId);
      final ont = sub.username.isEmpty
          ? null
          : await AppState.i.api.ontStatus(sub.username,
              source: 'detail',
              subId: sub.portalId,
              deviceKey: rxDeviceKey(device));
      if (ont != null) AppState.i.rxApplied({sub.username});
      if (!mounted) return false;
      _device = device;
      AppState.i.rememberDeviceInfo(sub.portalId, device);
      if (ont != null) {
        _ontStatus = ont.status;
        _rxPower = ont.rxPower;
      }
      setState(() {});
      return true;
    } catch (_) {
      // فشل التحديث التقني: تبقى القيم السابقة معروضة
      return false;
    }
  }

  Future<void> _refreshSuspensionState() async {
    if (sub.portalId.isEmpty || sub.customerId.isEmpty) return;
    try {
      final suspended = await AppState.i.api.subscriptionSuspended(
        sub.portalId,
        sub.customerId,
      );
      if (suspended == null || !mounted) return;
      await AppState.i.setSubscriptionSuspended(sub.portalId, suspended);
      if (mounted) setState(() => sub.suspended = suspended);
    } catch (_) {
      // Keep the last verified portal state if the status request is offline.
    }
  }

  Future<void> _disconnectSession() async {
    if (_actionLoading) return;
    if (sub.portalId.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content: Text(Tr.t('لا تتوفر بيانات ربط هذا المشترك بالبوابة.'))),
      );
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(Tr.t('قطع اتصال المشترك؟')),
        content: Text(Tr.t('راح تنقطع جلسته الحالية ويرجع يتصل تلقائياً.')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(Tr.t('إلغاء')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(Tr.t('قطع')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _actionLoading = true);
    try {
      await AppState.i.api.disconnectSubscription(sub.portalId);
      if (mounted) unawaited(showSuccessCheck(context, 'تم قطع الاتصال'));
    } on FtthApiException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(e.status == 401
                ? 'انتهت جلسة البوابة؛ أعد ربط حساب الوكيل.'
                : Tr.p('رفضت البوابة الطلب (HTTP {0}).', [e.status]))));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(Tr.t('ما نجح الاتصال ببوابة المشروع الوطني.'))));
      }
    } finally {
      if (mounted) setState(() => _actionLoading = false);
    }
  }

  Future<void> _toggleSuspension() async {
    if (_actionLoading) return;
    if (sub.portalId.isEmpty || sub.customerId.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content:
              Text(Tr.t('لا تتوفر بيانات ربط هذا المشترك ببوابة المشروع الوطني.')),
        ),
      );
      return;
    }
    final shouldSuspend = !sub.suspended;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title:
            Text(shouldSuspend ? 'إيقاف المشترك مؤقتاً؟' : 'استئناف المشترك؟'),
        content: Text(shouldSuspend
            ? 'راح ينرسل طلب إيقاف الاشتراك لبوابة المشروع الوطني.'
            : 'راح ينرسل طلب استئناف الاشتراك لبوابة المشروع الوطني.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(Tr.t('إلغاء')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(shouldSuspend ? 'إيقاف' : 'استئناف'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _actionLoading = true);
    var actionSent = false;
    try {
      final saved = AppState.i.settings[debtServiceStops];
      if (saved is Map && saved.containsKey(sub.portalId)) {
        final stops = Map<String, dynamic>.from(saved)..remove(sub.portalId);
        await AppState.i.setSetting(debtServiceStops, stops);
        if (!mounted) return;
      }
      if (shouldSuspend) {
        await AppState.i.api.suspendSubscription(sub.portalId);
      } else {
        await AppState.i.api.unsuspendSubscription(sub.portalId);
      }
      actionSent = true;
      final verifiedState = await AppState.i.api.subscriptionSuspended(
        sub.portalId,
        sub.customerId,
      );
      if (verifiedState == null) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'وصل الطلب للبوابة، لكن ما نجح تأكيد الحالة من الإجراءات المسموحة.',
              ),
            ),
          );
        }
        return;
      }
      await AppState.i
          .setSubscriptionSuspended(sub.portalId, verifiedState,
              logName: sub.name,
              confirmedOperationId: verifiedState == shouldSuspend ? FinanceIds.next() : null);
      if (!mounted) return;
      setState(() => sub.suspended = verifiedState);
      if (verifiedState == shouldSuspend) {
        unawaited(showSuccessCheck(
            context, verifiedState ? 'تم إيقاف المشترك مؤقتاً' : 'تم استئناف المشترك'));
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(verifiedState == shouldSuspend
              ? verifiedState
                  ? 'تم إيقاف المشترك مؤقتاً وتأكيد الحالة من البوابة.'
                  : 'تم استئناف المشترك وتأكيد الحالة من البوابة.'
              : verifiedState
                  ? 'حالة البوابة بعد الطلب: المشترك موقوف مؤقتاً.'
                  : 'حالة البوابة بعد الطلب: الاشتراك مستأنف.'),
        ),
      );
    } on FtthApiException catch (error) {
      if (!mounted) return;
      final message = actionSent
          ? 'أُرسل الطلب، لكن ما نجح تأكيد الحالة من البوابة.'
          : error.status == 401
              ? 'انتهت جلسة البوابة؛ أعد ربط حساب الوكيل.'
              : error.status == null
                  ? 'ما نجح الاتصال ببوابة المشروع الوطني.'
                  : Tr.p('رفضت البوابة الطلب (HTTP {0}).', [error.status]);
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(actionSent
              ? 'أُرسل الطلب، لكن ما نجح تأكيد الحالة من البوابة.'
              : 'ما نجح الاتصال ببوابة المشروع الوطني.'),
        ),
      );
    } finally {
      if (mounted) setState(() => _actionLoading = false);
    }
  }

  bool get _isExpired => sub.end.isBefore(DateTime.now());

  void _toast(String message) => ScaffoldMessenger.of(context)
      .showSnackBar(SnackBar(content: Text(message)));

  void _openPanel() {
    // الويندوز: لا يوجد WebView مدمج، فتُفتح اللوحة بالمتصفح
    if (Platform.isWindows) {
      launchUrl(Uri.parse('https://admin.ftth.iq'),
          mode: LaunchMode.externalApplication);
      return;
    }
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const RenewWebViewScreen()),
    );
  }

  /// دفع التجديد/التمديد ببطاقة عبر تبادل. تُرجع true فقط إذا تأكد التجديد من البوابة.
  /// لا يُسجَّل دين/واصل قبل هذا التأكد.
  Future<bool> _payWithTabadul(RenewQuote quote) async {
    String url;
    try {
      url = await AppState.i.api.startTabadul(quote);
    } on FtthApiException catch (e) {
      if (mounted) await _failedDialog(e.message, canOpenPanel: true);
      return false;
    } catch (_) {
      if (mounted) {
        await _failedDialog('ما نجح إنشاء طلب الدفع. لم يُخصم شيء.',
            canOpenPanel: true);
      }
      return false;
    }
    if (!mounted) return false;
    // علامة «تجديد داخلي» قبل الدفع حتى لا يُحسب التحديث التلقائي تفعيلاً خارجياً
    AppState.i.markInAppRenewal(sub.portalId);
    var reached = false;
    if (Platform.isWindows) {
      await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
      if (!mounted) return false;
      reached = await showDialog<bool>(
            context: context,
            barrierDismissible: false,
            builder: (_) => AlertDialog(
              title: Text(Tr.t('الدفع عبر تبادل')),
              content: Text(Tr.t('أكمل الدفع في المتصفح ثم اضغط «تحقق».')),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(context, false),
                    child: Text(Tr.t('إلغاء'))),
                FilledButton(
                    onPressed: () => Navigator.pop(context, true),
                    child: Text(Tr.t('تحقق'))),
              ],
            ),
          ) ??
          false;
    } else {
      reached = await Navigator.of(context).push<bool>(MaterialPageRoute(
            fullscreenDialog: true,
            builder: (_) => TabadulPaymentScreen(paymentUrl: url),
          )) ??
          false;
    }
    if (!mounted) return false;
    _fresh = null;
    await _loadFreshAfterRenewal();
    final ok = _fresh != null && _fresh!.end.isAfter(sub.end);
    if (!ok && mounted) {
      if (reached) {
        // الدفع تم لكن الشركة تتأخر بالتفعيل (5–10 دقائق): لا نسجّل شيئاً الآن،
        // وعند ظهور التفعيل يصلك إشعار «تفعيل خارجي» لتسجله دين أو مقبوض.
        AppState.i.unmarkInAppRenewal(sub.portalId);
        await showDialog<void>(
          context: context,
          builder: (_) => AlertDialog(
            title: Text(Tr.t('بانتظار تفعيل الشركة')),
            content: const Text(
                'تمّ الدفع، والتفعيل يتأخر عادةً 5–10 دقائق. لا تعيد الدفع. '
                'أول ما يتفعل يوصلك إشعار «تفعيل خارجي» وتسجله دين أو مقبوض.'),
            actions: [
              FilledButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text(Tr.t('تمام'))),
            ],
          ),
        );
      } else {
        await _failedDialog('لم يكتمل الدفع، ولم يتغير الاشتراك.',
            canOpenPanel: false);
      }
    }
    return ok;
  }

  /// زر واحد ذكي: المنتهي ← تجديد، الفعّال ← تمديد. السعر من اللوحة، والتنفيذ مرة واحدة.
  bool _renewing = false;

  Future<void> _renewOrExtend() async {
    if (_renewing) return;
    _renewing = true;
    try {
      await _confirmRenewOrExtend();
    } finally {
      _renewing = false;
    }
  }

  Future<void> _confirmRenewOrExtend() async {
    if (_actionLoading) return;
    if (sub.portalId.isEmpty || sub.customerId.isEmpty) {
      _toast('لا تتوفر بيانات ربط هذا المشترك ببوابة المشروع الوطني.');
      return;
    }
    final extend = !_isExpired;
    setState(() => _actionLoading = true);
    RenewQuote quote;
    try {
      quote = await AppState.i.api
          .changeQuote(sub.portalId, sub.customerId, extend: extend);
    } on FtthApiException catch (e) {
      if (!mounted) return;
      setState(() => _actionLoading = false);
      await _failedDialog(e.message, canOpenPanel: true);
      return;
    } catch (_) {
      if (!mounted) return;
      setState(() => _actionLoading = false);
      _toast('ما نجح جلب السعر من البوابة، تحقق من الاتصال.');
      return;
    }
    if (!mounted) return;
    setState(() => _actionLoading = false);

    final plans = await AppState.i.api.planVariants(sub.portalId);
    if (!mounted) return;
    final choice = await showDirectRenewDialog(
      context,
      quote: quote,
      name: sub.name,
      balance: AppState.i.balance,
      previousDebt: sub.debt,
      plans: plans,
      requote: (months, service) => AppState.i.api.changeQuote(
          sub.portalId, sub.customerId,
          extend: extend, months: months, service: service),
    );
    if (choice == null || !mounted) return;
    final payment = choice.payment;
    quote = choice.quote;

    setState(() => _actionLoading = true);
    final verb = extend ? 'تمديد' : 'تجديد';
    final opStamp = DateTime.now().microsecondsSinceEpoch;
    final note = Tr.p('استحقاق {0} FTTH — {1}', [verb, quote.planName]);
    final opId = 'ren|${sub.portalId}|$opStamp';
    // نية محفوظة قبل التفعيل: إن انقطع الاتصال/أُغلق التطبيق بعد نجاحه يُسجَّل الدين لاحقاً مرة واحدة
    try {
      await AppState.i.beginDebtIntent(
        opId: opId,
        id: sub.portalId,
        amount: quote.price,
        chargeNote: note,
        payNote: Tr.p('قبض {0} FTTH — {1}', [verb, quote.planName]),
        portalCost: choice.tabadul ? null : quote.total,
        paid: payment == RenewPayment.paid,
        username: sub.username,
        name: sub.name,
        endBefore: sub.end,
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _actionLoading = false);
      await _failedDialog(Tr.p('تعذّر حفظ عملية {0}: {1}', [verb, e]));
      return;
    }
    var sent = false;
    try {
      sent = true; // بعد هذه النقطة قد تكون العملية وصلت حتى لو انقطع الرد
      if (choice.tabadul) {
        if (!await _payWithTabadul(quote)) {
          // صفحة الدفع قد تُغلق قبل ورود التأكيد؛ تبقى النية حتى المراجعة.
          return;
        }
      } else {
        await AppState.i.api.renew(quote);
        AppState.i.markInAppRenewal(sub.portalId);
      }
      await AppState.i.confirmDebtIntent(opId);
      // التفعيل نجح هنا. تسجيل الدين عملية مستقلة بمعرّف ثابت: إن فشل الحفظ تُعاد
      // محاولته فقط (بلا تفعيل ولا خصم ولا دين مكرر).
      if (!mounted) return;
      final debtRes = await runDebtWithRetry(
        context,
        () => AppState.i.recordActivationCharge(
          sub.portalId,
          quote.price,
          username: sub.username,
          chargeNote: note,
          payNote: Tr.p('قبض {0} FTTH — {1}', [verb, quote.planName]),
          portalCost: choice.tabadul ? null : quote.total,
          paid: payment == RenewPayment.paid,
          opId: opId,
        ),
      );
      if (debtRes == null) {
        // أُجّل حفظ الدين: التفعيل تمّ، ولا نرسل رسالة بأرقام غير مكتملة
        unawaited(AppState.i.refresh());
        return;
      }
      await AppState.i.finishDebtIntent(opId);
      sub.debt = debtRes.total;
      AppState.i.logActivity(Tr.p('نجح {0} الاشتراك', [verb]),
          '${sub.name} — ${quote.planName}',
          type: NotifType.finance,
          link: NotifLink(NotifKind.subscriber, sub.portalId),
          eventKey: 'renew:$opId');
      if (!mounted) return;
      unawaited(showSuccessCheck(context, Tr.p('تم {0} الاشتراك', [verb]),
          paid: payment == RenewPayment.paid, amount: quote.price));
      final paid = payment == RenewPayment.paid;
      // بيانات العملية المؤكدة لرسالة MILANO التلقائية (المبلغ الواصل الحقيقي، لا تخمين من الدين)
      MilanoConnect.i.noteOperation(_msgId,
          type: extend ? 'extension' : 'renewal',
          paidAmount: paid ? quote.price : 0,
          subscriptionAmount: quote.price,
          previousDebt: debtRes.previous,
          addedDebt: paid ? 0 : quote.price);
      if (_notify('notifyOnRenewal') &&
          !_milanoAuto([extend ? 'extension' : 'renewal'])) {
        await _loadFreshAfterRenewal();
        if (!mounted) return;
        await _openWhatsAppMessage(_tpl(
          extend
              ? MessageTemplates.subscriptionExtension
              : MessageTemplates.subscriptionRenewal,
          subscriptionAmount: quote.price,
          amount: quote.price,
          unpaid: !paid,
          res: debtRes,
          // المبلغ المستلم فعلاً: سعر الاشتراك بالواصل، وصفر بالدين أو التمديد المجاني
          paidAmount: paid ? quote.price : 0,
          eventType: extend ? 'extension' : 'renewal',
        ));
      } else {
        unawaited(AppState.i.refresh());
      }
    } on FtthApiException catch (e) {
      sent = !const {400, 401, 403, 404, 422}.contains(e.status);
      AppState.i.logActivity(
          sent ? Tr.p('نتيجة {0} الاشتراك غير مؤكدة', [verb]) : Tr.p('فشل {0} الاشتراك', [verb]),
          sent
              ? Tr.p('{0} — تحقق من اللوحة قبل إعادة المحاولة', [sub.name])
              : '${sub.name} — ${e.message}',
          type: NotifType.finance,
          link: NotifLink(NotifKind.subscriber, sub.portalId),
          eventKey: 'renewfail:$opId');
      if (!mounted) return;
      if (!sent) await AppState.i.finishDebtIntent(opId);
      await _failedDialog(
        sent
            ? 'لم يصل رد من البوابة. لا تُعد المحاولة قبل التحقق من اللوحة.'
            : e.message,
        canOpenPanel: true,
      );
    } on TimeoutException {
      if (!mounted) return;
      await _failedDialog(
        'انتهت مهلة الرد. قد تكون العملية نُفّذت: تحقق من اللوحة قبل إعادة المحاولة.',
        canOpenPanel: true,
      );
    } catch (_) {
      if (!mounted) return;
      await _failedDialog(
        sent
            ? 'ما نجح تأكيد النتيجة. تحقق من اللوحة قبل إعادة المحاولة.'
            : 'ما نجح تنفيذ العملية.',
        canOpenPanel: true,
      );
    } finally {
      if (mounted) setState(() => _actionLoading = false);
    }
  }

  Future<void> _failedDialog(String message, {bool canOpenPanel = false}) async {
    final open = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(Tr.t('لم تكتمل العملية')),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(Tr.t('إغلاق')),
          ),
          if (canOpenPanel)
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(Tr.t('فتح اللوحة')),
            ),
        ],
      ),
    );
    if (open == true && mounted) _openPanel();
  }

  String get _pk => sub.portalId.isEmpty ? sub.id : sub.portalId;

  Future<void> _debtPromise({double? remaining}) async {
    final cur = AppState.i.promiseFor(_pk);
    final days = await showModalBottomSheet<int>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(
              remaining != null
                  ? Tr.p('باقي {0} · وعد تسديد بعد كم يوم؟', [_money(remaining)])
                  : 'وعد تسديد بعد كم يوم؟',
              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
          if (cur != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(Tr.p('الوعد الحالي: {0}', [DateFormat('yyyy/MM/dd', 'en').format(cur)])),
            ),
          const SizedBox(height: 8),
          for (final d in const [3, 7, 10, 14])
            ListTile(
              leading: const Icon(Icons.event_available_outlined),
              title: Text(Tr.p('بعد {0} أيام', [d])),
              onTap: () => Navigator.pop(ctx, d),
            ),
          if (cur != null)
            ListTile(
              leading: const Icon(Icons.event_busy_outlined),
              title: Text(Tr.t('إلغاء الوعد')),
              onTap: () => Navigator.pop(ctx, 0),
            ),
        ]),
      ),
    );
    if (days == null) return;
    if (days == 0) {
      await AppState.i.setPromise(_pk, sub.name, null);
    } else {
      await AppState.i.setPromise(
          _pk, sub.name, DateTime.now().add(Duration(days: days)));
    }
    if (mounted) setState(() {});
  }

  bool _editingDebt = false;

  Future<void> _addDebt() async {
    if (_editingDebt) return;
    _editingDebt = true;
    try {
      await _confirmAddDebt();
    } finally {
      _editingDebt = false;
    }
  }

  Future<void> _confirmAddDebt() async {
    final result = await showAddDebtDialog(context, sub.debt);
    if (result == null || !mounted) return;
    final opId = FinanceIds.next();
    if (!await saveConfirmedFinanceOperation(context, () => AppState.i.addDebt(
      sub.portalId.isEmpty ? sub.id : sub.portalId,
      result.amount,
      username: sub.username,
      note: result.note,
      opId: opId,
    ))) return;
    if (!mounted) return;
    setState(() => sub.debt = AppState.i.debtFor(_msgId, username: sub.username));
    await showSuccessCheck(context, 'تم تسجيل الدين');
    if (!mounted) return;
    if (!_notify('notifyOnDebt') || _milanoAuto(const ['debtAdded'])) return;
    final after = AppState.i.debtFor(_msgId, username: sub.username);
    await _openWhatsAppMessage(
      _tpl(MessageTemplates.debtAdded,
          amount: result.amount,
          res: DebtOpResult(after - result.amount, result.amount, after, true)),
    );
  }

  Future<void> _payment() async {
    if (_editingDebt) return;
    _editingDebt = true;
    try {
      await _confirmPayment();
    } finally {
      _editingDebt = false;
    }
  }

  Future<void> _confirmPayment() async {
    final controller = SmartAmountController(minimum: 1);
    final noteController = TextEditingController();
    final id = sub.portalId.isEmpty ? sub.id : sub.portalId;
    final expectedDebt = sub.debt;
    var sendMessage = AppState.i.settings['paymentSendWhatsApp'] != false;
    FinanceAccount? account;
    final result = await showSmartAmountDialog<(double, String, bool, FinanceAccount?)>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => Dialog(
          backgroundColor: Colors.transparent,
          insetPadding:
              const EdgeInsets.symmetric(horizontal: 26, vertical: 24),
          child: Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [Color(0xFF2F9847), Color(0xFF48A94D)],
              ),
              borderRadius: BorderRadius.circular(23),
              // تصميم خفيف (MONOLITH): ظل خفيف بدل التوهج الثقيل
              boxShadow: const [
                BoxShadow(
                    color: Color(0x22000000),
                    blurRadius: 10,
                    offset: Offset(0, 4)),
              ],
            ),
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(children: [
                    IconButton(
                      onPressed: () => Navigator.pop(dialogContext),
                      icon: const Icon(Icons.close, color: Colors.white),
                    ),
                    const Spacer(),
                    Text(Tr.t('تسديد دين'),
                        style: TextStyle(
                            color: Colors.white,
                            fontSize: 21,
                            fontWeight: FontWeight.bold)),
                  ]),
                  const Divider(color: Colors.white38),
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.all(18),
                    decoration: BoxDecoration(
                        color: Theme.of(context).colorScheme.surface,
                        borderRadius: BorderRadius.circular(17)),
                    child: Column(children: [
                      Text(Tr.t('الدين المستحق'),
                          style: TextStyle(
                              color: SemanticColors.of(context).ok,
                              fontSize: 18,
                              fontWeight: FontWeight.bold)),
                      const SizedBox(height: 8),
                      Text(NumberFormat('#,##0', 'en').format(sub.debt),
                          style: TextStyle(
                              color: SemanticColors.of(context).debt,
                              fontSize: 32,
                              fontWeight: FontWeight.w800)),
                    ]),
                  ),
                  const SizedBox(height: 12),
                  _paymentInput(
                    child: SmartAmountField(
                      controller: controller,
                      textAlign: TextAlign.right,
                      decoration: InputDecoration(
                        border: InputBorder.none,
                        labelText: Tr.t('المبلغ المراد تسديده'),
                        hintText: Tr.t('مثال: 35'),
                        prefixIcon: Icon(Icons.money_off_csred_outlined,
                            color: SemanticColors.of(context).ok),

                      ),
                    ),
                  ),
                  DropdownButtonFormField<FinanceAccount>(
                    decoration: InputDecoration(labelText: Tr.t('طريقة الدفع (اختياري)')),
                    items: [
                      DropdownMenuItem(child: Text(Tr.t('غير محددة'))),
                      for (final method in [FinanceAccount.cash, FinanceAccount.card, FinanceAccount.zainCash])
                        DropdownMenuItem(value: method, child: Text(method.label)),
                    ],
                    onChanged: (value) => setDialogState(() => account = value),
                  ),
                  const SizedBox(height: 10),
                  _paymentInput(
                    child: TextField(
                      controller: noteController,
                      textAlign: TextAlign.right,
                      decoration: InputDecoration(
                        border: InputBorder.none,
                        labelText: Tr.t('ملاحظات (اختياري)'),
                        prefixIcon: Icon(Icons.note_add_outlined,
                            color: SemanticColors.of(context).ok),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  _paymentInput(
                    child: SwitchListTile.adaptive(
                      contentPadding:
                          const EdgeInsets.symmetric(horizontal: 10),
                      value: sendMessage,
                      onChanged: (value) =>
                          setDialogState(() => sendMessage = value),
                      title: Text(Tr.t('إرسال الملاحظة مع رسالة واتساب'),
                          textAlign: TextAlign.right,
                          style: TextStyle(
                              color: SemanticColors.of(context).ok,
                              fontWeight: FontWeight.w600)),
                    ),
                  ),
                  const SizedBox(height: 14),
                  SizedBox(
                    height: 54,
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                          backgroundColor: Colors.white,
                          foregroundColor: const Color(0xFF318747),
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(15))),
                      onPressed: () {
                        if (ModalRoute.of(dialogContext)?.isCurrent != true) return;
                        final parsed = controller.amount;
                        if (parsed == null || parsed <= 0) {
                          ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                  content: Text(Tr.t('أدخل مبلغاً صحيحاً'))));
                          return;
                        }
                        Navigator.pop(dialogContext, (
                          parsed,
                          noteController.text.trim(),
                          sendMessage, account
                        ));
                      },
                      child: Text(Tr.t('تسديد'),
                          style: TextStyle(
                              fontWeight: FontWeight.bold, fontSize: 17)),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    controller.dispose();
    noteController.dispose();
    if (result == null || !mounted) return;
    final opId = FinanceIds.next();
    if (!await saveConfirmedFinanceOperation(context, () => AppState.i.addPayment(
      id,
      result.$1,
      username: sub.username,
      note: result.$2.isEmpty ? 'تسديد' : result.$2,
      opId: opId,
      expectedDebt: expectedDebt,
      extra: {if (result.$4 != null) 'fundingAccount': result.$4!.name},
    ))) return;
    try {
      await AppState.i.setSetting('paymentSendWhatsApp', result.$3);
    } catch (_) {} // تفضيل مستقل عن الدفعة التي حُفظت بالفعل.
    if (!mounted) return;
    setState(() => sub.debt = AppState.i.debtFor(id, username: sub.username));
    await showSuccessCheck(context, Tr.p('تم تسديد {0}', [_money(result.$1)]));
    if (!mounted) return;
    // وصل التسديد: قراءة فقط من الدفعة المحفوظة؛ لا يُنشئ أي حركة مالية.
    final payDoc = PrintDocs.debtPayment(
        number: opId.length > 8 ? opId.substring(opId.length - 8).toUpperCase() : opId,
        date: DateTime.now(),
        subscriber: sub.name,
        paid: result.$1,
        remaining: sub.debt,
        phone: sub.phone);
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
          content: Text(Tr.t('تم تسجيل التسديد')),
          action: SnackBarAction(label: Tr.t('طباعة الوصل'), onPressed: () => PrintPreviewScreen.open(context, payDoc))));
    if (sub.debt > 0.5) {
      await _debtPromise(remaining: sub.debt);
      if (!mounted) return;
    } else if (sub.suspended || AppState.i.subscriptionSuspended(_pk)) {
      final resume = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(Tr.t('تشغّله هسه؟')),
          content: Text(Tr.t('سُدّد دينه بالكامل وهو معلّق.')),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(Tr.t('لاحقاً'))),
            FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(Tr.t('شغّله'))),
          ],
        ),
      );
      if (resume == true && mounted) await _toggleSuspension();
      if (!mounted) return;
    }
    if (result.$3 && _notify('notifyOnPayment') && !_milanoAuto(const ['debtPartial', 'debtPaid'])) {
      final note = result.$2.isEmpty ? '' : Tr.p('\nملاحظة: {0}', [result.$2]);
      await _openWhatsAppMessage(
        _tpl(MessageTemplates.debtPayment,
                amount: result.$1, paidAmount: result.$1) +
            note,
      );
    }
  }

  PopupMenuItem<String> _menuItem(String v, IconData i, String t) =>
      PopupMenuItem<String>(
        value: v,
        child: Row(children: [
          Icon(i, size: 20),
          const SizedBox(width: 10),
          Text(t),
        ]),
      );

  Widget _bigBtn(String label, IconData icon, Color color, VoidCallback onTap,
          {bool filled = false}) =>
      Material(
        color: filled ? color : color.withOpacity(.12),
        borderRadius: BorderRadius.circular(15),
        child: InkWell(
          borderRadius: BorderRadius.circular(15),
          onTap: _actionLoading ? null : onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 14),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: 20, color: filled ? (ThemeData.estimateBrightnessForColor(color) == Brightness.dark ? Colors.white : Colors.black87) : color),
                if (label.isNotEmpty) ...[
                  const SizedBox(width: 6),
                  // العنوان الأطول («مدّد الاشتراك») يتقلّص بدل أن يطفح على الشاشات الضيقة وخط ×1.4
                  Flexible(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(label,
                          maxLines: 1,
                          style: TextStyle(
                              color: filled ? (ThemeData.estimateBrightnessForColor(color) == Brightness.dark ? Colors.white : Colors.black87) : color,
                              fontWeight: FontWeight.w800,
                              fontSize: 15)),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      );

  Widget _paymentInput({required Widget child}) => Container(
        decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.surface,
            borderRadius: BorderRadius.circular(15)),
        child: child,
      );

  String _tpl(
    String key, {
    double amount = 0,
    double? subscriptionAmount,
    bool unpaid = false,
    DebtOpResult? res,
    double? paidAmount,
    String? eventType,
  }) {
    // دين المشترك الآن من البيانات المحلية (أو من نتيجة العملية بعد حفظها)، لا من نسخة قديمة
    final live = res?.total ??
        (sub.portalId.isEmpty
            ? sub.debt
            : AppState.i.debtFor(sub.portalId, username: sub.username));
    return MessageTemplates.render(
        key,
        name: sub.name,
        phone: sub.phone,
        startDate: _waDate((_fresh ?? sub).periodBegin),
        endDate: _waDate((_fresh ?? sub).periodEnd),
        remaining: _waRemaining(),
        days: (_fresh ?? sub).daysLeft,
        debt: live,
        totalDebt: live,
        previousDebt: res?.previous,
        addedDebt: res?.added,
        amount: amount,
        subscriptionAmount: subscriptionAmount ?? sub.price,
        unpaid: unpaid,
        paidAmount: paidAmount,
        eventType: eventType,
      );
  }

  Future<void> _openWhatsAppMessage(String message) async {
    var phone = sub.phone.replaceAll(RegExp(r'\D'), '');
    if (phone.startsWith('0')) phone = '964${phone.substring(1)}';
    if (phone.length == 10 && phone.startsWith('7')) phone = '964$phone';
    if (phone.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text(Tr.t('حُفظت العملية، لكن ماكو رقم هاتف لفتح واتساب'))),
        );
      }
      return;
    }
    final uri = Uri.https('wa.me', '/$phone', {'text': message});
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } else if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(Tr.t('ما نجح فتح واتساب على هذا الجهاز'))),
      );
    }
  }

  String _date(DateTime date) =>
      DateFormat('yyyy/MM/dd  hh:mm a', 'en').format(date.toLocal());
  String _money(double amount) =>
      Tr.p('{0} د.ع', [NumberFormat('#,##0', 'ar').format(amount)]);

  /// إعدادات رسائل واتساب: إخفاء الوقت / الساعات.
  String _waDate(DateTime date) => AppState.i.settings['hideTimeInWhatsApp'] == true
      ? DateFormat('yyyy/MM/dd', 'en').format(date.toLocal())
      : _date(date);

  String _waRemaining() {
    if (AppState.i.settings['hideHoursInWhatsApp'] != true) return _remaining();
    final s = _fresh ?? sub;
    if (s.status == SubStatus.expired) return 'منتهي';
    final left = s.end.difference(DateTime.now());
    if (left.isNegative) return 'منتهي';
    return Tr.p('{0} يوم', [left.inDays]);
  }

  /// رسالة التأكيد يتولاها MILANO Connect تلقائياً (قاعدة تلقائية + موافقة المشترك على النوع)؟
  /// عندها ما نفتح واتساب يدوياً حتى ما تنرسل الرسالة مرتين.
  String get _msgId => sub.portalId.isEmpty ? sub.id : sub.portalId;

  bool _milanoAuto(List<String> types) {
    if (operationDelivery(AppState.i.settings) != OperationDelivery.legacy) return false;
    final m = MilanoConnect.i;
    if (!m.ready || !types.any((t) => m.handlesAutomatically(_msgId, t))) return false;
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(Tr.t('رسالة التأكيد راح تنرسل تلقائياً عبر MILANO Connect'))));
    }
    return true;
  }

  /// هل نرسل إشعار واتساب لهذا الحدث؟ (يحترم وضع «إيقاف» ومفتاح الحدث)
  bool _notify(String key, {bool dflt = true}) {
    final s = AppState.i.settings;
    if (!opensPhoneForOperation(s)) return false;
    final v = s[key];
    return v is bool ? v : dflt;
  }

  String _remaining() {
    final s = _fresh ?? sub;
    if (s.status == SubStatus.expired) return 'منتهي';
    final left = s.end.difference(DateTime.now());
    if (left.isNegative) return 'منتهي';
    return Tr.p('{0} يوم · {1} ساعة · {2} دقيقة', [left.inDays, left.inHours % 24, left.inMinutes % 60]);
  }

  // ===== حالة ONT وقراءة RX (فعلية فقط، ما نخترع قيمة) =====
  bool _techLoading = false;
  bool _techFailed = false;
  DateTime? _rxAt;

  SignalReading? get _cachedReading => sub.username.isEmpty
      ? null
      : SignalCache.of(sub.username);

  // المصدر الموحّد = الكاش (يحمل آخر قراءة صالحة ووقتها الفعلي)؛ قيمة الشاشة احتياط فقط.
  double? get _rx => _cachedReading?.rxDbm ?? _rxPower;
  DateTime? get _lastReadingAt =>
      _cachedReading != null && SignalCache.validRx(_cachedReading!.rxDbm)
          ? _cachedReading!.at
          : _rxAt;

  Future<void> _manualRefreshTechnical() async {
    if (_techLoading) return;
    setState(() {
      _techLoading = true;
      _techFailed = false;
    });
    var ok = false;
    try {
      ok = await _refreshTechnical();
      if (ok && (_rxPower != null || _ontStatus != null)) _rxAt = DateTime.now();
    } finally {
      // الفشل لا يمسح آخر قراءة صالحة؛ نُظهر فقط أن التحديث فشل
      if (mounted) {
        setState(() {
          _techLoading = false;
          _techFailed = !ok;
        });
      }
    }
  }

  Future<void> _remind() async {
    await _resolvePhone();
    if (!mounted) return;
    if (cleanPhone(sub.phone).isEmpty) {
      _toast('ماكو رقم هاتف لهذا المشترك');
      return;
    }
    // التسجيل يتم داخل النافذة بعد تأكيد المستخدم للإرسال فقط
    await showReminderSheet(context, sub: sub);
    if (mounted) setState(() {});
  }

  Future<void> _call() async {
    await _resolvePhone();
    if (!mounted) return;
    final p = sub.phone.replaceAll(RegExp(r'[^0-9+]'), '');
    if (p.length < 8) {
      _toast('ماكو رقم هاتف لهذا المشترك');
      return;
    }
    final ok = await launchUrl(Uri(scheme: 'tel', path: p));
    if (!ok && mounted) _toast('ما اكدر افتح الاتصال على هذا الجهاز');
  }

  Widget _gap([double h = 10]) => SizedBox(height: h);

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final s = _fresh ?? sub;
    final expired = s.status == SubStatus.expired;
    final subKind = expired
        ? StatusKind.expired
        : s.status == SubStatus.nearEnd
            ? StatusKind.nearEnd
            : StatusKind.active;
    final subTone = StatusPalette.of(cs, subKind);
    final subLabel = expired
        ? 'منتهي'
        : s.status == SubStatus.nearEnd
            ? 'قريب ينتهي'
            : 'فعّال';
    final adminCut = sub.suspended || AppState.i.subscriptionSuspended(_pk);
    final ontKnown = _ontStatus != null || sub.connected;
    final ontOnline = _ontStatus == 'Up' || (_ontStatus == null && sub.connected);
    final ontLabel = !ontKnown
        ? 'ماكو جلسة'
        : ontOnline
            ? 'متصل'
            : 'مطفي';
    final promise = AppState.i.promiseFor(_pk);
    final ip = sub.connected ? _value(_device?['ipAddress'] ?? sub.ip) : '';
    final ipValid = RegExp(r'^\d{1,3}(\.\d{1,3}){3}$').hasMatch(ip);
    final readingAt = _lastReadingAt;
    final bottom = MediaQuery.paddingOf(context).bottom;
    final durationText = expired
        ? Tr.p('منذ {0} يوم', [s.daysLeft.abs()])
        : Tr.p('{0} يوم', [s.daysLeft]);

    return Scaffold(
      appBar: AppBar(
        title: Text(Tr.t('تفاصيل المشترك'),
            style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
        actions: [
          if (_actionLoading)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 12),
              child: SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2)),
            ),
          PopupMenuButton<String>(
            tooltip: Tr.t('خيارات أكثر'),
            icon: const Icon(Icons.more_horiz_rounded),
            onSelected: (v) {
              switch (v) {
                case 'disconnect':
                  _disconnectSession();
                  break;
                case 'delete':
                  _deleteSubscriber();
                  break;
              }
            },
            itemBuilder: (_) => [
              _menuItem(
                  'disconnect', Icons.power_settings_new_rounded, 'اقطع الجلسة'),
              _menuItem('delete', Icons.delete_outline, 'احذف المشترك'),
            ],
          ),
        ],
      ),
      // لا شريط تنقل سفلي هنا: الصفحة ملء الشاشة وتحترم الحافة السفلية للآيفون
      body: SafeArea(
        top: false,
        child: ListView(
          padding: EdgeInsets.fromLTRB(14, 6, 14, bottom > 0 ? 16 : 24),
          children: [
            // 1) الهوية
            BladeIdentityCard(
              name: sub.name,
              phone: sub.phone,
              accent: subTone.bar,
              onCopyPhone: () {
                Clipboard.setData(ClipboardData(text: sub.phone));
                _toast('اننسخ الرقم');
              },
            ),
            _gap(),
            // 2) ثلاث حالات منفصلة
            BladeStatusTrio(
              subscription: subLabel,
              subscriptionKind: subKind,
              ont: ontLabel,
              ontOnline: ontOnline,
              ontKnown: ontKnown,
              adminCut: adminCut,
            ),
            _gap(),
            // 3) نوع الاشتراك
            BladePlanCard(plan: sub.planType),
            if (AppState.i.smartWorkflow.itemDebtFor(_msgId) case final debt
                when debt > 0)
              ListTile(
                dense: true,
                title: Text(Tr.p('دين النواعم: {0}', [_money(debt.toDouble())])),
                subtitle: Text(Tr.p('مجموع دين الاشتراك والنواعم: {0}', [_money(sub.debt + debt)])),
              ),
            _gap(),
            // 4) دين | مبلغ التجديد | المدة
            Row(children: [
              BladeStat(
                  label: Tr.t('الدين'),
                  value: _iqd(sub.debt > 0 ? sub.debt : 0),
                  // الدين بالبنفسجي (لا الأحمر): الأحمر محجوز للأعطال والتنبيهات
                  color: sub.debt > 0 ? SemanticColors.of(context).debt : null),
              const SizedBox(width: 8),
              BladeStat(
                  label: Tr.t('مبلغ التجديد'),
                  value: _iqd(sub.price)),
              const SizedBox(width: 8),
              BladeStat(
                  label: expired ? 'منتهي' : 'المتبقي',
                  value: durationText,
                  color: subTone.fg),
            ]),
            _gap(),
            // 5) التجديد والتسديد
            Row(children: [
              Expanded(
                flex: 5,
                // العنوان يطابق الإجراء الفعلي (_renewOrExtend يعتمد _isExpired)
                child: _bigBtn(_isExpired ? 'جدد الاشتراك' : 'مدّد الاشتراك', Icons.refresh,
                    cs.primary, _renewOrExtend,
                    filled: true),
              ),
              const SizedBox(width: 8),
              Expanded(
                flex: 4,
                child: _bigBtn('تسديد', Icons.payments_outlined,
                    SemanticColors.of(context).ok, _payment),
              ),
            ]),
            _gap(),
            // 6) MINI CONTROL
            ServiceControl(
              suspended: adminCut,
              busy: _actionLoading,
              onToggle: _toggleSuspension,
            ),
            _gap(),
            // 7) تذكير / مشاركة / واتساب / اتصال
            Row(children: [
              BladeIconAction(
                  icon: Icons.notifications_active_outlined,
                  label: Tr.t('تذكير'),
                  onTap: _actionLoading ? null : _remind),
              const SizedBox(width: 8),
              BladeIconAction(
                  icon: Icons.share_outlined,
                  label: Tr.t('مشاركة'),
                  onTap: _actionLoading ? null : _shareDetails),
              const SizedBox(width: 8),
              BladeIconAction(
                  icon: Icons.chat_rounded,
                  label: Tr.t('واتساب'),
                  color: const Color(0xFF1D9E75),
                  onTap: _actionLoading
                      ? null
                      : () async {
                          await _resolvePhone();
                          if (mounted) _openWhatsAppMessage('');
                        }),
              const SizedBox(width: 8),
              BladeIconAction(
                  icon: Icons.call_rounded,
                  label: Tr.t('اتصال'),
                  onTap: _actionLoading ? null : _call),
            ]),
            if (ReminderLog.lastAt(sub.id) != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(ReminderLog.label(sub.id),
                    textAlign: TextAlign.center,
                    style: TextStyle(
                        fontSize: 12, color: cs.onSurfaceVariant)),
              ),
            _gap(12),
            // 8–9) OPTICAL RADAR + آخر قراءة + تحديث
            BladePanel(
              child: Column(children: [
                const Row(children: [
                  Expanded(
                      child: BladeLabel('OPTICAL RADAR', note: 'الإشارة الضوئية')),
                ]),
                OpticalRadar(
                  rxDbm: _rx,
                  spec: OnuSpec.resolve(null,
                          userClass: '${AppState.i.settings['onuClass'] ?? ''}')
                      .optical,
                  readingAt: readingAt,
                  refreshing: _techLoading,
                  failedRefresh: _techFailed,
                  onRefresh: sub.portalId.isEmpty || sub.panelId == null
                      ? null
                      : _manualRefreshTechnical,
                ),
                if (readingAt == null)
                  Text(
                    'ماكو قراءة فعلية من البوابة لحد الآن',
                    textAlign: TextAlign.center,
                    style:
                        TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                  ),
              ]),
            ),
            _gap(),
            // 10) المعلومات الفنية المختصرة
            BladePanel(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const BladeLabel('TECH', note: 'المعلومات الفنية'),
                    const SizedBox(height: 8),
                    BladeTechGrid(cells: [
                      BladeTechCell(label: 'FAT', value: _val(_info.fat)),
                      BladeTechCell(label: 'FDT', value: _val(_info.fdt)),
                      BladeTechCell(label: 'VENDOR', value: _val(_info.vendor)),
                      BladeTechCell(label: 'SERIAL', value: _val(_info.serial)),
                    ]),
                  ]),
            ),
            _gap(),
            // 11) معلومات قابلة للتوسيع (بلا تكرار لما بالأعلى)
            BladeExpandable(
              title: Tr.t('المعلومات الشخصية'),
              icon: Icons.person_outline_rounded,
              children: [
                BladeInfoRow(
                  'اليوزر',
                  sub.username.isEmpty ? '—' : sub.username,
                  onCopy: sub.username.isEmpty
                      ? null
                      : () {
                          Clipboard.setData(ClipboardData(text: sub.username));
                          _toast('اننسخ اليوزر');
                        },
                ),
                BladeInfoRow('تاريخ التفعيل', _date(s.periodBegin)),
                BladeInfoRow('تاريخ الانتهاء', _date(s.periodEnd)),
                BladeInfoRow('الوقت المتبقي', _remaining(),
                    valueColor: subTone.fg),
                if (promise != null)
                  BladeInfoRow('وعد التسديد',
                      DateFormat('yyyy/MM/dd', 'en').format(promise)),
              ],
            ),
            _gap(8),
            BladeExpandable(
              title: Tr.t('معلومات فنية إضافية'),
              icon: Icons.settings_ethernet_rounded,
              children: [
                BladeInfoRow('اسم الجهاز', _deviceName()),
                BladeInfoRow(
                  'آيبي المشترك (IP)',
                  sub.connected ? ip : 'ماكو جلسة شغّالة هسه',
                  onLink: ipValid
                      ? () => launchUrl(Uri.parse('http://$ip'),
                          mode: LaunchMode.externalApplication)
                      : null,
                ),
              ],
            ),
            _gap(),
            // المراسلات: الموافقة وإيقاف المراسلات وسجل التواصل
            MilanoSubscriberPanel(subscriberId: _msgId, phone: sub.phone),
            _gap(),
            // 12) شبكة الإجراءات الإدارية
            BladePanel(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const BladeLabel('ADMIN', note: 'إجراءات إدارية'),
                    const SizedBox(height: 8),
                    BladeAdminGrid(tiles: [
                      BladeAdminTile(
                          icon: Icons.add_circle_outline,
                          label: Tr.t('إضافة دين'),
                          onTap: _actionLoading ? null : _addDebt),
                      BladeAdminTile(
                          icon: Icons.event_available_outlined,
                          label: Tr.t('وعد تسديد'),
                          onTap: _actionLoading ? null : _debtPromise),
                      BladeAdminTile(
                          icon: Icons.history,
                          label: Tr.t('السجل'),
                          onTap: _showHistory),
                      BladeAdminTile(
                          icon: Icons.manage_accounts_outlined,
                          label: Tr.t('الإدارة'),
                          onTap: _actionLoading ? null : _manageDebt),
                      BladeAdminTile(
                          icon: Icons.print_outlined,
                          label: Tr.t('الطباعة'),
                          onTap: _printDetails),
                      BladeAdminTile(
                          icon: Icons.edit_outlined,
                          label: Tr.t('التعديل'),
                          onTap: _actionLoading ? null : _editData),
                    ]),
                  ]),
            ),
            _gap(12),
            Text(
              'التجديد والتمديد يتنفذون من محفظتك عبر البوابة بعد ما تأكّد. الدين والتسديد ينحفظون محلياً مع نسخ Drive وiCloud.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _shareDetails() => _openWhatsAppMessage([
        Tr.p('اسم المشترك: {0}', [sub.name]),
        Tr.p('سعر الاشتراك الحالي: {0}', [_money(sub.price)]),
        Tr.p('تاريخ التفعيل: {0}', [_waDate(sub.periodBegin)]),
        Tr.p('تاريخ الانتهاء: {0}', [_waDate(sub.periodEnd)]),
        Tr.p('المتبقي: {0}', [_waRemaining()]),
        Tr.p('الدين: {0}', [sub.debt > 0 ? _money(sub.debt) : Tr.t('ماكو دين')]),
        Tr.p('اليوزر: {0}', [sub.username.isEmpty ? Tr.t('ما متوفر') : sub.username]),
      ].join('\n'));

  void _showHistory() {
    final customerId = sub.raw['_legacy'] is Map
        ? '${(sub.raw['_legacy'] as Map)['id'] ?? ''}'
        : '';
    // نفس المحرك المالي الموحّد (المخزنان) الذي تقرأ منه الرئيسية والتقارير.
    FinanceDetailScreen.open(context,
        title: Tr.p('سجل {0}', [sub.name]),
        period: FinPeriod.all,
        subjects: {
          if (sub.portalId.isNotEmpty) sub.portalId,
          if (customerId.isNotEmpty) customerId,
        });
  }

  /// يبحث عن رقم الهاتف: من المشترك، ثم من اللوحة، ثم من سجلات التطبيق المحلية.
  Future<void> _resolvePhone() async {
    if (cleanPhone(sub.phone).isNotEmpty) return;
    await _refreshCustomerPhone();
    if (cleanPhone(sub.phone).isNotEmpty) return;
    final user = sub.username.trim().toLowerCase();
    final name = sub.name.trim();
    for (final c in AppState.i.customers) {
      final sameUser = user.isNotEmpty &&
          '${c['username'] ?? c['user'] ?? ''}'.trim().toLowerCase() == user;
      final samePortal = sub.portalId.isNotEmpty &&
          '${c['portalSubscriptionId'] ?? ''}' == sub.portalId;
      final sameName = name.isNotEmpty && '${c['name'] ?? ''}'.trim() == name;
      if (!(sameUser || samePortal || sameName)) continue;
      final phone = cleanPhone(c['phone'] ?? c['line']);
      if (phone.isNotEmpty) {
        sub.phone = phone;
        return;
      }
    }
  }

  Future<void> _printDetails() async {
    await _resolvePhone();
    if (!mounted) return;
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => ReceiptScreen(sub: sub)),
    );
  }

  Future<void> _editData() async {
    final phoneC = TextEditingController(text: sub.phone);
    final debtC = SmartAmountController(dinars: sub.debt);
    final ok = await showSmartAmountDialog<bool>(
      context: context,
      builder: (context) => Directionality(
        textDirection: ui.TextDirection.rtl,
        child: AlertDialog(
          title: Text(Tr.t('تعديل بيانات المشترك')),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Align(
                alignment: Alignment.centerRight,
                child: Text(sub.name,
                    style: const TextStyle(fontWeight: FontWeight.w700)),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: phoneC,
                keyboardType: TextInputType.phone,
                decoration: InputDecoration(
                    labelText: Tr.t('رقم الهاتف'), border: OutlineInputBorder()),
              ),
              const SizedBox(height: 12),
              SmartAmountField(
                controller: debtC,
                decoration: InputDecoration(
                    labelText: Tr.t('الدين الحالي (د.ع)'),
                    helperText: Tr.t('يُسجَّل الفرق بالسجل'),
                    border: OutlineInputBorder()),
              ),
            ]),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text(Tr.t('إلغاء'))),
            FilledButton(
                onPressed: () { if (debtC.amount != null) Navigator.pop(context, true); },
                child: Text(Tr.t('حفظ'))),
          ],
        ),
      ),
    );
    final phone = phoneC.text.trim();
    final target = debtC.amount;
    phoneC.dispose();
    debtC.dispose();
    if (ok != true || !mounted || target == null) return;
    final id = sub.portalId.isEmpty ? sub.id : sub.portalId;
    if (phone.isNotEmpty && phone != sub.phone) {
      await AppState.i.savePortalCustomerPhone(
        portalSubscriptionId: id,
        username: sub.username,
        name: sub.name,
        phone: phone,
      );
      sub.phone = phone;
    }
    await _applyDebtTarget(target, silent: true);
    if (!mounted) return;
    setState(() {});
    await showSuccessCheck(context, 'تم حفظ التعديل');
  }

  Future<void> _applyDebtTarget(double target, {bool silent = false}) async {
    if (_editingDebt) return;
    _editingDebt = true;
    try {
      await _confirmDebtTarget(target, silent: silent);
    } finally {
      _editingDebt = false;
    }
  }

  Future<void> _confirmDebtTarget(double target, {required bool silent}) async {
    final id = sub.portalId.isEmpty ? sub.id : sub.portalId;
    final expectedDebt = sub.debt;
    final opId = FinanceIds.next();
    Future<void> adjust() async {
      sub.debt = await AppState.i.setDebt(id, target,
          username: sub.username, opId: opId, expectedDebt: expectedDebt);
    }
    if (target != sub.debt) {
      if (target < sub.debt) {
        final diff = sub.debt - target;
        final received = await showDialog<bool>(
          context: context,
          builder: (context) => Directionality(
            textDirection: ui.TextDirection.rtl,
            child: AlertDialog(
              title: Text(Tr.t('نوع التخفيض')),
              content: Text(
                  Tr.p('الدين ينقص {0} د.ع. هذا المبلغ استلمته من المشترك لو إسقاط بلا استلام؟', [diff.toStringAsFixed(0)])),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(context, false),
                    child: Text(Tr.t('إسقاط'))),
                FilledButton(
                    onPressed: () => Navigator.pop(context, true),
                    child: Text(Tr.t('استلمته (قبض)'))),
              ],
            ),
          ),
        );
        if (received == null || !mounted) return;
        if (received) {
          final saved = await saveConfirmedFinanceOperation(context, () =>
              AppState.i.addPayment(id, diff, username: sub.username,
                  note: 'دفعة من تعديل الدين', opId: opId, expectedDebt: expectedDebt));
          if (!saved) return;
          sub.debt = AppState.i.debtFor(id, username: sub.username);
        } else {
          if (!await saveConfirmedFinanceOperation(context, adjust)) return;
        }
      } else {
        if (!await saveConfirmedFinanceOperation(context, adjust)) return;
      }
    }
    if (!mounted) return;
    setState(() {});
    if (!silent) await showSuccessCheck(context, 'تم حفظ التعديل');
  }

  Future<void> _manageDebt() async {
    final c = SmartAmountController(dinars: sub.debt);
    final ok = await showSmartAmountDialog<bool>(
      context: context,
      builder: (context) => Directionality(
        textDirection: ui.TextDirection.rtl,
        child: AlertDialog(
          title: Row(children: [
            Icon(Icons.money_off_csred_outlined, color: SemanticColors.of(context).bad),
            SizedBox(width: 10),
            Text(Tr.t('إدارة المديونية')),
          ]),
          content: SmartAmountField(
            controller: c,
            autofocus: true,
            decoration: InputDecoration(
              labelText: Tr.t('مبلغ المديونية'),
              prefixIcon: Icon(Icons.money_off_csred_outlined,
                  color: SemanticColors.of(context).bad),
              helperText:
                  'أدخل الدين الصحيح؛ يُسجَّل الفرق بالسجل. اكتب 0 لتصفير الدين.',
              helperMaxLines: 2,
              border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14)),
            ),
          ),
          actions: [
            FilledButton.icon(
                onPressed: () { if (c.amount != null) Navigator.pop(context, true); },
                icon: const Icon(Icons.save_outlined),
                label: Text(Tr.t('حفظ'))),
            TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text(Tr.t('إلغاء'))),
          ],
        ),
      ),
    );
    final target = c.amount;
    c.dispose();
    if (ok != true || !mounted || target == null) return;
    await _applyDebtTarget(target);
  }

  Future<void> _deleteSubscriber() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => Directionality(
        textDirection: ui.TextDirection.rtl,
        child: AlertDialog(
          title: Text(Tr.t('تأكيد الحذف')),
          content: Text(
              Tr.p('متأكد تريد تحذف المشترك {0}؟\n\nراح ينحذف جميع بيانات المشترك وسجل معاملاته.', [sub.name])),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(Tr.t('حذف'),
                    style: TextStyle(color: SemanticColors.of(context).bad))),
            TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text(Tr.t('إلغاء'))),
          ],
        ),
      ),
    );
    if (ok != true || !mounted) return;
    final id = sub.portalId.isEmpty ? sub.id : sub.portalId;
    await AppState.i.deleteSubscriberData(id, username: sub.username);
    if (!mounted) return;
    Navigator.of(context).pop();
  }

  /// اسم الجهاز: MAC، أو اسم الجهاز المحفوظ، أو الرقم التسلسلي للـ ONT، وأخيراً اليوزر.
  String _deviceName() {
    for (final v in [
      _device?['macAddress'],
      sub.deviceName,
      _device?['ontSerial'],
      sub.username,
    ]) {
      final t = _value(v);
      if (t.trim().isNotEmpty && t != '—' && t != '-') return t;
    }
    return '—';
  }

  /// مبلغ بالدينار العراقي بفواصل ووحدة صريحة.
  String _iqd(num v) => Tr.p('{0} د.ع', [NumberFormat('#,##0', 'en').format(v)]);

  /// FAT/FDT/VENDOR/SERIAL: الجديد من الجهاز مدموج فوق آخر قيمة محفوظة (فشل الجلب لا يمسحها).
  DeviceInfo get _info => DeviceInfo.fromJson(_device)
      .mergedOver(AppState.i.deviceInfoFor(sub.portalId));

  String _val(String s) => s.isEmpty ? '—' : s;

  String _value(Object? value) {
    if (value is Map) {
      final display = value['displayValue'] ??
          value['display_value'] ??
          value['name'] ??
          value['value'];
      return display == null ? '—' : _value(display);
    }
    if (value is List) {
      final entries = value
          .map(_value)
          .where((entry) => entry != '—')
          .toList(growable: false);
      return entries.isEmpty ? '—' : entries.join('، ');
    }
    final text = '${value ?? ''}'.trim();
    return text.isEmpty || text == 'null' ? '—' : text;
  }
}
