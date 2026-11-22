import Capacitor
import UIKit
import WebKit

@objc(ProviderPortalPlugin)
public class ProviderPortalPlugin: CAPPlugin, CAPBridgedPlugin {
    public let identifier = "ProviderPortalPlugin"
    public let jsName = "ProviderPortal"
    public let pluginMethods: [CAPPluginMethod] = [
        CAPPluginMethod(name: "open", returnType: CAPPluginReturnPromise)
    ]

    @objc func open(_ call: CAPPluginCall) {
        DispatchQueue.main.async { [weak self] in
            guard let self, let presenter = self.bridge?.viewController else {
                call.reject("تعذر فتح بوابة الوكيل")
                return
            }

            let portal = ProviderPortalViewController { result in
                call.resolve(result)
            }
            let navigation = UINavigationController(rootViewController: portal)
            navigation.modalPresentationStyle = .fullScreen
            navigation.view.backgroundColor = UIColor(red: 0.025, green: 0.075, blue: 0.065, alpha: 1)

            let appearance = UINavigationBarAppearance()
            appearance.configureWithTransparentBackground()
            appearance.backgroundEffect = UIBlurEffect(style: .systemThinMaterialDark)
            appearance.backgroundColor = UIColor(red: 0.025, green: 0.075, blue: 0.065, alpha: 0.56)
            appearance.titleTextAttributes = [
                .foregroundColor: UIColor.white,
                .font: UIFont.systemFont(ofSize: 16, weight: .semibold)
            ]
            navigation.navigationBar.standardAppearance = appearance
            navigation.navigationBar.scrollEdgeAppearance = appearance
            navigation.navigationBar.compactAppearance = appearance
            navigation.navigationBar.tintColor = UIColor(red: 0.35, green: 0.92, blue: 0.73, alpha: 1)
            navigation.navigationBar.isTranslucent = true

            presenter.present(navigation, animated: true)
        }
    }
}

private final class ProviderPortalViewController: UIViewController, WKNavigationDelegate, WKUIDelegate {
    typealias Finish = (JSObject) -> Void

    private let finishCall: Finish
    private var webView: WKWebView!
    private var pollWork: DispatchWorkItem?
    private var finished = false
    private var currentCustomerId = ""
    private var cachedFields: [String: Any] = [:]
    private var cachedDetailsText = ""
    private var cachedDetails = false
    private var latestSnapshot: JSObject = [:]

    private static let portalURL = URL(string: "https://admin.ftth.iq/auth/login")!

