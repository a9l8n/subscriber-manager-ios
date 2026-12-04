import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wakeel_app/screens/tabadul_payment_screen.dart';
import 'package:wakeel_app/services/ftth_api.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';

class _PaymentWebView extends WebViewPlatform {
  late _PaymentController controller;
  late _PaymentNavigation navigation;

  @override
  PlatformWebViewController createPlatformWebViewController(
    PlatformWebViewControllerCreationParams params,
  ) =>
      controller = _PaymentController(params);

  @override
  PlatformNavigationDelegate createPlatformNavigationDelegate(
    PlatformNavigationDelegateCreationParams params,
  ) =>
      navigation = _PaymentNavigation(params);

  @override
  PlatformWebViewWidget createPlatformWebViewWidget(
    PlatformWebViewWidgetCreationParams params,
  ) =>
      _PaymentWidget(params);
}

class _PaymentController extends PlatformWebViewController {
  _PaymentController(
    PlatformWebViewControllerCreationParams params,
  ) : super.implementation(params);

  final List<String> pages = [];

  @override
  Future<void> setJavaScriptMode(JavaScriptMode mode) async {}

  @override
  Future<void> setUserAgent(String? userAgent) async {}

  @override
  Future<void> setPlatformNavigationDelegate(
    PlatformNavigationDelegate handler,
  ) async {}

  @override
  Future<void> loadRequest(LoadRequestParams params) async {
    pages.add(params.uri.toString());
  }

  @override
  Future<void> loadHtmlString(String html, {String? baseUrl}) async {
    pages.add('blank');
  }
}

class _PaymentNavigation extends PlatformNavigationDelegate {
  _PaymentNavigation(
    PlatformNavigationDelegateCreationParams params,
  ) : super.implementation(params);

  late NavigationRequestCallback navigate;

  @override
  Future<void> setOnNavigationRequest(NavigationRequestCallback handler) async {
    navigate = handler;
  }

  @override
  Future<void> setOnPageFinished(PageEventCallback handler) async {}

  @override
  Future<void> setOnPageStarted(PageEventCallback handler) async {}

  @override
  Future<void> setOnProgress(ProgressCallback handler) async {
    handler(100);
  }

  @override
  Future<void> setOnWebResourceError(WebResourceErrorCallback handler) async {}
}

class _PaymentWidget extends PlatformWebViewWidget {
  _PaymentWidget(PlatformWebViewWidgetCreationParams params)
      : super.implementation(params);

  @override
  Widget build(BuildContext context) => const SizedBox();
}

void main() {
  const url = 'https://test.invalid/pay';
  const launcher = MethodChannel('plugins.flutter.io/url_launcher');
  late _PaymentWebView webView;

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    WebViewPlatform.instance = webView = _PaymentWebView();
  });

  testWidgets('Safari suspends WebView and opens one payment page per handoff',
      (
    tester,
  ) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    final opening = Completer<bool>();
    var launches = 0;
    messenger.setMockMethodCallHandler(launcher, (call) async {
      launches++;
      expect(webView.controller.pages, [url, 'blank']);
      return opening.future;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(launcher, null));

    await tester.pumpWidget(
      const MaterialApp(home: TabadulPaymentScreen(paymentUrl: url)),
    );
    await tester.pumpAndSettle();
    final safari = find.ancestor(
      of: find.byIcon(Icons.open_in_browser_rounded),
      matching: find.byType(IconButton),
    );
    await tester.tap(safari);
    await tester.tap(safari);
    await tester.pump();
    expect(launches, 1);

    opening.complete(true);
    await tester.pumpAndSettle();
    expect(find.text('خلصت، تحقق'), findsOneWidget);
    await tester.tap(find.text('ما دفعت، رجّعني'));
    await tester.pumpAndSettle();
    expect(webView.controller.pages, [url, 'blank', url]);
    expect(tester.widget<IconButton>(safari).onPressed, isNotNull);
  });

  testWidgets(
      'payment status during close confirmation completes payment route once', (
    tester,
  ) async {
    final result = Completer<bool?>();
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              result.complete(await Navigator.of(context).push<bool>(
                MaterialPageRoute(
                  builder: (_) => const TabadulPaymentScreen(paymentUrl: url),
                ),
              ));
            },
            child: const Text('ابدأ الدفع'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('ابدأ الدفع'));
    await tester.pumpAndSettle();
    final status = NavigationRequest(
      url: FtthApi.tabadulStatusUrl,
      isMainFrame: true,
    );

    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();
    expect(find.text('إغلاق صفحة الدفع؟'), findsOneWidget);
    expect(
        await webView.navigation.navigate(status), NavigationDecision.prevent);
    expect(
        await webView.navigation.navigate(status), NavigationDecision.prevent);
    await tester.pumpAndSettle();
    expect(result.isCompleted, isFalse);
    await tester.tap(find.text('إغلاق'));
    await tester.pumpAndSettle();
    expect(await result.future, isTrue);
    expect(find.text('ابدأ الدفع'), findsOneWidget);
  });
}
