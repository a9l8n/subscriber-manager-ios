import 'dart:async';
import '../core/i18n.dart';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:webview_flutter/webview_flutter.dart';

/// «تفعيل من المحفظة — المشروع الوطني»
/// كما في التطبيق الأصلي: يفتح لوحة المشروع الوطني الرسمية داخل التطبيق،
/// ثم يذهب المستخدم للمشترك ويضغط «تجديد/Renew» والدفع يُخصم من رصيد المحفظة.
class RenewWebViewScreen extends StatefulWidget {
  const RenewWebViewScreen({super.key});
  @override
  State<RenewWebViewScreen> createState() => _RenewWebViewScreenState();
}

class _RenewWebViewScreenState extends State<RenewWebViewScreen> {
  static const _home = 'https://admin.ftth.iq';
  // متصفح حديث حتى لا تعرض اللوحة تنبيه «إصدار قديم من المتصفح»
  static const _ua = 'Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) '
      'AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1';

  static const _store = FlutterSecureStorage();
  static const _js = r'''
(function(){
 if(window.__wk) return; window.__wk=1;
 function setv(el,v){var d=Object.getOwnPropertyDescriptor(HTMLInputElement.prototype,'value');d.set.call(el,v);el.dispatchEvent(new Event('input',{bubbles:true}));el.dispatchEvent(new Event('change',{bubbles:true}));}
 function fields(){var p=document.querySelector('input[type=password]');if(!p)return null;var all=[].slice.call(document.querySelectorAll('input'));var i=all.indexOf(p),u=null;for(var k=i-1;k>=0;k--){var t=(all[k].type||'text').toLowerCase();if(t=='text'||t=='email'||t=='tel'){u=all[k];break;}}return {u:u,p:p};}
 window.__wkFill=function(a,b){var f=fields();if(!f||!f.u)return false;if(!f.u.value)setv(f.u,a);if(!f.p.value)setv(f.p,b);return true;};
 function save(){var f=fields();if(f&&f.u&&f.u.value&&f.p.value)Cred.postMessage(JSON.stringify({u:f.u.value,p:f.p.value}));}
 document.addEventListener('click',function(e){if(e.target.closest&&e.target.closest('button,[type=submit]'))save();},true);
 document.addEventListener('keydown',function(e){if(e.key==='Enter')save();},true);
 document.addEventListener('touchend',function(e){var t=e.target.closest&&e.target.closest('input:not([type=checkbox]):not([type=radio]):not([type=button]),textarea');if(t&&document.activeElement!==t){t.focus();}},true);
})();
''';

  late final WebViewController _c;
  int _progress = 0;
  bool _error = false;

  @override
  void initState() {
    super.initState();
    _c = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setUserAgent(_ua)
      ..addJavaScriptChannel('Cred', onMessageReceived: (m) async {
        try {
          final d = jsonDecode(m.message) as Map;
          await _store.write(key: 'portal_web_u', value: '${d['u']}');
          await _store.write(key: 'portal_web_p', value: '${d['p']}');
        } catch (_) {}
      })
      ..setNavigationDelegate(
        NavigationDelegate(
          onProgress: (p) => setState(() => _progress = p),
          onPageFinished: (_) => _inject(),
          onPageStarted: (_) => setState(() => _error = false),
          onWebResourceError: (e) {
            if (e.isForMainFrame ?? true) setState(() => _error = true);
          },
          // السماح بنطاق اللوحة فقط
          onNavigationRequest: (r) {
            final host = Uri.tryParse(r.url)?.host ?? '';
            return host.endsWith('ftth.iq')
                ? NavigationDecision.navigate
                : NavigationDecision.prevent;
          },
        ),
      )
      ..loadRequest(Uri.parse(_home));
  }

  /// يحقن سكربت حفظ/تعبئة الدخول وإصلاح ظهور الكيبورد، ثم يعبّئ المحفوظ (محاولات لأن النموذج يظهر متأخراً).
  Future<void> _inject() async {
    try {
      await _c.runJavaScript(_js);
      final u = await _store.read(key: 'portal_web_u');
      final p = await _store.read(key: 'portal_web_p');
      if (u == null || p == null) return;
      final call = '__wkFill(${jsonEncode(u)},${jsonEncode(p)})';
      for (var i = 0; i < 10 && mounted; i++) {
        await Future.delayed(const Duration(milliseconds: 700));
        final r = await _c.runJavaScriptReturningResult(
            'window.__wkFill ? $call : false');
        if ('$r' == '1' || '$r' == 'true') break;
      }
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title: const Text(
            'تفعيل من المحفظة — المشروع الوطني',
            style: TextStyle(fontSize: 16),
          ),
          centerTitle: true,
          actions: [
            IconButton(
              icon: const Icon(Icons.refresh),
              onPressed: () => _c.reload(),
            ),
          ],
        ),
        body: Column(
          children: [
            Container(
              width: double.infinity,
              color: Theme.of(context).colorScheme.primary.withOpacity(.12),
              padding: const EdgeInsets.all(12),
              child: const Text(
                'لوحة المشروع الوطني الرسمية — اذهب للمشترك ثم «تجديد/Renew» '
                'والدفع يُخصم من رصيد محفظتك. تأكّد من الإنترنت.',
                style: TextStyle(fontSize: 13),
              ),
            ),
            if (_progress < 100)
              LinearProgressIndicator(
                value: _progress / 100,
                color: const Color(0xFF6A4FB3),
              ),
            Expanded(
              child: _error
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(Tr.t('ما نجح تحميل اللوحة، تحقق من الإنترنت')),
                          TextButton(
                            onPressed: () => _c.reload(),
                            child: Text(Tr.t('إعادة المحاولة')),
                          ),
                        ],
                      ),
                    )
                  : WebViewWidget(controller: _c),
            ),
          ],
        ),
      );
}
