import '../services/debt_ops.dart';
import '../widgets/debt_retry.dart';
import '../core/money.dart';
import '../widgets/glass_nav.dart';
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
import '../widgets/direct_renew_dialog.dart';
import '../widgets/fx.dart';
import 'receipt_screen.dart';
import 'renew_webview_screen.dart';
import 'tabadul_payment_screen.dart';

class SubscriberDetailScreen extends StatefulWidget {
  final Subscriber sub;
  final ValueChanged<int>? onNavigate;
  final bool autoPayment;
  final bool autoRenew;
  const SubscriberDetailScreen({
    super.key,
    required this.sub,
    this.onNavigate,
    this.autoPayment = false,
    this.autoRenew = false,
  });

  @override
  State<SubscriberDetailScreen> createState() => _SubscriberDetailScreenState();
}

class _SubscriberDetailScreenState extends State<SubscriberDetailScreen> {
  Map<String, dynamic>? _device;
  String? _ontStatus;
  double? _rxPower;
  bool _loading = false;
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

  Future<void> _refreshTechnical() async {
    if (sub.panelId == null || sub.portalId.isEmpty) return;
    setState(() => _loading = true);
    try {
      final device = await AppState.i.api.deviceDetails(sub.portalId);
      final ont = sub.username.isEmpty
          ? null
          : await AppState.i.api.ontStatus(sub.username);
      if (!mounted) return;
      _device = device;
      if (ont != null) {
        _ontStatus = ont.status;
        _rxPower = ont.rxPower;
      }
      setState(() => _loading = false);
    } catch (_) {
      if (mounted) setState(() => _loading = false);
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
        const SnackBar(
            content: Text('لا تتوفر بيانات ربط هذا المشترك بالبوابة.')),
      );
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('قطع اتصال المشترك؟'),
        content: const Text('سيتم قطع جلسته الحالية وسيعيد الاتصال تلقائياً.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('قطع'),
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
                : 'رفضت البوابة الطلب (HTTP ${e.status}).')));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('تعذر الاتصال ببوابة المشروع الوطني.')));
      }
    } finally {
      if (mounted) setState(() => _actionLoading = false);
    }
  }

  Future<void> _toggleSuspension() async {
    if (_actionLoading) return;
    if (sub.portalId.isEmpty || sub.customerId.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content:
              Text('لا تتوفر بيانات ربط هذا المشترك ببوابة المشروع الوطني.'),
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
            ? 'سيتم إرسال طلب إيقاف الاشتراك إلى بوابة المشروع الوطني.'
            : 'سيتم إرسال طلب استئناف الاشتراك إلى بوابة المشروع الوطني.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('إلغاء'),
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
                'وصل الطلب للبوابة، لكن تعذر تأكيد الحالة من الإجراءات المسموحة.',
              ),
            ),
          );
        }
        return;
      }
      await AppState.i.setSubscriptionSuspended(sub.portalId, verifiedState);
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
          ? 'أُرسل الطلب، لكن تعذر تأكيد الحالة من البوابة.'
          : error.status == 401
              ? 'انتهت جلسة البوابة؛ أعد ربط حساب الوكيل.'
              : error.status == null
                  ? 'تعذر الاتصال ببوابة المشروع الوطني.'
                  : 'رفضت البوابة الطلب (HTTP ${error.status}).';
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(actionSent
              ? 'أُرسل الطلب، لكن تعذر تأكيد الحالة من البوابة.'
              : 'تعذر الاتصال ببوابة المشروع الوطني.'),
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
        await _failedDialog('تعذر إنشاء طلب الدفع. لم يُخصم شيء.',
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
              title: const Text('الدفع عبر تبادل'),
              content: const Text('أكمل الدفع في المتصفح ثم اضغط «تحقق».'),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(context, false),
                    child: const Text('إلغاء')),
                FilledButton(
                    onPressed: () => Navigator.pop(context, true),
                    child: const Text('تحقق')),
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
            title: const Text('بانتظار تفعيل الشركة'),
            content: const Text(
                'تمّ الدفع، والتفعيل يتأخر عادةً 5–10 دقائق. لا تعيد الدفع. '
                'أول ما يتفعل يوصلك إشعار «تفعيل خارجي» وتسجله دين أو مقبوض.'),
            actions: [
              FilledButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('تمام')),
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
  Future<void> _renewOrExtend() async {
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
      _toast('تعذر جلب السعر من البوابة، تحقق من الاتصال.');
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
    final note = 'استحقاق $verb FTTH — ${quote.planName}';
    final opId = 'ren|${sub.portalId}|$opStamp';
    // نية محفوظة قبل التفعيل: إن انقطع الاتصال/أُغلق التطبيق بعد نجاحه يُسجَّل الدين لاحقاً مرة واحدة
    try {
      await AppState.i.beginDebtIntent(
        opId: opId,
        id: sub.portalId,
        amount: quote.price,
        chargeNote: note,
        payNote: 'قبض $verb FTTH — ${quote.planName}',
        paid: payment == RenewPayment.paid,
        username: sub.username,
        name: sub.name,
        endBefore: sub.end,
      );
    } catch (_) {}
    var sent = false;
    try {
      sent = true; // بعد هذه النقطة قد تكون العملية وصلت حتى لو انقطع الرد
      if (choice.tabadul) {
        if (!await _payWithTabadul(quote)) {
          // لم يُفعَّل الآن (إلغاء أو تأخر الشركة: يُسجَّل لاحقاً من إشعار التفعيل الخارجي)
          await AppState.i.finishDebtIntent(opId);
          return;
        }
      } else {
        await AppState.i.api.renew(quote);
        AppState.i.markInAppRenewal(sub.portalId);
      }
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
          payNote: 'قبض $verb FTTH — ${quote.planName}',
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
      if (!mounted) return;
      unawaited(showSuccessCheck(context, 'تم $verb الاشتراك',
          paid: payment == RenewPayment.paid, amount: quote.price));
      if (_notify('notifyOnRenewal')) {
        await _loadFreshAfterRenewal();
        if (!mounted) return;
        final paid = payment == RenewPayment.paid;
        await _openWhatsAppMessage(_tpl(
          MessageTemplates.subscriptionRenewal,
          subscriptionAmount: quote.price,
          amount: quote.price,
          unpaid: !paid,
          res: debtRes,
        ));
      } else {
        unawaited(AppState.i.refresh());
      }
    } on FtthApiException catch (e) {
      if (!mounted) return;
      sent = e.status == null; // رفض صريح من اللوحة = لم تُنفَّذ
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
            ? 'تعذر تأكيد النتيجة. تحقق من اللوحة قبل إعادة المحاولة.'
            : 'تعذر تنفيذ العملية.',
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
        title: const Text('لم تكتمل العملية'),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('إغلاق'),
          ),
          if (canOpenPanel)
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('فتح اللوحة'),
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
                  ? 'باقي ${_money(remaining)} · وعد تسديد بعد كم يوم؟'
                  : 'وعد تسديد بعد كم يوم؟',
              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
          if (cur != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text('الوعد الحالي: ${DateFormat('yyyy/MM/dd', 'en').format(cur)}'),
            ),
          const SizedBox(height: 8),
          for (final d in const [3, 7, 10, 14])
            ListTile(
              leading: const Icon(Icons.event_available_outlined),
              title: Text('بعد $d أيام'),
              onTap: () => Navigator.pop(ctx, d),
            ),
          if (cur != null)
            ListTile(
              leading: const Icon(Icons.event_busy_outlined),
              title: const Text('إلغاء الوعد'),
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

  Future<void> _addDebt() async {
    final result = await showAddDebtDialog(context, sub.debt);
    if (result == null) return;
    await AppState.i.addDebt(
      sub.portalId.isEmpty ? sub.id : sub.portalId,
      result.amount,
      username: sub.username,
      note: result.note,
    );
    if (!mounted) return;
    setState(() => sub.debt += result.amount);
    await showSuccessCheck(context, 'تم تسجيل الدين');
    if (!mounted) return;
    if (!_notify('notifyOnDebt')) return;
    await _openWhatsAppMessage(
      _tpl(MessageTemplates.debtAdded, amount: result.amount),
    );
  }

  Future<void> _payment() async {
    final controller = TextEditingController();
    final noteController = TextEditingController();
    var sendMessage = AppState.i.settings['paymentSendWhatsApp'] != false;
    final result = await showDialog<(double, String, bool)>(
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
              boxShadow: const [
                BoxShadow(
                    color: Color(0x44000000),
                    blurRadius: 22,
                    offset: Offset(0, 9)),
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
                    const Text('تسديد دين',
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
                      const Text('الدين المستحق',
                          style: TextStyle(
                              color: Color(0xFF388548),
                              fontSize: 18,
                              fontWeight: FontWeight.bold)),
                      const SizedBox(height: 8),
                      Text(NumberFormat('#,##0', 'en').format(sub.debt),
                          style: const TextStyle(
                              color: Color(0xFFE54848),
                              fontSize: 32,
                              fontWeight: FontWeight.w800)),
                    ]),
                  ),
                  const SizedBox(height: 12),
                  _paymentInput(
                    child: TextField(
                      controller: controller,
                      keyboardType: TextInputType.number,
                      textAlign: TextAlign.right,
                      decoration: const InputDecoration(
                        border: InputBorder.none,
                        labelText: 'المبلغ المراد تسديده',
                        hintText: 'مثال: 35',
                        prefixIcon: Icon(Icons.money_off_csred_outlined,
                            color: Color(0xFF388548)),
                        helperText: 'المبلغ بالآلاف: اكتب 35 لـ 35,000 د.ع',
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  _paymentInput(
                    child: TextField(
                      controller: noteController,
                      textAlign: TextAlign.right,
                      decoration: const InputDecoration(
                        border: InputBorder.none,
                        labelText: 'ملاحظات (اختياري)',
                        prefixIcon: Icon(Icons.note_add_outlined,
                            color: Color(0xFF388548)),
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
                      title: const Text('إرسال الملاحظة مع رسالة واتساب',
                          textAlign: TextAlign.right,
                          style: TextStyle(
                              color: Color(0xFF388548),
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
                        final parsed = parseMoney(controller.text);
                        if (parsed == null || parsed <= 0) {
                          ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                  content: Text('أدخل مبلغاً صحيحاً')));
                          return;
                        }
                        Navigator.pop(dialogContext, (
                          parsed < 1000 ? parsed * 1000 : parsed,
                          noteController.text.trim(),
                          sendMessage
                        ));
                      },
                      child: const Text('تسديد',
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
    if (result == null) return;
    await AppState.i.setSetting('paymentSendWhatsApp', result.$3);
    await AppState.i.addPayment(
      sub.portalId.isEmpty ? sub.id : sub.portalId,
      result.$1,
      username: sub.username,
      note: result.$2.isEmpty ? 'تسديد' : result.$2,
    );
    if (!mounted) return;
    setState(() => sub.debt = (sub.debt - result.$1).clamp(0, double.infinity));
    await showSuccessCheck(context, 'تم تسديد ${_money(result.$1)}');
    if (!mounted) return;
    if (sub.debt > 0.5) {
      await _debtPromise(remaining: sub.debt);
      if (!mounted) return;
    } else if (sub.suspended || AppState.i.subscriptionSuspended(_pk)) {
      final resume = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('تشغّله هسه؟'),
          content: const Text('سُدّد دينه بالكامل وهو معلّق.'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('لاحقاً')),
            FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('شغّله')),
          ],
        ),
      );
      if (resume == true && mounted) await _toggleSuspension();
      if (!mounted) return;
    }
    if (result.$3 && _notify('notifyOnPayment')) {
      final note = result.$2.isEmpty ? '' : '\nملاحظة: ${result.$2}';
      await _openWhatsAppMessage(
        _tpl(MessageTemplates.debtPayment, amount: result.$1) + note,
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

  Widget _heroTile(String label, String value) => Expanded(
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 9),
          decoration: BoxDecoration(
            color: Colors.white.withOpacity(.2),
            borderRadius: BorderRadius.circular(13),
          ),
          child: Column(children: [
            Text(label,
                style: TextStyle(
                    color: Colors.white.withOpacity(.85), fontSize: 11.5)),
            const SizedBox(height: 2),
            Text(value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                    color: Colors.white,
                    fontSize: 15,
                    fontWeight: FontWeight.w800)),
          ]),
        ),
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
                  Text(label,
                      style: TextStyle(
                          color: filled ? (ThemeData.estimateBrightnessForColor(color) == Brightness.dark ? Colors.white : Colors.black87) : color,
                          fontWeight: FontWeight.w800,
                          fontSize: 15)),
                ],
              ],
            ),
          ),
        ),
      );

  Widget _toolbarIcon(
    String tooltip,
    IconData icon,
    Color? color,
    VoidCallback onPressed, {
    bool loading = false,
  }) =>
      SizedBox(
        width: 35,
        child: IconButton(
          tooltip: tooltip,
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(minWidth: 34, minHeight: 40),
          onPressed: onPressed,
          icon: loading
              ? const SizedBox(
                  width: 19,
                  height: 19,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Icon(icon, color: color, size: 22),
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
      );
  }

  Future<void> _openWhatsAppMessage(String message) async {
    var phone = sub.phone.replaceAll(RegExp(r'\D'), '');
    if (phone.startsWith('0')) phone = '964${phone.substring(1)}';
    if (phone.length == 10 && phone.startsWith('7')) phone = '964$phone';
    if (phone.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
              content: Text('حُفظت العملية، لكن لا يوجد رقم هاتف لفتح واتساب')),
        );
      }
      return;
    }
    final uri = Uri.https('wa.me', '/$phone', {'text': message});
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } else if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('تعذر فتح واتساب على هذا الجهاز')),
      );
    }
  }

  String _date(DateTime date) =>
      DateFormat('yyyy/MM/dd  hh:mm a', 'en').format(date.toLocal());
  String _money(double amount) =>
      '${NumberFormat('#,##0', 'ar').format(amount)} د.ع';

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
    return '${left.inDays} يوم';
  }

  /// هل نرسل إشعار واتساب لهذا الحدث؟ (يحترم وضع «إيقاف» ومفتاح الحدث)
  bool _notify(String key, {bool dflt = true}) {
    final s = AppState.i.settings;
    if (s['whatsappMode'] == 'off') return false;
    final v = s[key];
    return v is bool ? v : dflt;
  }

  String _remaining() {
    final s = _fresh ?? sub;
    if (s.status == SubStatus.expired) return 'منتهي';
    final left = s.end.difference(DateTime.now());
    if (left.isNegative) return 'منتهي';
    return '${left.inDays} يوم · ${left.inHours % 24} ساعة · ${left.inMinutes % 60} دقيقة';
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final statusColor = sub.suspended
        ? const Color(0xFFE9AC18)
        : sub.status == SubStatus.expired
            ? const Color(0xFFE94242)
            : sub.status == SubStatus.nearEnd
                ? const Color(0xFFF0A01B)
                : const Color(0xFF56AD62);
    final colors = sub.suspended
        ? isDark
            ? const [Color(0xFF534222), Color(0xFF392F1D)]
            : const [Color(0xFFFFF0D5), Color(0xFFFFF8E9)]
        : sub.status == SubStatus.expired
            ? isDark
                ? const [Color(0xFF542D32), Color(0xFF3B2428)]
                : const [Color(0xFFFFE7E8), Color(0xFFFFF5F5)]
            : sub.status == SubStatus.nearEnd
                ? isDark
                    ? const [Color(0xFF534222), Color(0xFF392F1D)]
                    : const [Color(0xFFFFF0D5), Color(0xFFFFF8E9)]
                : isDark
                    ? const [Color(0xFF234631), Color(0xFF1C3326)]
                    : const [Color(0xFFE5F5E8), Color(0xFFF4FBF5)];
    return Scaffold(
      appBar: AppBar(
        title: const SizedBox.shrink(),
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
            tooltip: 'المزيد',
            icon: const Icon(Icons.more_horiz_rounded),
            onSelected: (v) {
              switch (v) {
                case 'debt':
                  _addDebt();
                  break;
                case 'manage':
                  _manageDebt();
                  break;
                case 'promise':
                  _debtPromise();
                  break;
                case 'history':
                  _showHistory();
                  break;
                case 'edit':
                  _editData();
                  break;
                case 'share':
                  _shareDetails();
                  break;
                case 'print':
                  _printDetails();
                  break;
                case 'suspend':
                  _toggleSuspension();
                  break;
                case 'disconnect':
                  _disconnectSession();
                  break;
                case 'delete':
                  _deleteSubscriber();
                  break;
              }
            },
            itemBuilder: (_) => [
              _menuItem('debt', Icons.add_circle_outline, 'إضافة دين'),
              _menuItem('manage', Icons.money_off_csred_outlined, 'إدارة المديونية'),
              _menuItem('promise', Icons.event_available_outlined, 'وعد تسديد'),
              _menuItem('history', Icons.history, 'سجل العمليات'),
              _menuItem('edit', Icons.edit_outlined, 'تعديل البيانات'),
              _menuItem('share', Icons.share_outlined, 'مشاركة التفاصيل عبر واتساب'),
              _menuItem('print', Icons.print_outlined, 'طباعة / وصل'),
              _menuItem(
                  'suspend',
                  sub.suspended
                      ? Icons.play_circle_outline
                      : Icons.pause_circle_outline,
                  sub.suspended ? 'استئناف الاشتراك' : 'إيقاف مؤقت'),
              _menuItem('disconnect', Icons.power_settings_new_rounded,
                  'قطع الاتصال'),
              _menuItem('delete', Icons.delete_outline, 'حذف المشترك'),
            ],
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(14, 8, 14, 24),
        children: [
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: statusColor,
              borderRadius: BorderRadius.circular(20),
              boxShadow: [
                BoxShadow(
                  color: statusColor.withOpacity(.24),
                  blurRadius: 12,
                  offset: const Offset(0, 5),
                ),
              ],
            ),
            child: Column(
              children: [
                Row(
                  children: [
                    CircleAvatar(
                      radius: 23,
                      backgroundColor: Colors.white.withOpacity(.25),
                      child: Text(
                          sub.name.trim().isEmpty ? '؟' : sub.name.trim()[0],
                          style: const TextStyle(
                              color: Colors.white,
                              fontSize: 19,
                              fontWeight: FontWeight.w800)),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(sub.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 18,
                                  fontWeight: FontWeight.w800)),
                          if (sub.phone.isNotEmpty)
                            Text(sub.phone,
                                style: TextStyle(
                                    color: Colors.white.withOpacity(.88),
                                    fontSize: 12.5)),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    _heroTile(
                        'الحالة',
                        sub.suspended
                            ? 'موقوف'
                            : sub.status == SubStatus.expired
                                ? 'منتهي'
                                : sub.status == SubStatus.nearEnd
                                    ? 'قريب'
                                    : 'فعال'),
                    const SizedBox(width: 8),
                    _heroTile(
                        sub.status == SubStatus.expired ? 'منذ' : 'المتبقي',
                        sub.status == SubStatus.expired
                            ? '${sub.daysLeft.abs()} يوم'
                            : '${sub.daysLeft} يوم'),
                    const SizedBox(width: 8),
                    _heroTile('الدين', NumberFormat('#,##0', 'en').format(sub.debt)),
                  ],
                ),
                if (ReminderLog.lastAt(sub.id) != null) ...[
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerRight,
                    child: Text(ReminderLog.label(sub.id),
                        style: TextStyle(
                            color: Colors.white.withOpacity(.85),
                            fontSize: 12)),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                flex: 5,
                child: _bigBtn(_isExpired ? 'تجديد' : 'تمديد', Icons.refresh,
                    Theme.of(context).colorScheme.primary, _renewOrExtend,
                    filled: true),
              ),
              const SizedBox(width: 8),
              Expanded(
                flex: 4,
                child: _bigBtn('تسديد', Icons.payments_outlined,
                    const Color(0xFF2EAD70), _payment),
              ),
              const SizedBox(width: 8),
              Expanded(
                flex: 2,
                child: _bigBtn('', Icons.chat_rounded,
                    const Color(0xFF1D9E75), () async {
                  await _resolvePhone();
                  if (mounted) _openWhatsAppMessage('');
                }),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
            decoration: BoxDecoration(
              gradient: LinearGradient(colors: colors),
              borderRadius: BorderRadius.circular(13),
              border:
                  Border.all(color: statusColor.withOpacity(.85), width: 1.5),
              boxShadow: [
                BoxShadow(
                  color: statusColor.withOpacity(.12),
                  blurRadius: 7,
                  offset: const Offset(0, 3),
                ),
              ],
            ),
            child: Column(children: [
              _row('الاسم', sub.name),
              _row('رقم الهاتف', sub.phone.isEmpty ? 'غير متوفر' : sub.phone,
                  copy: sub.phone.isNotEmpty),
              _row(
                'اليوزر',
                sub.suspended ? '${sub.username} — موقوف مؤقتاً' : sub.username,
                valueColor: sub.suspended ? const Color(0xFFE9AC18) : null,
                copy: sub.username.isNotEmpty,
              ),
              _row('اسم الجهاز', _deviceName()),
              Builder(builder: (_) {
                final ip = sub.connected
                    ? _value(_device?['ipAddress'] ?? sub.ip)
                    : '';
                final valid = RegExp(r'^\d{1,3}(\.\d{1,3}){3}$').hasMatch(ip);
                return _row(
                  'آيبي المشترك (IP)',
                  sub.connected ? ip : 'لا توجد جلسة نشطة الآن',
                  linkUrl: valid ? 'http://$ip' : null,
                );
              }),
              _row('مبلغ الاشتراك', _money(sub.price)),
              _row('نوع الاشتراك', sub.planType),
              _row('تاريخ التفعيل', _date(sub.periodBegin)),
              _row('تاريخ الانتهاء', _date(sub.periodEnd)),
              if (sub.debt > 0) _row('الدين', _money(sub.debt)),
              if (AppState.i.promiseFor(_pk) != null)
                _row('وعد التسديد', DateFormat('yyyy/MM/dd', 'en').format(AppState.i.promiseFor(_pk)!)),
              _row('الوقت المتبقي', _remaining(), valueColor: statusColor),
            ]),
          ),
          const SizedBox(height: 12),
          _section('المعلومات الفنية للاشتراك', Icons.router_outlined, [
            Row(
              children: [
                Expanded(
                  child: _metric(
                    'الحالة',
                    _ontStatus == 'Up' || sub.connected
                        ? 'Up — متصل'
                        : 'Down — غير متصل',
                    _ontStatus == 'Up' || sub.connected
                        ? Colors.green
                        : Colors.red,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _metric(
                    'قدرة الاستقبال',
                    _rxPower == null
                        ? '—'
                        : '${_rxPower!.toStringAsFixed(2)} dBm · ${_rxPower! >= -25 ? 'ممتازة' : 'ضعيفة'}',
                    _rxPower == null
                        ? Colors.teal
                        : _rxPower! >= -25
                            ? Colors.green
                            : Colors.red,
                  ),
                ),
              ],
            ),
            _row('FAT', _value(_device?['fat'])),
            _row('FDT', _value(_device?['fdt'])),
            _row('الشركة المصنعة', _value(_device?['ontVendor'])),
            _row('الرقم التسلسلي', _value(_device?['ontSerial'])),
          ]),
          const SizedBox(height: 10),
          const Text(
            'التجديد/التمديد يُنفَّذان من محفظتك عبر البوابة بعد تأكيدك. الدين والتسديد يُحفظان محلياً مع نسخ Drive/iCloud.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12),
          ),
        ],
      ),
      bottomNavigationBar: GlassNavBar(
        order: GlassNavBar.savedOrder(),
        selected: 1,
        onSelect: (index) {
          Navigator.pop(context);
          if (index != 1) widget.onNavigate?.call(index);
        },
      ),
    );
  }

  Future<void> _shareDetails() => _openWhatsAppMessage([
        'اسم المشترك: ${sub.name}',
        'سعر الاشتراك الحالي: ${_money(sub.price)}',
        'تاريخ التفعيل: ${_waDate(sub.periodBegin)}',
        'تاريخ الانتهاء: ${_waDate(sub.periodEnd)}',
        'المتبقي: ${_waRemaining()}',
        'الدين: ${sub.debt > 0 ? _money(sub.debt) : 'لا يوجد دين'}',
        'اليوزر: ${sub.username.isEmpty ? 'غير متوفر' : sub.username}',
      ].join('\n'));

  void _showHistory() {
    final customerId = sub.raw['_legacy'] is Map
        ? '${(sub.raw['_legacy'] as Map)['id'] ?? ''}'
        : '';
    final records = <Map<String, dynamic>>[
      ...AppState.i.portalHistory(sub.portalId),
      if (customerId.isNotEmpty)
        ...AppState.i.transactions
            .where((e) => '${e['customerId'] ?? ''}' == customerId),
    ]..sort((a, b) =>
        '${b['createdAt'] ?? ''}'.compareTo('${a['createdAt'] ?? ''}'));
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) =>
          _SubscriberHistoryScreen(name: sub.name, records: records),
    ));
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

  /// المبالغ بالآلاف: 35 → 35,000 (أقل من 1000 تُضرب بـ 1000، والصفر يبقى صفراً)
  double? _thousands(double? v) =>
      v == null ? null : (v > 0 && v < 1000 ? v * 1000 : v);

  Future<void> _editData() async {
    final phoneC = TextEditingController(text: sub.phone);
    final debtC = TextEditingController(
        text: sub.debt == sub.debt.roundToDouble()
            ? sub.debt.toStringAsFixed(0)
            : sub.debt.toString());
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => Directionality(
        textDirection: ui.TextDirection.rtl,
        child: AlertDialog(
          title: const Text('تعديل بيانات المشترك'),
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
                decoration: const InputDecoration(
                    labelText: 'رقم الهاتف', border: OutlineInputBorder()),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: debtC,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                    labelText: 'الدين الحالي (د.ع)',
                    helperText: 'اكتب الدين الصحيح (35 = 35,000)، يُسجَّل الفرق بالسجل',
                    border: OutlineInputBorder()),
              ),
            ]),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('إلغاء')),
            FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('حفظ')),
          ],
        ),
      ),
    );
    if (ok != true || !mounted) return;
    final phone = phoneC.text.trim();
    final digits = debtC.text.trim().replaceAllMapped(
        RegExp(r'[٠-٩]'), (m) => '${m[0]!.codeUnitAt(0) - 0x0660}');
    final target = _thousands(double.tryParse(digits.replaceAll(',', ''))) ?? sub.debt;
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
    final id = sub.portalId.isEmpty ? sub.id : sub.portalId;
    if (target != sub.debt) {
      if (target < sub.debt) {
        final diff = sub.debt - target;
        final received = await showDialog<bool>(
          context: context,
          builder: (context) => Directionality(
            textDirection: ui.TextDirection.rtl,
            child: AlertDialog(
              title: const Text('نوع التخفيض'),
              content: Text(
                  'الدين ينقص ${diff.toStringAsFixed(0)} د.ع. هل هذا المبلغ استلمته من المشترك، أو إسقاط بدون استلام؟'),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(context, false),
                    child: const Text('إسقاط')),
                FilledButton(
                    onPressed: () => Navigator.pop(context, true),
                    child: const Text('استلمته (قبض)')),
              ],
            ),
          ),
        );
        if (received == null || !mounted) return;
        if (received) {
          await AppState.i.addPayment(id, diff,
              username: sub.username, note: 'دفعة من تعديل الدين');
          sub.debt = target;
        } else {
          sub.debt =
              await AppState.i.setDebt(id, target, username: sub.username);
        }
      } else {
        sub.debt =
            await AppState.i.setDebt(id, target, username: sub.username);
      }
    }
    if (!mounted) return;
    setState(() {});
    if (!silent) await showSuccessCheck(context, 'تم حفظ التعديل');
  }

  Future<void> _manageDebt() async {
    final c = TextEditingController(
        text: sub.debt > 0 ? sub.debt.toStringAsFixed(0) : '');
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => Directionality(
        textDirection: ui.TextDirection.rtl,
        child: AlertDialog(
          title: const Row(children: [
            Icon(Icons.money_off_csred_outlined, color: Color(0xFFE94242)),
            SizedBox(width: 10),
            Text('إدارة المديونية'),
          ]),
          content: TextField(
            controller: c,
            keyboardType: TextInputType.number,
            autofocus: true,
            decoration: InputDecoration(
              labelText: 'مبلغ المديونية',
              prefixIcon: const Icon(Icons.money_off_csred_outlined,
                  color: Color(0xFFE94242)),
              helperText:
                  'اكتب الدين الصحيح الحالي (35 = 35,000)؛ يُسجَّل الفرق بالسجل. اتركه 0 لتصفير الدين.',
              helperMaxLines: 2,
              border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14)),
            ),
          ),
          actions: [
            FilledButton.icon(
                onPressed: () => Navigator.pop(context, true),
                icon: const Icon(Icons.save_outlined),
                label: const Text('حفظ')),
            TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('إلغاء')),
          ],
        ),
      ),
    );
    if (ok != true || !mounted) return;
    final digits = c.text.trim().replaceAllMapped(
        RegExp(r'[٠-٩]'), (m) => '${m[0]!.codeUnitAt(0) - 0x0660}');
    final target = _thousands(double.tryParse(digits.replaceAll(',', ''))) ?? 0;
    await _applyDebtTarget(target);
  }

  Future<void> _deleteSubscriber() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => Directionality(
        textDirection: ui.TextDirection.rtl,
        child: AlertDialog(
          title: const Text('تأكيد الحذف'),
          content: Text(
              'هل أنت متأكد من حذف المشترك ${sub.name}؟\n\nسيتم حذف جميع بيانات المشترك وسجل معاملاته.'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('حذف',
                    style: TextStyle(color: Color(0xFFE94242)))),
            TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('إلغاء')),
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

  void _unsupportedPortalAction() => showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('الإجراء غير متاح'),
          content: const Text(
            'هذا الإجراء يحتاج طلباً مؤكداً من بوابة المشروع الوطني. تفاصيل API المتاحة حالياً للقراءة فقط؛ لذلك لم أرسل أي أمر تغيير.',
            textAlign: TextAlign.right,
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('إغلاق'),
            ),
          ],
        ),
      );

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

  Widget _section(String title, IconData icon, List<Widget> children) => Card(
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(icon, color: Theme.of(context).colorScheme.primary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      title,
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ],
              ),
              const Divider(height: 20),
              ...children,
            ],
          ),
        ),
      );

  Widget _row(String label, String value,
          {Color? valueColor, bool copy = false, String? linkUrl}) =>
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 7),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Text(
                label,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            const SizedBox(width: 12),
            Flexible(
              child: linkUrl != null
                  ? InkWell(
                      borderRadius: BorderRadius.circular(8),
                      onTap: () => launchUrl(Uri.parse(linkUrl),
                          mode: LaunchMode.externalApplication),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.open_in_browser_rounded,
                              size: 22, color: Theme.of(context).colorScheme.primary),
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              value,
                              style: TextStyle(
                                fontWeight: FontWeight.w600,
                                color: Theme.of(context).colorScheme.primary,
                                decoration: TextDecoration.underline,
                                decorationColor: Theme.of(context).colorScheme.primary,
                              ),
                            ),
                          ),
                        ],
                      ),
                    )
                  : Text(
                      value.isEmpty ? '—' : value,
                      textAlign: TextAlign.end,
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        color: valueColor,
                      ),
                    ),
            ),
            if (copy)
              InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: () {
                  Clipboard.setData(ClipboardData(text: value));
                  _toast('تم النسخ');
                },
                child: const Padding(
                  padding: EdgeInsets.all(4),
                  child: Icon(Icons.copy_rounded, size: 20),
                ),
              ),
          ],
        ),
      );

  Widget _metric(String label, String value, Color color) => Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: color.withOpacity(.09),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: color.withOpacity(.25)),
        ),
        child: Column(
          children: [
            Text(label, style: const TextStyle(fontSize: 12)),
            const SizedBox(height: 5),
            Text(
              value,
              textAlign: TextAlign.center,
              style: TextStyle(color: color, fontWeight: FontWeight.bold),
            ),
          ],
        ),
      );

  Widget _action(
    String label,
    IconData icon,
    Color color,
    VoidCallback onTap,
  ) =>
      FilledButton.tonal(
        style: FilledButton.styleFrom(
          foregroundColor: color,
          padding: const EdgeInsets.symmetric(vertical: 12),
        ),
        onPressed: onTap,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [Icon(icon), const SizedBox(height: 4), Text(label)],
        ),
      );
}


