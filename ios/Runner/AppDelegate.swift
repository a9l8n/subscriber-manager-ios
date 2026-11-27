import Flutter
import UIKit
import UserNotifications
import BackgroundTasks

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    UNUserNotificationCenter.current().delegate = self as UNUserNotificationCenterDelegate
    BGTaskScheduler.shared.register(
      forTaskWithIdentifier: BackgroundRefresh.identifier,
      using: nil
    ) { task in
      BackgroundRefresh.handle(task as! BGAppRefreshTask)
    }
    BackgroundRefresh.schedule()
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

  /// iCloud إذا كان متاحاً، وإلا مجلد Documents المحلي (يظهر في تطبيق الملفات).
  private static func baseDirectory() throws -> URL {
    if let container = FileManager.default.url(forUbiquityContainerIdentifier: nil) {
      return container
    }
    // مسار backupPath يبدأ بـ Documents، فالأساس هو مجلد التطبيق
    return URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
  }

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
        DispatchQueue.main.async { result(true) }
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
          let container = try Self.baseDirectory()
          let directory = Self.backupPath.dropLast().reduce(container) {
            $0.appendingPathComponent($1, isDirectory: true)
          }
          try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
          )
          let file = Self.backupPath.last!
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
          let container = try Self.baseDirectory()
          let file = Self.backupPath.reduce(container) {
            $0.appendingPathComponent($1, isDirectory: $1 != Self.backupPath.last)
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

/// تحديث خلفي: يشغّل محرك Flutter بدون واجهة لفحص عطل الفات وإرسال الإشعار.
enum BackgroundRefresh {
  static let identifier = "com.subscribermanager.app.refresh"
  private static var engine: FlutterEngine?
  private static var currentTask: BGAppRefreshTask?

  static func schedule() {
    let request = BGAppRefreshTaskRequest(identifier: identifier)
    request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
    try? BGTaskScheduler.shared.submit(request)
  }

  static func handle(_ task: BGAppRefreshTask) {
    schedule()
    currentTask = task
    task.expirationHandler = { finish(success: false) }
    DispatchQueue.main.async {
      let bg = FlutterEngine(name: "wakeel_bg", project: nil, allowHeadlessExecution: true)
      engine = bg
      let started = bg.run(
        withEntrypoint: "backgroundMain",
        libraryURI: "package:wakeel_app/main.dart"
      )
      if !started {
        finish(success: false)
        return
      }
      GeneratedPluginRegistrant.register(with: bg)
      let channel = FlutterMethodChannel(
        name: "com.subscribermanager.app/bg",
        binaryMessenger: bg.binaryMessenger
      )
      channel.setMethodCallHandler { call, result in
        if call.method == "done" {
          result(nil)
          finish(success: true)
        } else {
          result(FlutterMethodNotImplemented)
        }
      }
    }
  }

  private static func finish(success: Bool) {
    guard let task = currentTask else { return }
    currentTask = nil
    engine?.destroyContext()
    engine = nil
    task.setTaskCompleted(success: success)
  }
}
