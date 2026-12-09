import 'dart:async';
import '../core/i18n.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../services/app_state.dart';
import '../services/card_fill_script.dart';
import '../services/card_vault.dart';
import '../services/ftth_api.dart';
import '../services/local_auth.dart';
import '../core/semantic_colors.dart';

/// صفحة الدفع ببطاقة عبر «تبادل» داخل التطبيق.
/// يمكن حفظ البطاقة محلياً (Keychain) لتعبئتها؛ رمز CVV لا يُحفظ أبداً ويدخله المستخدم بنفسه.
///
/// السبب الجذري لمشكلة «البطاقة ما ترجع»: التعبئة كانت مشروطة ببصمة الوجه، والبصمة ما تنطلب إلا من أيقونة
/// صغيرة بالشريط، فمؤقت التعبئة التلقائية كان يتوقف بأول محاولة بكل صفحة دفع جديدة. وWKWebView نفسه
/// ما يعرض بطاقات الآيفون المحفوظة (AutoFill البطاقات خاص بـ Safari)، والإطار المحمي من نطاق آخر ما ينعبّى.
/// الحل: فحص الصفحة تلقائياً وعرض «عبّي البطاقة» بضغطة وحدة (Face ID ثم تعبئة)، وإذا الحقول محمية أو
/// ما انلقت: الدفع بـ Safari داخل التطبيق مع بطاقات الآيفون المحفوظة (AutoFill الرسمي)، ويتذكر اختيارك.
/// ما نضغط «دفع» أبداً بدل المستخدم.
/// تُرجع true عند الوصول لصفحة حالة الدفع (أو بعد «تحقق» من Safari)، وfalse عند الإغلاق اليدوي.
class TabadulPaymentScreen extends StatefulWidget {
  final String paymentUrl;
  const TabadulPaymentScreen({super.key, required this.paymentUrl});
  @override
  State<TabadulPaymentScreen> createState() => _TabadulPaymentScreenState();
}

class _TabadulPaymentScreenState extends State<TabadulPaymentScreen> {
  static const _ua = 'Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) '
      'AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1';
  late final WebViewController _c;
  int _progress = 0;
  bool _error = false;
  bool _done = false;
  bool _confirmingClose = false;
  bool _statusWhileClosing = false;
  SavedCard? _card;
  List<SavedCard> _cards = const [];
  int _fillTry = 0;
  Timer? _fillTimer;
  // يمنع سباق «البطاقة لم تُحمَّل بعد» عند انتهاء تحميل أول صفحة
  late final Future<void> _cardsReady;
  bool _authed = false; // بصمة الوجه مرة واحدة لكل جلسة دفع
  bool _blockedFrames = false; // حقول البطاقة داخل إطار خارجي محمي
  bool _fieldsFound = false; // حقل رقم البطاقة ظهر بالصفحة (قابل للتعبئة)
  bool _probeDone = false; // خلصت محاولات الفحص لهذي الصفحة
  bool _filled = false; // انعبّت البطاقة بهذي الجلسة
  bool _inSafari = false; // الدفع انفتح بـ Safari: نوقف الصفحة الداخلية حتى ما ينكرر الدفع
  String _diag = '';

  static const _prefKey = 'tabadulOpenInSafari';
  bool get _preferSafari => AppState.i.settings[_prefKey] == true;

  Future<void> _loadCards() async {
    final l = await CardVault.all();
    final d = await CardVault.load();
    if (mounted) {
      setState(() {
        _cards = l;
        _card = d;
      });
    }
  }

  Future<bool> _auth() async {
    if (_authed) return true;
    final ok = await LocalAuthService.instance
        .confirmSensitive('تأكيد هويتك لاستخدام البطاقة المحفوظة');
    if (ok) _authed = true;
    return ok;
  }

  @override
  void dispose() {
    _fillTimer?.cancel();
    super.dispose();
  }

  void _finish(bool reached) {
    if (_done) return;
    _done = true;
    if (mounted) Navigator.of(context).pop(reached);
  }

