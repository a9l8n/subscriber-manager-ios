import UIKit
import Capacitor

class AppViewController: CAPBridgeViewController {
    private var foregroundObserver: NSObjectProtocol?

    override open func capacitorDidLoad() {
        bridge?.registerPluginInstance(GoogleDriveAuthPlugin())
        bridge?.registerPluginInstance(ICloudBackupPlugin())
        bridge?.registerPluginInstance(ProviderPortalPlugin())
        webView?.scrollView.showsVerticalScrollIndicator = false
        webView?.scrollView.showsHorizontalScrollIndicator = false
        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.webView?.evaluateJavaScript(
                "window.dispatchEvent(new CustomEvent('nativeappresume',{detail:{background:true}}))"
            )
        }
    }

    deinit {
        if let foregroundObserver {
            NotificationCenter.default.removeObserver(foregroundObserver)
        }
    }
}
