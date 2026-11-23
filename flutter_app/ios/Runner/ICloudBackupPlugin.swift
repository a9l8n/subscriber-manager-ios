import Flutter
import Foundation
import UIKit
import UniformTypeIdentifiers

final class ICloudBackupPlugin: NSObject, FlutterPlugin, UIDocumentPickerDelegate {
  private let bookmarkKey = "subscriberManagerICloudDriveFolderBookmark"
  private let fileName = "إدارة-المشتركين-نسخة-تلقائية.json"
  private weak var registrar: FlutterPluginRegistrar?
  private var pendingResult: FlutterResult?

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "agent.portal/icloud_backup",
      binaryMessenger: registrar.messenger()
    )
    let instance = ICloudBackupPlugin()
    instance.registrar = registrar
    registrar.addMethodCallDelegate(instance, channel: channel)
    registrar.publish(instance)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "chooseFolder": chooseFolder(result)
    case "status":
      let folder = resolveFolder()
      result(["connected": folder != nil, "folderName": folder?.lastPathComponent ?? ""])
    case "save":
      guard let arguments = call.arguments as? [String: Any],
            let json = arguments["json"] as? String, !json.isEmpty else {
        result(FlutterError(code: "invalid_backup", message: "بيانات النسخة فارغة", details: nil))
        return
      }
      do {
        try write(json)
        result(["saved": true, "fileName": fileName])
      } catch {
        result(FlutterError(code: "icloud_save_failed", message: error.localizedDescription, details: nil))
      }
    case "restore":
      do { result(["json": try read()]) }
      catch { result(FlutterError(code: "icloud_restore_failed", message: error.localizedDescription, details: nil)) }
    case "disconnect":
      UserDefaults.standard.removeObject(forKey: bookmarkKey)
      result(["connected": false])
    default: result(FlutterMethodNotImplemented)
    }
  }

  private func chooseFolder(_ result: @escaping FlutterResult) {
    DispatchQueue.main.async { [weak self] in
      guard let self, let presenter = self.registrar?.viewController else {
        result(FlutterError(code: "picker_unavailable", message: "تعذر فتح اختيار مجلد iCloud Drive", details: nil))
        return
      }
      guard self.pendingResult == nil else {
        result(FlutterError(code: "picker_busy", message: "اختيار مجلد النسخ مفتوح بالفعل", details: nil))
        return
      }
      let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
      picker.delegate = self
      picker.allowsMultipleSelection = false
      self.pendingResult = result
      presenter.present(picker, animated: true)
    }
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    guard let result = pendingResult else { return }
    pendingResult = nil
    guard let folder = urls.first else {
      result(["cancelled": true, "connected": false])
      return
    }
    let accessed = folder.startAccessingSecurityScopedResource()
    defer { if accessed { folder.stopAccessingSecurityScopedResource() } }
    do {
      let bookmark = try folder.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
      UserDefaults.standard.set(bookmark, forKey: bookmarkKey)
      result(["cancelled": false, "connected": true, "folderName": folder.lastPathComponent])
    } catch {
      result(FlutterError(code: "bookmark_failed", message: error.localizedDescription, details: nil))
    }
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    guard let result = pendingResult else { return }
    pendingResult = nil
    result(["cancelled": true, "connected": false])
  }

  private func resolveFolder() -> URL? {
    guard let bookmark = UserDefaults.standard.data(forKey: bookmarkKey) else { return nil }
    var stale = false
    guard let folder = try? URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) else { return nil }
    if stale, let renewed = try? folder.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
      UserDefaults.standard.set(renewed, forKey: bookmarkKey)
    }
    return folder
  }

  private func withFolder<T>(_ body: (URL) throws -> T) throws -> T {
    guard let folder = resolveFolder() else {
      throw NSError(domain: "ICloudBackup", code: 1, userInfo: [NSLocalizedDescriptionKey: "اختَر مجلدًا في iCloud Drive أولًا"])
    }
    let accessed = folder.startAccessingSecurityScopedResource()
    defer { if accessed { folder.stopAccessingSecurityScopedResource() } }
    return try body(folder)
  }

  private func write(_ json: String) throws {
    try withFolder { folder in
      let target = folder.appendingPathComponent(fileName, isDirectory: false)
      guard let data = json.data(using: .utf8) else {
        throw NSError(domain: "ICloudBackup", code: 2, userInfo: [NSLocalizedDescriptionKey: "تعذر تجهيز النسخة"])
      }
      let coordinator = NSFileCoordinator(filePresenter: nil)
      var coordinationError: NSError?
      var writeError: Error?
      let options: NSFileCoordinator.WritingOptions = FileManager.default.fileExists(atPath: target.path) ? .forReplacing : []
      coordinator.coordinate(writingItemAt: target, options: options, error: &coordinationError) { url in
        do { try data.write(to: url, options: .atomic) } catch { writeError = error }
      }
      if let coordinationError { throw coordinationError }
      if let writeError { throw writeError }
    }
  }

  private func read() throws -> String {
    try withFolder { folder in
      let target = folder.appendingPathComponent(fileName, isDirectory: false)
      let coordinator = NSFileCoordinator(filePresenter: nil)
      var coordinationError: NSError?
      var readError: Error?
      var contents: String?
      coordinator.coordinate(readingItemAt: target, options: [], error: &coordinationError) { url in
        do { contents = try String(contentsOf: url, encoding: .utf8) } catch { readError = error }
      }
      if let coordinationError { throw coordinationError }
      if let readError { throw readError }
      guard let contents else {
        throw NSError(domain: "ICloudBackup", code: 3, userInfo: [NSLocalizedDescriptionKey: "لم يتم العثور على نسخة في المجلد المحدد"])
      }
      return contents
    }
  }
}