  /// فحص/تعبئة حقول البطاقة بالصفحة والإطارات من نفس النطاق فقط (الإطار المحمي من نطاق آخر ما نتجاوزه).
  /// التعبئة تحتاج Face ID مرة وحدة بالجلسة، وما تلمس CVV ولا تضغط «دفع». يرجع عدد الحقول المعبّأة.
  Future<int> _fill({bool quiet = true, bool needAuth = false, bool probeOnly = false}) async {
    await _cardsReady;
    final c = _card;
    if (!probeOnly) {
      if (c == null) return 0;
      if (needAuth && !await _auth()) return 0;
      if (!_authed) return 0; // لا تعبئة بدون بصمة الوجه
    }
    try {
      final r = await _c.runJavaScriptReturningResult(probeOnly || c == null
          ? CardFillScript.probe()
          : CardFillScript.fill(c.number, c.month, c.year, c.name));
      final st = CardFillScript.parse(r);
      if (st.isEmpty) return 0;
      final n = st['filled'] ?? 0;
      final blocked = st['blocked'] ?? 0;
      final number = st['number'] ?? 0;
      if (mounted) {
        setState(() {
          _fieldsFound = number > 0;
          _blockedFrames = number == 0 && blocked > 0;
          if (n > 0) _filled = true;
          _diag = Tr.p('حقول بطاقة: {0} · إطارات: {1} · محمية: {2}', [st['fields'], st['frames'], blocked]);
        });
      }
      if (!quiet && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(n > 0
                ? 'انعبّت البطاقة. دخّل CVV بنفسك واضغط دفع'
                : blocked > 0
                    ? 'حقول البطاقة داخل إطار محمي من بوابة الدفع والتطبيق ما يكدر يعبّيها. ادفع بـ Safari (بطاقات الآيفون المحفوظة)'
                    : 'ما لقيت حقول البطاقة بالصفحة بعد. انتظر تحميلها وجرّب مرة ثانية')));
      }
      return n;
    } catch (_) {
      return 0;
    }
  }

  /// بضغطة وحدة: Face ID ثم تعبئة.
  Future<void> _fillNow() => _fill(quiet: false, needAuth: true);

  /// بديل رسمي: Safari داخل التطبيق (SFSafariViewController) يدعم AutoFill للبطاقات المحفوظة في iOS
  /// ويعمل مع الإطارات المحمية و3D Secure. التحقق من الدفع بعده يتم من البوابة.
  Future<void> _openSafari() async {
    if (!mounted || _done || _inSafari || _confirmingClose) return;
    // اقفل مسار الدفع الداخلي فوراً، قبل أي انتظار أو طلب فتح خارجي.
    _fillTimer?.cancel();
    setState(() => _inSafari = true);
    bool opened;
    try {
      await _c.loadHtmlString('<html><body></body></html>');
      if (!mounted || _done) return;
      opened = await launchUrl(Uri.parse(widget.paymentUrl),
          mode: LaunchMode.inAppBrowserView);
    } catch (_) {
      opened = false;
    }
    if (!mounted || _done) return;
    if (!opened) {
      _resumeWebPayment();
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(Tr.t('ما نجح فتح Safari، كمّل هنا'))));
      return;
    }
    var remember = _preferSafari;
    final done = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (d) => StatefulBuilder(
        builder: (d, setS) => AlertDialog(
          title: Text(Tr.t('الدفع عبر Safari')),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            const Text(
                'كمّل الدفع بنافذة Safari. بطاقات الآيفون المحفوظة تطلع فوق الكيبورد (بـ Face ID). '
                'بعد ما تخلص سكّر Safari واضغط «تحقق». لا تعيد الدفع إذا تأخر التفعيل.'),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: remember,
              onChanged: (v) => setS(() => remember = v == true),
              title: Text(Tr.t('افتح صفحة الدفع بـ Safari كل مرة')),
            ),
          ]),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(d, false),
                child: Text(Tr.t('ما دفعت، رجّعني'))),
            FilledButton(
                onPressed: () => Navigator.pop(d, true),
                child: Text(Tr.t('خلصت، تحقق'))),
          ],
        ),
      ),
    );
    if (remember != _preferSafari) await AppState.i.setSetting(_prefKey, remember);
    // «تحقق»: التطبيق يتحقق من البوابة قبل أي تسجيل، فما يتكرر التفعيل ولا الخصم.
    if (done == true) {
      _finish(true);
    } else if (mounted) {
      // ما دفع بـ Safari: نرجّع صفحة الدفع هنا
      _resumeWebPayment();
    }
  }

  void _resumeWebPayment() {
    setState(() => _inSafari = false);
    unawaited(_c.loadRequest(Uri.parse(widget.paymentUrl)));
  }

  Future<void> _manageCards() async {
    await _cardsReady;
    if (_cards.isNotEmpty && !await _auth()) return;
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setS) {
        Future<void> reload() async {
          await _loadCards();
          setS(() {});
        }

        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Text(Tr.t('البطاقات المحفوظة'),
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
              const SizedBox(height: 4),
              Text(Tr.t('تُحفظ في Keychain على جهازك فقط، ولا يُحفظ CVV أبداً.'),
                  style: TextStyle(fontSize: 12)),
              const SizedBox(height: 8),
              for (final c in _cards)
                ListTile(
                  leading: Icon(
                      c.id == _card?.id
                          ? Icons.radio_button_checked
                          : Icons.radio_button_off,
                      color: Theme.of(ctx).colorScheme.primary),
                  title: Text('•••• ${c.last4}',
                      textDirection: TextDirection.ltr),
                  subtitle: Text('${c.month}/${c.year}'
                      '${c.name.isEmpty ? '' : ' · ${c.name}'}'
                      '${c.id == _card?.id ? ' · افتراضية' : ''}'),
                  onTap: () async {
                    await CardVault.setDefault(c.id);
                    await reload();
                  },
                  trailing: IconButton(
                    icon: const Icon(Icons.delete_outline),
                    onPressed: () async {
                      await CardVault.remove(c.id);
                      await reload();
                    },
                  ),
                ),
              if (_cards.isEmpty)
                Padding(
                    padding: EdgeInsets.all(12),
                    child: Text(Tr.t('ماكو بطاقة محفوظة'))),
              const SizedBox(height: 4),
              FilledButton.icon(
                icon: const Icon(Icons.add_card_rounded),
                label: Text(Tr.t('إضافة بطاقة')),
                onPressed: () async {
                  await _cardDialog();
                  await reload();
                },
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(Tr.t('افتح صفحة الدفع بـ Safari مباشرة')),
                subtitle: Text(Tr.t('يستعمل بطاقات الآيفون المحفوظة (AutoFill الرسمي بـ Face ID)')),
                value: _preferSafari,
                onChanged: (v) async {
                  await AppState.i.setSetting(_prefKey, v);
                  setS(() {});
                },
              ),
              if (_diag.isNotEmpty)
                Text(Tr.p('فحص الصفحة: {0}', [_diag]),
                    style: TextStyle(fontSize: 11, color: Theme.of(ctx).colorScheme.onSurfaceVariant)),
            ]),
          ),
        );
      }),
    );
  }

  Future<void> _cardDialog() async {
    final numC = TextEditingController();
    final exp = TextEditingController();
    final name = TextEditingController();
    String? err;
    final res = await showDialog<String>(
      context: context,
      builder: (d) => StatefulBuilder(
        builder: (d, setS) => AlertDialog(
          title: Text(Tr.t('البطاقة المحفوظة')),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Text(
                  'تُحفظ على جهازك بس (Keychain). رمز CVV لا يُحفظ، تدخله بنفسك كل مرة.',
                  style: TextStyle(fontSize: 12)),
              const SizedBox(height: 10),
              TextField(
                controller: numC,
                keyboardType: TextInputType.number,
                textDirection: TextDirection.ltr,
                decoration: InputDecoration(labelText: Tr.t('رقم البطاقة')),
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                maxLength: 19,
              ),
              TextField(
                controller: exp,
                keyboardType: TextInputType.number,
                textDirection: TextDirection.ltr,
                decoration:
                    InputDecoration(labelText: Tr.t('الانتهاء (MM/YY)')),
                maxLength: 5,
              ),
              TextField(
                controller: name,
                textDirection: TextDirection.ltr,
                decoration:
                    InputDecoration(labelText: Tr.t('الاسم على البطاقة (اختياري)')),
              ),
              if (err != null)
                Text(err!, style: TextStyle(color: SemanticColors.of(context).bad)),
            ]),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(d), child: Text(Tr.t('إلغاء'))),
            FilledButton(
              onPressed: () {
                final n = numC.text.replaceAll(RegExp(r'\D'), '');
                final m = RegExp(r'^(\d{2})\s*/?\s*(\d{2})$')
                    .firstMatch(exp.text.trim());
                if (n.length < 13 || n.length > 19 || m == null ||
                    int.parse(m[1]!) < 1 || int.parse(m[1]!) > 12) {
                  setS(() => err = 'تحقق من رقم البطاقة وتاريخ الانتهاء');
                  return;
                }
                Navigator.pop(d, 'ok');
              },
              child: Text(Tr.t('حفظ')),
            ),
          ],
        ),
      ),
    );
    if (res == 'del') {
      await CardVault.clear();
      await _loadCards();
    } else if (res == 'ok') {
      final n = numC.text.replaceAll(RegExp(r'\D'), '');
      final m = RegExp(r'^(\d{2})\s*/?\s*(\d{2})$').firstMatch(exp.text.trim())!;
      final c = SavedCard(n, m[1]!, m[2]!, name.text.trim());
      await CardVault.save(c, makeDefault: _cards.isEmpty);
      await _loadCards();
      _authed = true; // المستخدم أدخلها للتو
      if (mounted) unawaited(_fill(quiet: false));
    }
  }

  @override
  void initState() {
    super.initState();
    _cardsReady = _loadCards();
    _c = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setUserAgent(_ua)
      ..setNavigationDelegate(NavigationDelegate(
        onProgress: (p) {
          if (mounted) setState(() => _progress = p);
        },
        onPageFinished: (_) {
          if (_inSafari) return;
          // الحقول تنبني متأخرة أحياناً: نفحص كل 0.9 ثانية (10 مرات). بعد Face ID بالجلسة نعبّي مباشرة؛
          // قبلها نفحص بس حتى يطلع زر «عبّي البطاقة»، أو بديل Safari إذا الحقول محمية/ما انلقت.
          _fillTry = 0;
          _probeDone = false;
          _fillTimer?.cancel();
          _fillTimer =
              Timer.periodic(const Duration(milliseconds: 900), (t) async {
            await _cardsReady;
            if (!mounted || _inSafari) {
              t.cancel();
              return;
            }
            if (++_fillTry > 10) {
              t.cancel();
              if (mounted) setState(() => _probeDone = true);
              return;
            }
            if (_authed && _card != null) {
              if (await _fill() > 0) t.cancel();
            } else {
              await _fill(probeOnly: true);
              if (_fieldsFound) t.cancel();
            }
          });
          // يضمن ظهور الكيبورد عند لمس حقل الإدخال
          _c.runJavaScript(
              "document.addEventListener('touchend',function(e){var t=e.target.closest&&e.target.closest('input:not([type=checkbox]):not([type=radio]):not([type=button]),textarea');if(t&&document.activeElement!==t){t.focus();}},true);");
        },
        onPageStarted: (_) {
          if (mounted) setState(() => _error = false);
        },
        onWebResourceError: (e) {
          if ((e.isForMainFrame ?? true) && mounted) {
            setState(() => _error = true);
          }
        },
        onNavigationRequest: (r) {
          // الرجوع لصفحة حالة الدفع = انتهت العملية (نجاحاً أو فشلاً)، والتحقق يتم من البوابة
          if (r.isMainFrame && r.url.startsWith(FtthApi.tabadulStatusUrl)) {
            if (!_inSafari) {
              if (_confirmingClose) {
                _statusWhileClosing = true;
              } else {
                _finish(true);
              }
            }
            return NavigationDecision.prevent;
          }
          // صفحات الدفع وبنك المصدر (3D Secure) بروتوكول آمن فقط
          // about:blank = إيقاف الصفحة الداخلية بعد فتح Safari (حتى ما ينكرر الدفع)
          return r.url.startsWith('https://') || r.url == 'about:blank'
              ? NavigationDecision.navigate
              : NavigationDecision.prevent;
        },
      ));
    if (_preferSafari) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _openSafari());
    } else {
      unawaited(_c.loadRequest(Uri.parse(widget.paymentUrl)));
    }
  }

  Future<void> _confirmClose() async {
    if (_confirmingClose || _inSafari || _done) return;
    _confirmingClose = true;
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: Text(Tr.t('إغلاق صفحة الدفع؟')),
        content: const Text(
            'إذا كنت دفعت وما اكتملت العملية، سيتحقق التطبيق من البوابة بعد الإغلاق.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(Tr.t('رجوع'))),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(Tr.t('إغلاق'))),
        ],
      ),
    );
    _confirmingClose = false;
    if (_statusWhileClosing) {
      _finish(true);
    } else if (ok == true) {
      _finish(false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _confirmClose();
        },
        child: Scaffold(
          appBar: AppBar(
            title: Text(Tr.t('الدفع عبر تبادل')),
            centerTitle: true,
            leading: IconButton(
                icon: const Icon(Icons.close),
                onPressed: _inSafari ? null : _confirmClose),
            actions: [
              if (_card != null)
                IconButton(
                  tooltip: Tr.t('تعبئة البطاقة'),
                  icon: const Icon(Icons.auto_fix_high_rounded),
                  onPressed: _inSafari ? null : _fillNow,
                ),
              IconButton(
                tooltip: _card == null
                    ? 'حفظ بطاقة'
                    : Tr.p('البطاقة •••• {0}', [_card!.last4]),
                icon: Icon(_card == null
                    ? Icons.add_card_rounded
                    : Icons.credit_card_rounded),
                onPressed: _inSafari ? null : _manageCards,
              ),
              IconButton(
                tooltip: Tr.t('فتح بـ Safari (AutoFill الرسمي)'),
                icon: const Icon(Icons.open_in_browser_rounded),
                onPressed: _inSafari ? null : _openSafari,
              ),
            ],
          ),
          body: Column(children: [
            if (_progress < 100) LinearProgressIndicator(value: _progress / 100),
            if (_inSafari)
              Container(
                width: double.infinity,
                color: SemanticColors.of(context).info.withOpacity(.12),
                padding: const EdgeInsets.all(10),
                child: Text(Tr.t('الدفع مفتوح بـ Safari. الصفحة هنا متوقفة حتى ما ينكرر الدفع.'),
                    style: TextStyle(fontSize: 12)),
              ),
            if (!_inSafari && _card != null && _fieldsFound && !_filled)
              Material(
                color: SemanticColors.of(context).ok.withOpacity(.12),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 6, 8, 6),
                  child: Row(children: [
                    const Icon(Icons.credit_card_rounded, size: 20),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(Tr.p('البطاقة •••• {0} جاهزة', [_card!.last4]),
                          textDirection: TextDirection.rtl,
                          style: const TextStyle(fontWeight: FontWeight.w700)),
                    ),
                    FilledButton.icon(
                      key: const ValueKey('tabadul-fill'),
                      onPressed: _fillNow,
                      icon: const Icon(Icons.face_rounded, size: 18),
                      label: Text(Tr.t('عبّي البطاقة')),
                    ),
                  ]),
                ),
              ),
            if (!_inSafari && !_fieldsFound && !_blockedFrames && _probeDone)
              Container(
                width: double.infinity,
                color: SemanticColors.of(context).warn.withOpacity(.12),
                padding: const EdgeInsets.all(10),
                child: Row(children: [
                  const Expanded(
                    child: Text(
                        'ما لقيت حقول البطاقة بالصفحة حتى أعبّيها. تكدر تدفع بـ Safari وتستعمل بطاقات الآيفون المحفوظة.',
                        style: TextStyle(fontSize: 12)),
                  ),
                  TextButton(onPressed: _openSafari, child: Text(Tr.t('فتح بـ Safari'))),
                ]),
              ),
            if (_blockedFrames && !_inSafari)
              Container(
                width: double.infinity,
                color: SemanticColors.of(context).warn.withOpacity(.15),
                padding: const EdgeInsets.all(10),
                child: Row(children: [
                  const Expanded(
                    child: Text(
                        'حقول البطاقة داخل إطار محمي من بوابة الدفع، والتطبيق ما يكدر يعبّيها (حماية مقصودة). ادفع بـ Safari وتطلع بطاقات الآيفون المحفوظة.',
                        style: TextStyle(fontSize: 12)),
                  ),
                  TextButton(
                      onPressed: _openSafari, child: Text(Tr.t('فتح بـ Safari'))),
                ]),
              ),
            Expanded(
              child: AbsorbPointer(
                absorbing: _inSafari,
                child: _error
                    ? Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(Tr.t('ما نجح تحميل صفحة الدفع، تحقق من الإنترنت')),
                            TextButton(
                              onPressed: () => _c.reload(),
                              child: Text(Tr.t('إعادة المحاولة')),
                            ),
                          ],
                        ),
                      )
                    : WebViewWidget(controller: _c),
              ),
            ),
          ]),
        ),
      );
}
