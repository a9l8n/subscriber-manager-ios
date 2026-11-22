import Capacitor
import Foundation
import UIKit
import UniformTypeIdentifiers

@objc(ICloudBackupPlugin)
public class ICloudBackupPlugin: CAPPlugin, CAPBridgedPlugin, UIDocumentPickerDelegate {
    public let identifier = "ICloudBackupPlugin"
    public let jsName = "ICloudBackup"
    public let pluginMethods: [CAPPluginMethod] = [
        CAPPluginMethod(name: "chooseFolder", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "status", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "save", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "restore", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "disconnect", returnType: CAPPluginReturnPromise)
    ]

    private let bookmarkKey = "subscriberManagerICloudDriveFolderBookmark"
    private let backupFileName = "إدارة-المشتركين-نسخة-تلقائية.json"
    private var pendingFolderCall: CAPPluginCall?

    @objc func chooseFolder(_ call: CAPPluginCall) {
        DispatchQueue.main.async { [weak self] in
            guard let self, let presenter = self.bridge?.viewController else {
                call.reject("تعذر فتح اختيار مجلد iCloud Drive")
                return
            }
            guard self.pendingFolderCall == nil else {
                call.reject("اختيار مجلد النسخ مفتوح بالفعل")
                return
            }

            let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
            picker.delegate = self
            picker.allowsMultipleSelection = false
            self.pendingFolderCall = call
            presenter.present(picker, animated: true)
        }
    }

    @objc func status(_ call: CAPPluginCall) {
        guard let folder = resolveFolder() else {
            call.resolve(["connected": false, "folderName": ""])
            return
        }
        call.resolve(["connected": true, "folderName": folder.lastPathComponent])
    }

    @objc func save(_ call: CAPPluginCall) {
        guard let json = call.getString("json"), !json.isEmpty else {
            call.reject("بيانات النسخة فارغة")
            return
        }

        DispatchQueue.global(qos: .utility).async { [weak self] in
            do {
                guard let self else { throw ICloudBackupError.unavailable }
                try self.write(json)
                DispatchQueue.main.async {
                    call.resolve(["saved": true, "fileName": self.backupFileName])
                }
            } catch {
                DispatchQueue.main.async { call.reject(error.localizedDescription) }
            }
        }
    }

    @objc func restore(_ call: CAPPluginCall) {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            do {
                guard let self else { throw ICloudBackupError.unavailable }
                let json = try self.read()
                DispatchQueue.main.async { call.resolve(["json": json]) }
            } catch {
                DispatchQueue.main.async { call.reject(error.localizedDescription) }
            }
        }
    }

    @objc func disconnect(_ call: CAPPluginCall) {
        UserDefaults.standard.removeObject(forKey: bookmarkKey)
        call.resolve(["connected": false])
    }

    public func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let call = pendingFolderCall else { return }
        pendingFolderCall = nil
        guard let folder = urls.first else {
            call.resolve(["cancelled": true, "connected": false])
            return
        }

        let didAccess = folder.startAccessingSecurityScopedResource()
        defer { if didAccess { folder.stopAccessingSecurityScopedResource() } }
        do {
            let bookmark = try folder.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
            UserDefaults.standard.set(bookmark, forKey: bookmarkKey)
            call.resolve(["cancelled": false, "connected": true, "folderName": folder.lastPathComponent])
        } catch {
            call.reject("تعذر حفظ صلاحية مجلد iCloud Drive: \(error.localizedDescription)")
        }
    }

    public func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        guard let call = pendingFolderCall else { return }
        pendingFolderCall = nil
        call.resolve(["cancelled": true, "connected": false])
    }

    private func resolveFolder() -> URL? {
        guard let bookmark = UserDefaults.standard.data(forKey: bookmarkKey) else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) else {
            return nil
        }
        if stale, let renewed = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
            UserDefaults.standard.set(renewed, forKey: bookmarkKey)
        }
        return url
    }

    private func withFolderAccess<T>(_ action: (URL) throws -> T) throws -> T {
        guard let folder = resolveFolder() else { throw ICloudBackupError.folderNotSelected }
        let didAccess = folder.startAccessingSecurityScopedResource()
        defer { if didAccess { folder.stopAccessingSecurityScopedResource() } }
        return try action(folder)
    }

    private func write(_ json: String) throws {
        try withFolderAccess { folder in
            let target = folder.appendingPathComponent(backupFileName, isDirectory: false)
            guard let data = json.data(using: .utf8) else { throw ICloudBackupError.invalidBackup }
            let coordinator = NSFileCoordinator(filePresenter: nil)
            var coordinationError: NSError?
            var writeError: Error?
            let options: NSFileCoordinator.WritingOptions = FileManager.default.fileExists(atPath: target.path) ? .forReplacing : []
            coordinator.coordinate(writingItemAt: target, options: options, error: &coordinationError) { coordinatedURL in
                do { try data.write(to: coordinatedURL, options: .atomic) }
                catch { writeError = error }
            }
            if let coordinationError { throw coordinationError }
            if let writeError { throw writeError }
        }
    }

    private func read() throws -> String {
        try withFolderAccess { folder in
            let target = folder.appendingPathComponent(backupFileName, isDirectory: false)
            let coordinator = NSFileCoordinator(filePresenter: nil)
            var coordinationError: NSError?
            var readError: Error?
            var contents: String?
            coordinator.coordinate(readingItemAt: target, options: [], error: &coordinationError) { coordinatedURL in
                do { contents = try String(contentsOf: coordinatedURL, encoding: .utf8) }
                catch { readError = error }
            }
            if let coordinationError { throw coordinationError }
            if let readError { throw readError }
            guard let contents else { throw ICloudBackupError.backupNotFound }
            return contents
        }
    }
}

private enum ICloudBackupError: LocalizedError {
    case unavailable
    case folderNotSelected
    case invalidBackup
    case backupNotFound

    var errorDescription: String? {
        switch self {
        case .unavailable: return "ميزة iCloud Drive غير جاهزة"
        case .folderNotSelected: return "اختَر مجلدًا في iCloud Drive أولًا"
        case .invalidBackup: return "تعذر تجهيز بيانات النسخة"
        case .backupNotFound: return "ماكو نسخة محفوظة في مجلد iCloud Drive المختار"
        }
    }
}
