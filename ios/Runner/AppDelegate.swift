import Flutter
import UIKit
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    UNUserNotificationCenter.current().delegate = self as UNUserNotificationCenterDelegate
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "ICloudBackupPlugin") {
      ICloudBackupPlugin.register(with: registrar)
    }
  }
}

private final class ICloudBackupPlugin: NSObject, FlutterPlugin {
  private static let channelName = "com.subscribermanager.app/icloud_backup"
  private static let backupPath = ["Documents", "Wakeel", "wakeel-app-backup.json"]

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: channelName,
      binaryMessenger: registrar.messenger()
    )
    let instance = ICloudBackupPlugin()
    registrar.addMethodCallDelegate(instance, channel: channel)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "isAvailable":
      DispatchQueue.global(qos: .utility).async {
        let available = FileManager.default.url(forUbiquityContainerIdentifier: nil) != nil
        DispatchQueue.main.async { result(available) }
      }
    case "saveBackup":
      guard
        let arguments = call.arguments as? [String: Any],
        let json = arguments["json"] as? String
      else {
        result(FlutterError(
          code: "invalid_backup",
          message: "ملف النسخة غير صالح",
          details: nil
        ))
        return
      }
      DispatchQueue.global(qos: .utility).async {
        do {
          guard let container = FileManager.default.url(
            forUbiquityContainerIdentifier: nil
          ) else {
            throw NSError(
              domain: "WakeelICloud",
              code: 1,
              userInfo: [NSLocalizedDescriptionKey: "حاوية iCloud غير مفعّلة لهذا التطبيق"]
            )
          }
          let directory = self.backupPath.dropLast().reduce(container) {
            $0.appendingPathComponent($1, isDirectory: true)
          }
          try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
          )
          let file = self.backupPath.last!
          let destination = directory.appendingPathComponent(file)
          try Data(json.utf8).write(to: destination, options: .atomic)
          DispatchQueue.main.async { result(nil) }
        } catch {
          DispatchQueue.main.async {
            result(FlutterError(
              code: "icloud_write_failed",
              message: error.localizedDescription,
              details: nil
            ))
          }
        }
      }
    case "readBackup":
      DispatchQueue.global(qos: .utility).async {
        do {
          guard let container = FileManager.default.url(
            forUbiquityContainerIdentifier: nil
          ) else {
            throw NSError(
              domain: "WakeelICloud",
              code: 1,
              userInfo: [NSLocalizedDescriptionKey: "حاوية iCloud غير مفعّلة لهذا التطبيق"]
            )
          }
          let file = self.backupPath.reduce(container) {
            $0.appendingPathComponent($1, isDirectory: $1 != self.backupPath.last)
          }
          let json = try? String(contentsOf: file, encoding: .utf8)
          DispatchQueue.main.async { result(json) }
        } catch {
          DispatchQueue.main.async {
            result(FlutterError(
              code: "icloud_read_failed",
              message: error.localizedDescription,
              details: nil
            ))
          }
        }
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }
}
