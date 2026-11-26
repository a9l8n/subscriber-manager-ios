import 'package:flutter/material.dart';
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

  late final WebViewController _c;
  int _progress = 0;
  bool _error = false;

  @override
  void initState() {
    super.initState();
    _c = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setUserAgent(_ua)
      ..setNavigationDelegate(
        NavigationDelegate(
          onProgress: (p) => setState(() => _progress = p),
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
                          const Text('تعذر تحميل اللوحة، تحقق من الإنترنت'),
                          TextButton(
                            onPressed: () => _c.reload(),
                            child: const Text('إعادة المحاولة'),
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
