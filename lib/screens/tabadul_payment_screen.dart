import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../services/card_vault.dart';
import '../services/ftth_api.dart';
import '../services/local_auth.dart';
import '../core/semantic_colors.dart';

/// صفحة الدفع ببطاقة عبر «تبادل» داخل التطبيق.
/// يمكن حفظ البطاقة محلياً (Keychain) لتعبئتها تلقائياً؛ رمز CVV لا يُحفظ أبداً ويدخله المستخدم بنفسه.
/// تُرجع true عند الوصول لصفحة حالة الدفع، وfalse عند الإغلاق اليدوي.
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
  SavedCard? _card;
  List<SavedCard> _cards = const [];
  int _fillTry = 0;
  Timer? _fillTimer;
  // يمنع سباق «البطاقة لم تُحمَّل بعد» عند انتهاء تحميل أول صفحة
  late final Future<void> _cardsReady;
  bool _authed = false; // بصمة الوجه مرة واحدة لكل جلسة دفع
  bool _blockedFrames = false; // حقول البطاقة داخل إطار خارجي محمي
  // ignore: unused_field
  String _diag = '';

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

  /// يعبّي حقول البطاقة في الصفحة وفي الإطارات من نفس النطاق فقط.
  /// الإطارات من نطاق آخر (iframe خارجي) تمنعها المتصفحات عمداً، ولا نحاول تجاوزها.
  /// يرجع عدد الحقول المعبّأة، ويحدّث _blockedFrames/_diag.
  Future<int> _fill({bool quiet = true, bool needAuth = false}) async {
    await _cardsReady;
    final c = _card;
    if (c == null) return 0;
    if (needAuth && !await _auth()) return 0;
    if (!_authed) return 0; // لا تعبئة بدون بصمة الوجه
    final js = '''
(function(NUM,MM,YY,NAME){
 function setv(el,v){
  if(!el||el.value===v) return 0;
  var w=el.ownerDocument.defaultView||window;
  var proto=el.tagName==='SELECT'?w.HTMLSelectElement.prototype:w.HTMLInputElement.prototype;
  Object.getOwnPropertyDescriptor(proto,'value').set.call(el,v);
  ['input','change','blur'].forEach(function(t){el.dispatchEvent(new w.Event(t,{bubbles:true}));});
  return 1;}
 function pick(el,v){
  if(el.tagName!=='SELECT') return setv(el,v);
  for(var i=0;i<el.options.length;i++){var o=el.options[i];
   if(o.value===v||o.text.trim()===v||parseInt(o.value)===parseInt(v)||(v.length===2&&o.value==='20'+v)){return setv(el,o.value);}}
  return 0;}
 function at(e){return ((e.autocomplete||'')+' '+(e.name||'')+' '+(e.id||'')+' '+(e.placeholder||'')+' '+(e.getAttribute('aria-label')||'')+' '+(e.getAttribute('data-name')||'')).toLowerCase();}
 var st={filled:0,inputs:0,frames:0,blocked:0};
 function scan(doc,depth){
  [].slice.call(doc.querySelectorAll('input,select')).forEach(function(e){
   if(e.disabled||/hidden|checkbox|radio|submit|button/.test(e.type)) return;
   st.inputs++;
   var a=at(e);
   if(/cc-number|card.?(number|no)|cardnumber|\\bpan\\b/.test(a)) st.filled+=setv(e,NUM);
   else if(/cc-name|holder|name.?on.?card/.test(a)) st.filled+=NAME?setv(e,NAME):0;
   else if(/cc-exp-month|exp.?month|expmonth|\\bmm\\b/.test(a)) st.filled+=pick(e,MM);
   else if(/cc-exp-year|exp.?year|expyear|\\byy(yy)?\\b/.test(a)) st.filled+=pick(e,YY);
   else if(/cc-exp|expir|\\bexp\\b/.test(a)) st.filled+=setv(e,MM+'/'+YY);
  });
  if(depth>3) return;
  [].slice.call(doc.querySelectorAll('iframe,frame')).forEach(function(f){
   st.frames++;
   var d=null; try{d=f.contentDocument;}catch(x){d=null;}
   if(d&&d.body) scan(d,depth+1); else st.blocked++;
  });
 }
 try{scan(document,0);}catch(x){}
 return JSON.stringify(st);
})(${jsonEncode(c.number)},${jsonEncode(c.month)},${jsonEncode(c.year)},${jsonEncode(c.name)})
''';
    try {
      final r = await _c.runJavaScriptReturningResult(js);
      Map st;
      try {
        dynamic d = jsonDecode('$r');
        if (d is String) d = jsonDecode(d);
        st = d as Map;
      } catch (_) {
        return 0;
      }
      final n = (st['filled'] as num?)?.toInt() ?? 0;
      final blocked = (st['blocked'] as num?)?.toInt() ?? 0;
      final inputs = (st['inputs'] as num?)?.toInt() ?? 0;
      if (mounted) {
        setState(() {
          _blockedFrames = n == 0 && blocked > 0;
          _diag = 'حقول: $inputs · إطارات: ${st['frames']} · محمية: $blocked';
        });
      }
      if (!quiet && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(n > 0
                ? 'تمت تعبئة البطاقة، أدخل رمز CVV بنفسك'
                : blocked > 0
                    ? 'حقول البطاقة داخل إطار محمي من نطاق آخر ولا يمكن تعبئتها من التطبيق. استخدم «فتح بـ Safari» (AutoFill الرسمي) أو أدخلها يدوياً'
                    : 'ما لقيت حقول البطاقة بالصفحة بعد. انتظر تحميلها ثم أعد المحاولة')));
      }
      return n;
    } catch (_) {
      return 0;
    }
  }

  /// بديل رسمي: Safari داخل التطبيق (SFSafariViewController) يدعم AutoFill للبطاقات المحفوظة في iOS
  /// ويعمل مع الإطارات المحمية و3D Secure. التحقق من الدفع بعده يتم من البوابة.
  Future<void> _openSafari() async {
    final ok = await launchUrl(Uri.parse(widget.paymentUrl),
        mode: LaunchMode.inAppBrowserView);
    if (!ok || !mounted) return;
    final done = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (d) => AlertDialog(
        title: const Text('الدفع عبر Safari'),
        content: const Text(
            'أكمل الدفع في نافذة Safari ثم اضغط «تحقق». لا تعيد الدفع إذا تأخر التفعيل.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(d, false),
              child: const Text('رجوع')),
          FilledButton(
              onPressed: () => Navigator.pop(d, true),
              child: const Text('تحقق')),
        ],
      ),
    );
    if (done == true) _finish(true);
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
              const Text('البطاقات المحفوظة',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
              const SizedBox(height: 4),
              const Text('تُحفظ في Keychain على جهازك فقط، ولا يُحفظ CVV أبداً.',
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
                const Padding(
                    padding: EdgeInsets.all(12),
                    child: Text('ماكو بطاقة محفوظة')),
              const SizedBox(height: 4),
              FilledButton.icon(
                icon: const Icon(Icons.add_card_rounded),
                label: const Text('إضافة بطاقة'),
                onPressed: () async {
                  await _cardDialog();
                  await reload();
                },
              ),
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
          title: const Text('البطاقة المحفوظة'),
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
                decoration: const InputDecoration(labelText: 'رقم البطاقة'),
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                maxLength: 19,
              ),
              TextField(
                controller: exp,
                keyboardType: TextInputType.number,
                textDirection: TextDirection.ltr,
                decoration:
                    const InputDecoration(labelText: 'الانتهاء (MM/YY)'),
                maxLength: 5,
              ),
              TextField(
                controller: name,
                textDirection: TextDirection.ltr,
                decoration:
                    const InputDecoration(labelText: 'الاسم على البطاقة (اختياري)'),
              ),
              if (err != null)
                Text(err!, style: TextStyle(color: SemanticColors.of(context).bad)),
            ]),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(d), child: const Text('إلغاء')),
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
              child: const Text('حفظ'),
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
          // يضمن ظهور الكيبورد عند لمس حقل الإدخال
          _fillTry = 0;
          _fillTimer?.cancel();
          _fillTimer =
              Timer.periodic(const Duration(milliseconds: 900), (t) async {
            await _cardsReady;
            if (!mounted || ++_fillTry > 8 || _card == null || !_authed) {
              t.cancel();
              return;
            }
            if (await _fill() > 0) t.cancel();
          });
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
          if (r.url.startsWith(FtthApi.tabadulStatusUrl)) {
            _finish(true);
            return NavigationDecision.prevent;
          }
          // صفحات الدفع وبنك المصدر (3D Secure) بروتوكول آمن فقط
          return r.url.startsWith('https://')
              ? NavigationDecision.navigate
              : NavigationDecision.prevent;
        },
      ))
      ..loadRequest(Uri.parse(widget.paymentUrl));
  }

  Future<void> _confirmClose() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('إغلاق صفحة الدفع؟'),
        content: const Text(
            'إذا كنت دفعت وما اكتملت العملية، سيتحقق التطبيق من البوابة بعد الإغلاق.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('رجوع')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('إغلاق')),
        ],
      ),
    );
    if (ok == true) _finish(false);
  }

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _confirmClose();
        },
        child: Scaffold(
          appBar: AppBar(
            title: const Text('الدفع عبر تبادل'),
            centerTitle: true,
            leading: IconButton(
                icon: const Icon(Icons.close), onPressed: _confirmClose),
            actions: [
              if (_card != null)
                IconButton(
                  tooltip: 'تعبئة البطاقة',
                  icon: const Icon(Icons.auto_fix_high_rounded),
                  onPressed: () => _fill(quiet: false, needAuth: true),
                ),
              IconButton(
                tooltip: _card == null
                    ? 'حفظ بطاقة'
                    : 'البطاقة •••• ${_card!.last4}',
                icon: Icon(_card == null
                    ? Icons.add_card_rounded
                    : Icons.credit_card_rounded),
                onPressed: _manageCards,
              ),
              IconButton(
                tooltip: 'فتح بـ Safari (AutoFill الرسمي)',
                icon: const Icon(Icons.open_in_browser_rounded),
                onPressed: _openSafari,
              ),
            ],
          ),
          body: Column(children: [
            if (_progress < 100) LinearProgressIndicator(value: _progress / 100),
            if (_blockedFrames)
              Container(
                width: double.infinity,
                color: SemanticColors.of(context).warn.withOpacity(.15),
                padding: const EdgeInsets.all(10),
                child: Row(children: [
                  const Expanded(
                    child: Text(
                        'حقول البطاقة داخل إطار محمي من بوابة الدفع، ولا يمكن للتطبيق تعبئتها (حماية متعمدة).',
                        style: TextStyle(fontSize: 12)),
                  ),
                  TextButton(
                      onPressed: _openSafari, child: const Text('فتح بـ Safari')),
                ]),
              ),
            Expanded(
              child: _error
                  ? Center(
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                        const Text('ما نجح تحميل صفحة الدفع، تحقق من الإنترنت'),
                        TextButton(
                            onPressed: () => _c.reload(),
                            child: const Text('إعادة المحاولة')),
                      ]),
                    )
                  : WebViewWidget(controller: _c),
            ),
          ]),
        ),
      );
}