class _SubscriberHistoryScreen extends StatelessWidget {
  final String name;
  final List<Map<String, dynamic>> records;
  const _SubscriberHistoryScreen({required this.name, required this.records});

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    String money(num v) => NumberFormat('#,###', 'en').format(v);
    return Scaffold(
      appBar: AppBar(title: Text('سجل $name', overflow: TextOverflow.ellipsis)),
      body: records.isEmpty
          ? const Center(child: Text('لا توجد حركات مسجلة لهذا المشترك بعد'))
          : ListView.builder(
              padding: const EdgeInsets.all(14),
              itemCount: records.length,
              itemBuilder: (context, i) {
                final e = records[i];
                final pay = e['type'] == 'income';
                final amount = (e['amount'] as num?) ?? 0;
                final color =
                    pay ? const Color(0xFF2E9E6B) : const Color(0xFFE5484D);
                final note = '${e['description'] ?? ''}'.trim();
                return Card(
                  margin: const EdgeInsets.only(bottom: 10),
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Row(
                      children: [
                        Container(
                          width: 42,
                          height: 42,
                          decoration: BoxDecoration(
                            color: color.withOpacity(.14),
                            shape: BoxShape.circle,
                          ),
                          child: Icon(
                              pay
                                  ? Icons.account_balance_wallet_rounded
                                  : Icons.add_rounded,
                              color: color),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                  '${pay ? 'تسديد' : 'إضافة دين'} ${money(amount)}',
                                  style: const TextStyle(
                                      fontSize: 16,
                                      fontWeight: FontWeight.w800)),
                              if (e['remaining'] != null)
                                Text('المتبقي : ${money(e['remaining'] as num)}',
                                    style: TextStyle(
                                        color: colors.onSurfaceVariant)),
                              Text('التاريخ : ${e['date'] ?? ''}',
                                  style: TextStyle(
                                      color: colors.onSurfaceVariant,
                                      fontSize: 12)),
                              if (note.isNotEmpty)
                                Text(note,
                                    style: TextStyle(
                                        color: colors.onSurfaceVariant,
                                        fontSize: 12)),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
    );
  }
}