    private static let snapshotScript = #"""
    (() => {
      const url = location.href;
      const base = (document.body && document.body.innerText) ||
        (document.documentElement && document.documentElement.innerText) || '';
      const fields = {};
      const has = (value, labels) => labels.some(label => value.includes(label));
      const extra = Array.from(document.querySelectorAll('input,select,textarea'))
        .filter(element => element.getClientRects().length > 0)
        .map(element => {
          const refs = (element.getAttribute('aria-labelledby') || '').split(/\s+/)
            .map(id => document.getElementById(id)?.innerText || '').join(' ');
          const box = element.closest('.mat-mdc-form-field,.mat-form-field');
          const nearbyLabels = box ? Array.from(box.querySelectorAll('mat-label,.mat-mdc-form-field-label,.mdc-floating-label'))
            .filter(label => !label.contains(element))
            .map(label => label.innerText || '')
            .join(' ') : '';
          const label = [...(element.labels || [])].map(item => item.innerText || '').join(' ') + ' ' +
            refs + ' ' + nearbyLabels + ' ' +
            (element.getAttribute('aria-label') || '') + ' ' + (element.placeholder || '') + ' ' +
            (element.name || '') + ' ' + (element.id || '');
          const raw = label.toLowerCase();
          const value = String(element.value || '').trim();
          if (!value) return '';
          if (has(raw, ['اسم المشترك الثلاثي','الاسم الثلاثي','اسم المشترك','اسم العميل','اسم الزبون','customer name','full name','subscriber name'])) fields.name = value;
          if (has(raw, ['رقم الهاتف','رقم الموبايل','الهاتف','الموبايل','phone','mobile'])) fields.phone = value;
          if (has(raw, ['يوزر الاشتراك','اسم المستخدم','اسم اليوزر','اسم الدخول','username','user name','user_name','login','pppoe'])) fields.subscriptionName = value;
          if (has(raw, ['اسم الجهاز','device','ont','بطاقة تعريف'])) fields.deviceName = value;
          if (has(raw, ['بطاقة تعريف','رقم الاشتراك','subscription id'])) fields.portalSubscriptionId = value;
          if (has(raw, ['الباقة','الخطة','السرعة','نوع الاشتراك','اسم الاشتراك','package','plan','speed'])) fields.package = value;
          if (has(raw, ['السعر الشهري','سعر الاشتراك','monthly price','price'])) fields.price = value;
          if (has(raw, ['مبلغ العملية','مبلغ الدفعة','المبلغ','amount'])) fields.amount = value;
          if (has(raw, ['تاريخ التفعيل','تاريخ البدء','تاريخ البداية','activation','start date','start_date'])) fields.activationDate = value;
          if (has(raw, ['تاريخ الانتهاء','تاريخ التجديد','موعد التجديد','expiration','expiry','renewal','end_date'])) fields.renewalDate = value;
          return label.trim() ? label.trim() + ': ' + value : '';
        }).filter(Boolean).join('\n');
      const text = base + '\n' + extra;
      const actions = [
        ['extension', ['تم تمديد اشتراك','تمديد اشتراك','تمديد الاشتراك','تم تمديد الاشتراك','تم التمديد','تم بنجاح تمديد','تمديد الاشتراك بنجاح','تمديد الخدمة','تم تمديد الخدمة','subscription extended','extension successful']],
        ['renewal', ['تم تجديد اشتراك','تجديد اشتراك','تجديد الاشتراك','تم تجديد الاشتراك','تم التجديد','تم بنجاح تجديد','تجديد الاشتراك بنجاح','تم تجديد الخدمة','subscription renewed','renewal successful']],
        ['activation', ['تم تفعيل اشتراك','تفعيل اشتراك','تفعيل الاشتراك','تم تفعيل الاشتراك','تم التفعيل','تم إضافة المشترك','تمت إضافة المشترك','تم إنشاء الاشتراك','تفعيل الاشتراك بنجاح','تم تنفيذ التفعيل','subscription activated','activation successful']]
      ];
      let success = false;
      let operationType = '';
      let operationText = '';
      const searchable = base.toLowerCase();
      for (const [kind, phrases] of actions) {
        for (const phrase of phrases) {
          let from = 0;
          let index;
          while ((index = searchable.indexOf(phrase.toLowerCase(), from)) >= 0) {
            const tail = base.slice(index, index + 450);
            if (tail.includes('بنجاح') || /successfully|successful/i.test(tail)) {
              success = true;
              operationType = kind;
              operationText = base.slice(Math.max(0, index - 120), Math.min(base.length, index + 450));
              break;
            }
            from = index + phrase.length;
          }
          if (success) break;
        }
        if (success) break;
      }
      if (!success) {
        const notices = Array.from(document.querySelectorAll('[role="alert"],[role="status"],[class*="toast"],[class*="snack"],[class*="alert"],[class*="notification"]'))
          .filter(element => element.getClientRects().length > 0)
          .map(element => element.innerText || '')
          .join('\n');
        const message = notices.toLowerCase();
        if (/(?:بنجاح|نجحت العملية|تمت العملية|تم تنفيذ العملية|operation (?:completed|successful)|request (?:completed|successful))/i.test(message)) {
          success = true;
          const context = message + ' ' + location.pathname;
          operationType = /تمديد|extend/i.test(context) ? 'extension' : /تجديد|renew/i.test(context) ? 'renewal' : 'activation';
          operationText = notices;
        }
      }
      const path = location.pathname || '';
      const details = /\/(?:customer-details|extend-subscription|renew-subscription)\/[^/?#]+/.test(path) ||
        (success && !!fields.name && !!fields.phone && !!(fields.subscriptionName || fields.package || fields.portalSubscriptionId));
      const idMatch = path.match(/\/(?:customer-details|extend-subscription|renew-subscription)\/([^/?#]+)/);
      const customerId = idMatch ? idMatch[1] : '';
      if (!operationType) {
        operationType = /extend-subscription|extend|extension/i.test(path) ? 'extension' :
          /renew-subscription|renew|renewal/i.test(path) ? 'renewal' : 'activation';
      }
      return JSON.stringify({url, text, walletText: base, fields, customerId, details,
        success, operationType, operationText});
    })()
    """#

    init(finish: @escaping Finish) {
        self.finishCall = finish
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "بوابة الوكيل"
        view.backgroundColor = UIColor(red: 0.025, green: 0.075, blue: 0.065, alpha: 1)
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            title: "رجوع للبرنامج",
            style: .plain,
            target: self,
            action: #selector(confirmLeave)
        )
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "استيراد البيانات",
            style: .done,
            target: self,
            action: #selector(captureCurrentCustomer)
        )

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
        webView = WKWebView(frame: .zero, configuration: configuration)
        webView.translatesAutoresizingMaskIntoConstraints = false
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.isOpaque = false
        webView.backgroundColor = .white
        webView.scrollView.backgroundColor = .white
        webView.scrollView.showsVerticalScrollIndicator = false
        webView.scrollView.showsHorizontalScrollIndicator = false
        view.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            webView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            webView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor)
        ])
        webView.load(URLRequest(url: Self.portalURL))
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        schedulePoll(after: 0.3)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        pollWork?.cancel()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        schedulePoll(after: 0.7)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        showMessage("تعذر تحميل بوابة الوكيل. تحقق من اتصال الإنترنت ثم أعد المحاولة.")
        schedulePoll(after: 2)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        showMessage("تعذر فتح بوابة الوكيل. تحقق من اتصال الإنترنت.")
        schedulePoll(after: 2)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let scheme = navigationAction.request.url?.scheme?.lowercased() else {
            decisionHandler(.cancel)
            return
        }
        if scheme == "https" || scheme == "http" {
            decisionHandler(.allow)
        } else if let url = navigationAction.request.url {
            UIApplication.shared.open(url)
            decisionHandler(.cancel)
        } else {
            decisionHandler(.cancel)
        }
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil {
            webView.load(navigationAction.request)
        }
        return nil
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        let alert = UIAlertController(title: "بوابة الوكيل", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "حسنًا", style: .default) { _ in completionHandler() })
        present(alert, animated: true)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let alert = UIAlertController(title: "تأكيد العملية", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "إلغاء", style: .cancel) { _ in completionHandler(false) })
        alert.addAction(UIAlertAction(title: "متابعة", style: .default) { _ in completionHandler(true) })
        present(alert, animated: true)
    }

    @objc private func captureCurrentCustomer() {
        readSnapshot { [weak self] snapshot in
            guard let self else { return }
            guard let snapshot, snapshot["details"] as? Bool == true else {
                self.showMessage("افتح تفاصيل المشترك في البوابة أولًا ثم اضغط «التقاط البيانات».")
                return
            }
            self.finish(snapshot, mode: "capture")
        }
    }

    @objc private func confirmLeave() {
        let alert = UIAlertController(
            title: "الرجوع للتطبيق؟",
            message: "إذا لم تُلتقط البيانات بعد، لن تُضاف تلقائيًا.",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "ابقَ هنا", style: .cancel))
        alert.addAction(UIAlertAction(title: "رجوع للتطبيق", style: .destructive) { [weak self] _ in
            guard let self else { return }
            var result: JSObject = ["cancelled": true]
            if let walletText = self.latestSnapshot["walletText"] { result["walletText"] = walletText }
            if let text = self.latestSnapshot["text"] { result["text"] = text }
            if let walletBalance = self.latestSnapshot["walletBalance"] { result["walletBalance"] = walletBalance }
            self.finish(result, mode: "cancelled")
        })
        present(alert, animated: true)
    }

    private func schedulePoll(after delay: TimeInterval = 0.8) {
        pollWork?.cancel()
        guard !finished else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.finished else { return }
            self.readSnapshot { [weak self] snapshot in
                guard let self, !self.finished else { return }
                if let snapshot,
                   snapshot["success"] as? Bool == true,
                   snapshot["details"] as? Bool == true {
                    self.finish(snapshot, mode: "success")
                } else {
                    self.schedulePoll()
                }
            }
        }
        pollWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func readSnapshot(completion: @escaping (JSObject?) -> Void) {
        guard let webView, !finished else { completion(nil); return }
        webView.evaluateJavaScript(Self.snapshotScript) { [weak self] value, _ in
            guard let self,
                  let string = value as? String,
                  let data = string.data(using: .utf8),
                  var snapshot = (try? JSONSerialization.jsonObject(with: data)) as? JSObject else {
                completion(nil)
                return
            }

            let customerId = snapshot["customerId"] as? String ?? ""
            if !customerId.isEmpty {
                if customerId != self.currentCustomerId {
                    self.currentCustomerId = customerId
                    self.cachedFields.removeAll()
                    self.cachedDetailsText = ""
                    self.cachedDetails = false
                }
                if let fields = snapshot["fields"] as? [String: Any] {
                    for (key, value) in fields where key != "deviceName" {
                        if let text = value as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            self.cachedFields[key] = value
                        }
                    }
                }
            }

            if snapshot["details"] as? Bool == true {
                self.cachedDetails = true
                self.cachedDetailsText = snapshot["text"] as? String ?? self.cachedDetailsText
            }

            var fields = snapshot["fields"] as? [String: Any] ?? [:]
            for (key, value) in self.cachedFields {
                if let text = fields[key] as? String,
                   !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
                fields[key] = value
            }
            if let jsFields = JSTypes.coerceDictionaryToJSObject(fields as NSDictionary) {
                snapshot["fields"] = jsFields
            }
            if !self.cachedDetailsText.isEmpty {
                let currentText = snapshot["text"] as? String ?? ""
                snapshot["text"] = [currentText, self.cachedDetailsText]
                    .filter { !$0.isEmpty }
                    .joined(separator: "\n")
            }
            if (snapshot["customerId"] as? String ?? "").isEmpty, !self.currentCustomerId.isEmpty {
                snapshot["customerId"] = self.currentCustomerId
            }
            if self.cachedDetails { snapshot["details"] = true }
            snapshot["mode"] = (snapshot["success"] as? Bool == true) ? "success" : "capture"
            self.latestSnapshot = snapshot
            completion(snapshot)
        }
    }

    private func finish(_ snapshot: JSObject, mode: String) {
        guard !finished else { return }
        finished = true
        pollWork?.cancel()
        var result = snapshot
        result["mode"] = mode
        if result["cancelled"] == nil { result["cancelled"] = false }
        let callback = finishCall
        navigationController?.dismiss(animated: true) { callback(result) }
    }

    private func showMessage(_ message: String) {
        guard presentedViewController == nil, !finished else { return }
        let alert = UIAlertController(title: "بوابة الوكيل", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "حسنًا", style: .default))
        present(alert, animated: true)
    }
}
