import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../services/ftth_api.dart';

/// صفحة الدفع ببطاقة عبر «تبادل» داخل التطبيق.
/// المستخدم يدخل بيانات بطاقته بنفسه في صفحة تبادل الرسمية؛ التطبيق لا يقرأها ولا يخزنها.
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

  void _finish(bool reached) {
    if (_done) return;
    _done = true;
    if (mounted) Navigator.of(context).pop(reached);
  }

  @override
  void initState() {
    super.initState();
    _c = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setUserAgent(_ua)
      ..setNavigationDelegate(NavigationDelegate(
        onProgress: (p) {
          if (mounted) setState(() => _progress = p);
        },
        onPageFinished: (_) {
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
