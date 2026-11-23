import Capacitor
import UIKit
import WebKit
import Security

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

private final class ProviderPortalViewController: UIViewController, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
    typealias Finish = (JSObject) -> Void

    private let finishCall: Finish
    private var webView: WKWebView!
    private var pollWork: DispatchWorkItem?
    private var finished = false
    private var currentCustomerId = ""
    private var cachedFields: [String: Any] = [:]
    private var cachedDetailsText = ""
    private var cachedDetails = false
    private var preOperationExpiryDate = ""
    private var latestSnapshot: JSObject = [:]
    private var cachedWalletBalance: NSNumber?
    private var cachedWalletText = ""
    private var pendingPortalCredentials: (username: String, password: String)?
    private var savedCredentialsThisSession = false
    private var successDetectedAt: Date?
    private var pendingSuccessSnapshot: JSObject?
    private var successWalletBaseline: NSNumber?
    private var messageHandlerProxy: WeakScriptMessageHandler?

    private static let portalURL = URL(string: "https://admin.ftth.iq/auth/login")!

    private static let snapshotScript: String = {
        guard let url = Bundle.main.url(forResource: "provider-portal-snapshot", withExtension: "js", subdirectory: "public"),
              let script = try? String(contentsOf: url, encoding: .utf8) else {
            return "JSON.stringify({url:location.href,text:document.body?.innerText||'',walletText:document.body?.innerText||''})"
        }
        return script
    }()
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
        configuration.defaultWebpagePreferences.preferredContentMode = .mobile
        // Keep the native WebKit engine and append current Safari compatibility tokens
        // for portals that reject WKWebView's default, reduced user-agent string.
        configuration.applicationNameForUserAgent = "Version/\(UIDevice.current.systemVersion) Safari/604.1"
        let contentController = WKUserContentController()
        let proxy = WeakScriptMessageHandler(target: self)
        messageHandlerProxy = proxy
        contentController.add(proxy, name: "portalLogin")
        let savedCredentials = Self.loadPortalCredentials() ?? [:]
        let credentialScript = Self.portalCredentialScript(username: savedCredentials["username"] ?? "",
                                                            password: savedCredentials["password"] ?? "")
        contentController.addUserScript(WKUserScript(source: credentialScript,
                                                     injectionTime: .atDocumentEnd,
                                                     forMainFrameOnly: true))
        configuration.userContentController = contentController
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

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        guard message.name == "portalLogin",
              let values = message.body as? [String: Any],
              let rawUsername = values["username"] as? String,
              let password = values["password"] as? String,
              !rawUsername.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !password.isEmpty else { return }
        let username = rawUsername.trimmingCharacters(in: .whitespacesAndNewlines)
        pendingPortalCredentials = (username, password)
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
            guard var snapshot else {
                self.showMessage("افتح تفاصيل المشترك في البوابة أولًا ثم اضغط «استيراد البيانات».")
                return
            }
            let url = URL(string: snapshot["url"] as? String ?? "")
            let fields = snapshot["fields"] as? [String: Any] ?? [:]
            let usefulFields = ["name", "phone", "subscriptionName", "package", "portalSubscriptionId", "expiryDate", "renewalDate"]
                .filter { key in
                    guard let value = fields[key] as? String else { return false }
                    return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                }
            guard url?.host == "admin.ftth.iq",
                  ((snapshot["details"] as? Bool == true) || usefulFields.count >= 2) else {
                self.showMessage("افتح صفحة تفاصيل المشترك أو الاشتراك في البوابة أولًا، ثم اضغط «استيراد البيانات».")
                return
            }
            snapshot["manualCapture"] = true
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
            self.readSnapshot { [weak self] freshSnapshot in
                guard let self else { return }
                var result = freshSnapshot ?? self.latestSnapshot
                result["cancelled"] = true
                if self.savedCredentialsThisSession { result["credentialsSaved"] = true }
                self.finish(result, mode: "cancelled")
            }
        })
        present(alert, animated: true)
    }

    private func schedulePoll(after delay: TimeInterval = 0.4) {
        pollWork?.cancel()
        guard !finished else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.finished else { return }
            let walletBalanceBeforePoll = self.latestSnapshot["walletBalance"] as? NSNumber
            self.readSnapshot { [weak self] snapshot in
                guard let self, !self.finished else { return }
                if let snapshot,
                   snapshot["success"] as? Bool == true,
                   snapshot["details"] as? Bool == true {
                    if self.successDetectedAt == nil {
                        self.successDetectedAt = Date()
                        self.successWalletBaseline = walletBalanceBeforePoll
                    }
                    self.pendingSuccessSnapshot = snapshot
                    if let detectedAt = self.successDetectedAt,
                       Date().timeIntervalSince(detectedAt) >= 0.9,
                       self.walletBalanceChanged(in: snapshot) || Date().timeIntervalSince(detectedAt) >= 2.0 {
                        self.finish(snapshot, mode: "success")
                    } else {
                        self.schedulePoll(after: 0.3)
                    }
                } else if let detectedAt = self.successDetectedAt,
                          Date().timeIntervalSince(detectedAt) >= 2.0,
                          let pending = self.pendingSuccessSnapshot {
                    // Keep polling briefly after the success toast disappears so the
                    // portal has time to refresh its wallet before this screen closes.
                    var finalSnapshot = snapshot ?? pending
                    finalSnapshot["success"] = true
                    finalSnapshot["details"] = true
                    if (finalSnapshot["operationType"] as? String ?? "").isEmpty,
                       let operationType = pending["operationType"] as? String {
                        finalSnapshot["operationType"] = operationType
                    }
                    if (finalSnapshot["operationText"] as? String ?? "").isEmpty,
                       let operationText = pending["operationText"] as? String {
                        finalSnapshot["operationText"] = operationText
                    }
                    self.finish(finalSnapshot, mode: "success")
                } else {
                    self.schedulePoll(after: self.successDetectedAt == nil ? 0.4 : 0.3)
                }
            }
        }
        pollWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func walletBalanceChanged(in snapshot: JSObject) -> Bool {
        guard let baseline = successWalletBaseline?.doubleValue,
              let current = snapshot["walletBalance"] as? NSNumber else { return false }
        return abs(current.doubleValue - baseline) > 0.0001
    }

    private func readSnapshot(completion: @escaping (JSObject?) -> Void) {
        guard let webView, !finished else { completion(nil); return }
        webView.evaluateJavaScript(Self.snapshotScript) { [weak self] value, _ in
            guard let self,
                  let string = value as? String,
                  let data = string.data(using: .utf8),
                  let jsonObject = (try? JSONSerialization.jsonObject(with: data)) as? NSDictionary,
                  var snapshot = JSTypes.coerceDictionaryToJSObject(jsonObject) else {
                completion(nil)
                return
            }

            let customerId = snapshot["customerId"] as? String ?? ""
            if customerId != self.currentCustomerId {
                // Keep the last detail page while the portal navigates to its
                // success/receipt screen, which often no longer has an ID in its URL.
                let isSuccessScreen = snapshot["success"] as? Bool == true
                let shouldClearPreviousCustomer =
                    (!customerId.isEmpty && (!self.cachedFields.isEmpty || self.cachedDetails || !self.cachedDetailsText.isEmpty)) ||
                    (customerId.isEmpty && !isSuccessScreen)
                if shouldClearPreviousCustomer {
                    self.cachedFields.removeAll()
                    self.cachedDetailsText = ""
                    self.cachedDetails = false
                    self.preOperationExpiryDate = ""
                }
                self.currentCustomerId = customerId
            }

            let observedFields = snapshot["fields"] as? [String: Any] ?? [:]
            snapshot["observedFields"] = JSTypes.coerceDictionaryToJSObject(observedFields as NSDictionary) ?? [:]
            snapshot["observedText"] = snapshot["text"] as? String ?? ""
            if snapshot["success"] as? Bool != true,
               snapshot["details"] as? Bool == true {
                let expiry = (observedFields["expiryDate"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let renewal = (observedFields["renewalDate"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !expiry.isEmpty || !renewal.isEmpty {
                    self.preOperationExpiryDate = expiry.isEmpty ? renewal : expiry
                }
            }
            if !self.preOperationExpiryDate.isEmpty {
                snapshot["previousExpiryDate"] = self.preOperationExpiryDate
            }

            if let fields = snapshot["fields"] as? [String: Any],
               snapshot["details"] as? Bool == true {
                if let newName = fields["name"] as? String,
                   let oldName = self.cachedFields["name"] as? String,
                   !oldName.isEmpty, !newName.isEmpty,
                   oldName.localizedCaseInsensitiveCompare(newName) != .orderedSame {
                    self.cachedFields.removeAll()
                    self.cachedDetailsText = ""
                    self.cachedDetails = false
                }
                for (key, value) in fields where key != "deviceName" {
                    if let text = value as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        self.cachedFields[key] = value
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
            if let balance = snapshot["walletBalance"] as? NSNumber, balance.doubleValue >= 0 {
                self.cachedWalletBalance = balance
                self.cachedWalletText = snapshot["walletText"] as? String ?? self.cachedWalletText
            } else if snapshot["success"] as? Bool != true,
                      self.successDetectedAt == nil,
                      let balance = self.cachedWalletBalance {
                snapshot["walletBalance"] = balance
            }
            if self.successDetectedAt == nil,
               snapshot["success"] as? Bool != true,
               !self.cachedWalletText.isEmpty {
                let currentWalletText = snapshot["walletText"] as? String ?? ""
                if !currentWalletText.contains(self.cachedWalletText) {
                    snapshot["walletText"] = [currentWalletText, self.cachedWalletText]
                        .filter { !$0.isEmpty }
                        .joined(separator: "\n")
                }
            }
            if snapshot["authenticated"] as? Bool == true {
                self.savePendingPortalCredentials()
                if self.savedCredentialsThisSession { snapshot["credentialsSaved"] = true }
            }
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

    private func savePendingPortalCredentials() {
        guard let credentials = pendingPortalCredentials else { return }
        if Self.savePortalCredentials(username: credentials.username, password: credentials.password) {
            pendingPortalCredentials = nil
            savedCredentialsThisSession = true
        }
    }

    private static let portalKeychainService = "com.subscribermanager.app.provider-portal"

    private static func loadPortalCredentials() -> [String: String]? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: portalKeychainService,
            kSecAttrAccount as String: "admin.ftth.iq",
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let value = try? JSONSerialization.jsonObject(with: data) as? [String: String] else { return nil }
        return value
    }

    private static func savePortalCredentials(username: String, password: String) -> Bool {
        guard let data = try? JSONSerialization.data(withJSONObject: ["username": username, "password": password]) else { return false }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: portalKeychainService,
            kSecAttrAccount as String: "admin.ftth.iq"
        ]
        let attributes: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
        }
        return status == errSecSuccess
    }

    private static func portalCredentialScript(username: String, password: String) -> String {
        let credentials: [String: String] = ["username": username, "password": password]
        guard let data = try? JSONSerialization.data(withJSONObject: credentials),
              let json = String(data: data, encoding: .utf8) else { return "" }
        return #"""
        (() => {
          const credentials = \#(json);
          if (location.hostname !== 'admin.ftth.iq') return;
          const visible = element => !!element && element.getClientRects().length > 0;
          const usernameField = root => {
            const inputs = Array.from((root || document).querySelectorAll('input:not([type="password"]):not([type="hidden"]):not([type="submit"]):not([type="button"])')).filter(visible);
            return inputs.find(input => /user|email|login|account|اسم|بريد|هاتف|phone/i.test([input.type,input.name,input.id,input.placeholder,input.autocomplete].join(' '))) || inputs[0] || null;
          };
          const setValue = (input, value) => {
            if (!input || !value || input.value === value) return;
            const setter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value')?.set;
            if (setter) setter.call(input, value); else input.value = value;
            input.dispatchEvent(new Event('input', {bubbles:true}));
            input.dispatchEvent(new Event('change', {bubbles:true}));
          };
          const capture = root => {
            const scope = root && root.querySelectorAll ? root : document;
            const password = Array.from(scope.querySelectorAll('input[type="password"]')).find(visible);
            const user = usernameField(password?.form || scope);
            if (!password || !user || !user.value || !password.value) return;
            try { window.webkit.messageHandlers.portalLogin.postMessage({username:user.value.trim(), password:password.value}); } catch (_) {}
          };
          const enhance = () => {
            if (location.hostname !== 'admin.ftth.iq') return;
            const passwords = Array.from(document.querySelectorAll('input[type="password"]')).filter(visible);
            const password = passwords[0];
            if (!password) return;
            password.setAttribute('autocomplete', 'current-password');
            const user = usernameField(password.form || document);
            if (user) user.setAttribute('autocomplete', 'username');
            if (credentials.username && credentials.password && user && password) {
              if (!user.value) setValue(user, credentials.username);
              if (!password.value && (!user.value || user.value.trim() === credentials.username)) setValue(password, credentials.password);
            }
          };
          document.addEventListener('submit', event => capture(event.target), true);
          document.addEventListener('click', event => {
            const button = event.target.closest?.('button,input[type="submit"]');
            if (button) setTimeout(() => capture(button.form || button.closest('form') || document), 0);
          }, true);
          enhance();
          new MutationObserver(enhance).observe(document.documentElement, {childList:true,subtree:true});
          setInterval(enhance, 900);
        })();
        """#
    }
}

private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?

    init(target: WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}
