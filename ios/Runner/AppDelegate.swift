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

  private static func baseDirectory() throws -> URL {
    guard let container = FileManager.default.url(forUbiquityContainerIdentifier: nil) else {
      throw NSError(domain: "MILANO.iCloud", code: 1, userInfo: [
        NSLocalizedDescriptionKey: "لم تتوفر حاوية iCloud Drive"
      ])
    }
    return container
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
        let available = (try? Self.baseDirectory()) != nil
        DispatchQueue.main.async { result(available) }
      }
    case "saveBackup":
      guard
        let arguments = call.arguments as? [String: Any],
        let json = arguments["json"] as? String,
        let name = arguments["name"] as? String,
        name.range(of: "^milano-backup-[0-9TZ.\\-]+-v[0-9.+]+$", options: .regularExpression) != nil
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
          let file = "\(name)-\(UUID().uuidString).json"
          let destination = directory.appendingPathComponent(file)
          let bytes = Data(json.utf8)
          try bytes.write(to: destination, options: .atomic)
          guard try Data(contentsOf: destination) == bytes else {
            throw NSError(domain: "MILANO.iCloud", code: 2, userInfo: [
              NSLocalizedDescriptionKey: "محتوى نسخة iCloud لا يطابق المصدر"
            ])
          }
          var confirmed = false
          for _ in 0..<30 {
            var freshURL = destination
            freshURL.removeAllCachedResourceValues()
            if (try? freshURL.resourceValues(forKeys: [.ubiquitousItemIsUploadedKey]).ubiquitousItemIsUploaded) == true {
              confirmed = true
              break
            }
            Thread.sleep(forTimeInterval: 1)
          }
          guard confirmed else {
            throw NSError(domain: "MILANO.iCloud", code: 3, userInfo: [
              NSLocalizedDescriptionKey: "حُفظت النسخة في حاوية iCloud ولم يؤكد النظام اكتمال الرفع بعد"
            ])
          }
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
          let directory = Self.backupPath.dropLast().reduce(container) {
            $0.appendingPathComponent($1, isDirectory: true)
          }
          let old = directory.appendingPathComponent(Self.backupPath.last!)
          let files = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil
          )) ?? []
          let newest = files.filter {
            $0.lastPathComponent.hasPrefix("milano-backup-") &&
              $0.pathExtension == "json"
          }.max { $0.lastPathComponent < $1.lastPathComponent }
          let file = newest ?? old
          if FileManager.default.isUbiquitousItem(at: file) {
            try? FileManager.default.startDownloadingUbiquitousItem(at: file)
          }
          let json = try? String(contentsOf: file, encoding: .utf8)
          if newest != nil && json == nil {
            throw NSError(domain: "MILANO.iCloud", code: 4, userInfo: [
              NSLocalizedDescriptionKey: "ينزّل iCloud أحدث نسخة. حاول مرة أخرى بعد اكتمال التنزيل"
            ])
          }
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
    request.earliestBeginDate = Date(timeIntervalSinceNow: 5 * 60)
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
