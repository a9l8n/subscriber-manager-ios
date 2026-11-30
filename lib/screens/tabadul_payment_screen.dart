import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../services/card_vault.dart';
import '../services/ftth_api.dart';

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
  int _fillTry = 0;

  void _finish(bool reached) {
    if (_done) return;
    _done = true;
    if (mounted) Navigator.of(context).pop(reached);
  }

  Future<int> _fill({bool quiet = true}) async {
    final c = _card;
    if (c == null) return 0;
    final js = '''
(function(NUM,MM,YY,NAME){
 function setv(el,v){
  if(!el||el.value===v) return 0;
  var proto=el.tagName==='SELECT'?HTMLSelectElement.prototype:HTMLInputElement.prototype;
  Object.getOwnPropertyDescriptor(proto,'value').set.call(el,v);
  ['input','change','blur'].forEach(function(t){el.dispatchEvent(new Event(t,{bubbles:true}));});
  return 1;}
 function pick(el,v){
  if(el.tagName!=='SELECT') return setv(el,v);
  for(var i=0;i<el.options.length;i++){var o=el.options[i];
   if(o.value===v||o.text.trim()===v||parseInt(o.value)===parseInt(v)||(v.length===2&&o.value==='20'+v)){return setv(el,o.value);}}
  return 0;}
 function at(e){return ((e.autocomplete||'')+' '+(e.name||'')+' '+(e.id||'')+' '+(e.placeholder||'')+' '+(e.getAttribute('aria-label')||'')).toLowerCase();}
 var n=0;
 [].slice.call(document.querySelectorAll('input,select')).forEach(function(e){
  if(e.disabled||/hidden|checkbox|radio|submit|button/.test(e.type)) return;
  var a=at(e);
  if(/cc-number|card.?(number|no)|cardnumber|\\bpan\\b/.test(a)) n+=setv(e,NUM);
  else if(/cc-name|holder|name.?on.?card/.test(a)) n+=NAME?setv(e,NAME):0;
  else if(/cc-exp-month|exp.?month|expmonth|\\bmm\\b/.test(a)) n+=pick(e,MM);
  else if(/cc-exp-year|exp.?year|expyear|\\byy(yy)?\\b/.test(a)) n+=pick(e,YY);
  else if(/cc-exp|expir|\\bexp\\b/.test(a)) n+=setv(e,MM+'/'+YY);
 });
 return n;
})(${jsonEncode(c.number)},${jsonEncode(c.month)},${jsonEncode(c.year)},${jsonEncode(c.name)})
''';
    try {
      final r = await _c.runJavaScriptReturningResult(js);
      final n = int.tryParse('$r') ?? 0;
      if (!quiet && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(n > 0
                ? 'تمت تعبئة البطاقة، أدخل رمز CVV بنفسك'
                : 'ما لقيت حقول البطاقة بالصفحة (قد تكون داخل إطار محمي). أدخلها يدوياً')));
      }
      return n;
    } catch (_) {
      return 0;
    }
  }

  Future<void> _cardDialog() async {
    final old = _card;
    final numC = TextEditingController(text: old?.number ?? '');
    final exp = TextEditingController(
        text: old == null ? '' : '${old.month}/${old.year}');
    final name = TextEditingController(text: old?.name ?? '');
    String? err;
    final res = await showDialog<String>(
      context: context,
      builder: (d) => StatefulBuilder(
        builder: (d, setS) => AlertDialog(
          title: const Text('البطاقة المحفوظة'),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Text(
                  'تُحفظ على جهازك فقط (Keychain). رمز CVV لا يُحفظ، تدخله بنفسك كل مرة.',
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
                Text(err!, style: const TextStyle(color: Colors.red)),
            ]),
          ),
          actions: [
            if (old != null)
              TextButton(
                  onPressed: () => Navigator.pop(d, 'del'),
                  child: const Text('حذف')),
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
      if (mounted) setState(() => _card = null);
    } else if (res == 'ok') {
      final n = numC.text.replaceAll(RegExp(r'\D'), '');
      final m = RegExp(r'^(\d{2})\s*/?\s*(\d{2})$').firstMatch(exp.text.trim())!;
      final c = SavedCard(n, m[1]!, m[2]!, name.text.trim());
      await CardVault.save(c);
      if (mounted) {
        setState(() => _card = c);
        unawaited(_fill(quiet: false));
      }
    }
  }

  @override
  void initState() {
    super.initState();
    CardVault.load().then((c) {
      if (mounted) setState(() => _card = c);
    });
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
          Timer.periodic(const Duration(milliseconds: 700), (t) async {
            if (!mounted || ++_fillTry > 5 || _card == null) {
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
                  onPressed: () => _fill(quiet: false),
                ),
              IconButton(
                tooltip: _card == null
                    ? 'حفظ بطاقة'
                    : 'البطاقة •••• ${_card!.last4}',
                icon: Icon(_card == null
                    ? Icons.add_card_rounded
                    : Icons.credit_card_rounded),
                onPressed: _cardDialog,
              ),
            ],
          ),
          body: Column(children: [
            if (_progress < 100) LinearProgressIndicator(value: _progress / 100),
            Expanded(
              child: _error
                  ? Center(
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                        const Text('تعذر تحميل صفحة الدفع، تحقق من الإنترنت'),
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
