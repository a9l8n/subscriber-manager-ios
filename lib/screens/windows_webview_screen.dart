import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:path_provider/path_provider.dart';

/// Payment issuers may redirect through different HTTPS hosts for 3-D Secure.
/// The portal itself stays on the official FTTH domain.
bool allowsWindowsWebUri(Uri? uri, {required bool payment}) {
  if (uri == null ||
      uri.scheme != 'https' ||
      !uri.hasAuthority ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.port != 443) {
    return false;
  }
  return payment || uri.host == 'ftth.iq' || uri.host.endsWith('.ftth.iq');
}

class WindowsWebViewScreen extends StatefulWidget {
  const WindowsWebViewScreen({
    super.key,
    required this.url,
    this.payment = false,
  });

  final Uri? url;
  final bool payment;

  @override
  State<WindowsWebViewScreen> createState() => _WindowsWebViewScreenState();
}

class _WindowsWebViewScreenState extends State<WindowsWebViewScreen> {
  WebViewEnvironment? _environment;
  bool _unavailable = false;
  bool _loadFailed = false;
  int _progress = 0;

  @override
  void initState() {
    super.initState();
    if (_allows(widget.url)) _initialize();
  }

  bool _allows(Uri? uri) => allowsWindowsWebUri(uri, payment: widget.payment);

  Future<void> _initialize() async {
    try {
      final version = await WebViewEnvironment.getAvailableVersion();
      if (version == null || version.isEmpty) {
        if (mounted) setState(() => _unavailable = true);
        return;
      }
      final support = await getApplicationSupportDirectory();
      if (!mounted) return;
      final environment = await WebViewEnvironment.create(
        settings: WebViewEnvironmentSettings(
          userDataFolder: '${support.path}/WebView2',
        ),
      );
      if (!mounted) {
        await environment.dispose();
        return;
      }
      setState(() => _environment = environment);
    } catch (_) {
      if (mounted) setState(() => _unavailable = true);
    }
  }

  @override
  void dispose() {
    _environment?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final environment = _environment;
    final valid = _allows(widget.url);
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.payment ? 'الدفع عبر تبادل' : 'المشروع الوطني'),
      ),
      bottomNavigationBar: widget.payment && environment != null
          ? SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: FilledButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: const Text('تحقق من حالة العملية في البوابة'),
                ),
              ),
            )
          : null,
      body: !valid || _unavailable
          ? Center(
              child: Text(valid
                  ? 'يتعذر تشغيل WebView2. ثبّت Microsoft Edge WebView2 Runtime ثم أعد فتح التطبيق.'
                  : 'رابط البوابة أو الدفع غير صالح.'),
            )
          : environment == null
              ? const Center(child: CircularProgressIndicator())
              : Column(
                  children: [
                    if (_progress < 100 && !_loadFailed)
                      LinearProgressIndicator(value: _progress / 100),
                    if (_loadFailed)
                      const ListTile(
                        title: Text(
                            'تعذّر تحميل الصفحة. تحقق من الشبكة وحالة العملية.'),
                      ),
                    Expanded(
                      child: _webView(context, environment),
                    ),
                  ],
                ),
    );
  }

  Widget _webView(BuildContext surfaceContext, WebViewEnvironment environment,
      {int? windowId}) {
    bool allowed(WebUri? url) =>
        (windowId != null && url?.rawValue == 'about:blank') ||
        _allows(Uri.tryParse(url?.rawValue ?? ''));
    return InAppWebView(
      windowId: windowId,
      webViewEnvironment: environment,
      initialUrlRequest: windowId == null
          ? URLRequest(url: WebUri(widget.url.toString()))
          : null,
      initialSettings: InAppWebViewSettings(
        incognito: true,
        useShouldOverrideUrlLoading: true,
        supportMultipleWindows: true,
        javaScriptCanOpenWindowsAutomatically: false,
        isInspectable: false,
      ),
      shouldOverrideUrlLoading: (_, action) async => allowed(action.request.url)
          ? NavigationActionPolicy.ALLOW
          : NavigationActionPolicy.CANCEL,
      onCreateWindow: (_, action) async {
        if (!surfaceContext.mounted ||
            windowId != null ||
            !(allowed(action.request.url) ||
                action.request.url?.rawValue == 'about:blank')) {
          return false;
        }
        // Keep the browser's original 3-D Secure request and window.opener.
        Navigator.of(surfaceContext).push(MaterialPageRoute<void>(
          builder: (popupContext) => Scaffold(
            appBar: AppBar(title: const Text('نافذة التحقق')),
            body:
                _webView(popupContext, environment, windowId: action.windowId),
          ),
        ));
        return true;
      },
      onCloseWindow: (_) {
        if (windowId != null &&
            surfaceContext.mounted &&
            ModalRoute.of(surfaceContext)?.isCurrent == true) {
          Navigator.of(surfaceContext).pop();
        }
      },
      onProgressChanged: (_, progress) {
        if (mounted && windowId == null) {
          setState(() => _progress = progress);
        }
      },
      onLoadStart: (_, __) {
        if (mounted && windowId == null) setState(() => _loadFailed = false);
      },
      onReceivedError: (_, request, __) {
        if (mounted && windowId == null && request.isForMainFrame == true) {
          setState(() => _loadFailed = true);
        }
      },
    );
  }
}
