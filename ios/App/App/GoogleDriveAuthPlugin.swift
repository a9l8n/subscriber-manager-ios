import AuthenticationServices
import Capacitor
import CryptoKit
import Foundation
import Security
import UIKit

@objc(GoogleDriveAuthPlugin)
public class GoogleDriveAuthPlugin: CAPPlugin, CAPBridgedPlugin, ASWebAuthenticationPresentationContextProviding {
    public let identifier = "GoogleDriveAuthPlugin"
    public let jsName = "GoogleDriveAuth"
    public let pluginMethods: [CAPPluginMethod] = [
        CAPPluginMethod(name: "authorize", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "refresh", returnType: CAPPluginReturnPromise)
    ]

    private var authSession: ASWebAuthenticationSession?
    private let keychainService = "com.subscribermanager.app.google-drive"

    @objc func authorize(_ call: CAPPluginCall) {
        guard let clientId = validClientId(call.getString("clientId")) else {
            call.reject("أدخل OAuth Client ID من نوع iOS لهذا التطبيق")
            return
        }

        if let refreshToken = readRefreshToken(clientId: clientId) {
            exchangeRefreshToken(refreshToken, clientId: clientId, call: call)
            return
        }

        beginAuthorization(clientId: clientId, call: call)
    }

    @objc func refresh(_ call: CAPPluginCall) {
        guard let clientId = validClientId(call.getString("clientId")),
              let refreshToken = readRefreshToken(clientId: clientId) else {
            call.reject("اربط Google Drive من جديد على هذا iPhone")
            return
        }
        exchangeRefreshToken(refreshToken, clientId: clientId, call: call)
    }

    public func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        if let window = bridge?.viewController?.view.window { return window }
        return UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow) ?? UIWindow()
    }

    private func validClientId(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              value.hasSuffix(".apps.googleusercontent.com"),
              value.count < 256 else { return nil }
        return value
    }

    private func callbackScheme(for clientId: String) -> String? {
        let suffix = ".apps.googleusercontent.com"
        guard clientId.hasSuffix(suffix) else { return nil }
        let identifier = String(clientId.dropLast(suffix.count))
        guard !identifier.isEmpty else { return nil }
        return "com.googleusercontent.apps." + identifier
    }

    private func beginAuthorization(clientId: String, call: CAPPluginCall) {
        guard let scheme = callbackScheme(for: clientId) else {
            call.reject("معرّف Google OAuth غير صالح")
            return
        }
        let verifier = randomString(byteCount: 48)
        let state = randomString(byteCount: 24)
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8)))
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let redirectURI = "\(scheme):/oauth2redirect"
        var components = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: clientId),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: "https://www.googleapis.com/auth/drive.file"),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256")
        ]
        guard let url = components.url else {
            call.reject("تعذر فتح تسجيل الدخول إلى Google")
            return
        }

        DispatchQueue.main.async {
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: scheme) { [weak self] callbackURL, error in
                guard let self else { call.reject("تعذر إكمال ربط Google Drive"); return }
                self.authSession = nil
                if let error = error {
                    call.reject("أُلغيت موافقة Google أو تعذر إكمالها", nil, error)
                    return
                }
                guard let callbackURL,
                      let values = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false)?.queryItems,
                      let returnedState = values.first(where: { $0.name == "state" })?.value,
                      returnedState == state else {
                    call.reject("لم تكتمل استجابة Google؛ حاول الربط مرة أخرى")
                    return
                }
                if let error = values.first(where: { $0.name == "error" })?.value {
                    call.reject("رفض Google الإذن: \(error)")
                    return
                }
                guard let code = values.first(where: { $0.name == "code" })?.value else {
                    call.reject("لم يرجع Google رمز التفويض")
                    return
                }
                self.exchangeAuthorizationCode(code, verifier: verifier, clientId: clientId, redirectURI: redirectURI, call: call)
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            self.authSession = session
            if !session.start() {
                self.authSession = nil
                call.reject("تعذر فتح صفحة Google؛ حدّث التطبيق وحاول مرة أخرى")
            }
        }
    }

    private func exchangeAuthorizationCode(_ code: String, verifier: String, clientId: String, redirectURI: String, call: CAPPluginCall) {
        postTokenRequest([
            "client_id": clientId,
            "code": code,
            "code_verifier": verifier,
            "grant_type": "authorization_code",
            "redirect_uri": redirectURI
        ]) { [weak self] result in
            guard let self else { call.reject("تعذر إكمال ربط Google Drive"); return }
            self.finishTokenResponse(result, clientId: clientId, call: call)
        }
    }

    private func exchangeRefreshToken(_ refreshToken: String, clientId: String, call: CAPPluginCall) {
        postTokenRequest([
            "client_id": clientId,
            "refresh_token": refreshToken,
            "grant_type": "refresh_token"
        ]) { [weak self] result in
            guard let self else { call.reject("تعذر تجديد ربط Google Drive"); return }
            self.finishTokenResponse(result, clientId: clientId, call: call)
        }
    }

    private func postTokenRequest(_ values: [String: String], completion: @escaping (Result<[String: Any], Error>) -> Void) {
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var components = URLComponents()
        components.queryItems = values.map { URLQueryItem(name: $0.key, value: $0.value) }
        request.httpBody = components.percentEncodedQuery?.data(using: .utf8)
        URLSession.shared.dataTask(with: request) { data, _, error in
            if let error { completion(.failure(error)); return }
            guard let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                completion(.failure(NSError(domain: "GoogleDriveAuth", code: 1, userInfo: [NSLocalizedDescriptionKey: "لم يرجع Google بيانات صالحة"])))
                return
            }
            if let message = json["error_description"] as? String {
                completion(.failure(NSError(domain: "GoogleDriveAuth", code: 2, userInfo: [NSLocalizedDescriptionKey: message])))
                return
            }
            completion(.success(json))
        }.resume()
    }

    private func finishTokenResponse(_ result: Result<[String: Any], Error>, clientId: String, call: CAPPluginCall) {
        switch result {
        case .failure(let error):
            if (error.localizedDescription.lowercased().contains("invalid_grant")) { deleteRefreshToken(clientId: clientId) }
            call.reject("Google Drive: \(error.localizedDescription)", nil, error)
        case .success(let values):
            guard let accessToken = values["access_token"] as? String else {
                call.reject("لم يرجع Google رمز دخول صالحًا")
                return
            }
            if let refreshToken = values["refresh_token"] as? String, !refreshToken.isEmpty {
                saveRefreshToken(refreshToken, clientId: clientId)
            }
            call.resolve(["access_token": accessToken, "expires_in": values["expires_in"] ?? 3600])
        }
    }

    private func randomString(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private func readRefreshToken(clientId: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: clientId,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func saveRefreshToken(_ token: String, clientId: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: clientId
        ]
        let data = Data(token.utf8)
        let update = [kSecValueData as String: data, kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly] as [String: Any]
        if SecItemUpdate(query as CFDictionary, update as CFDictionary) != errSecSuccess {
            var add = query
            update.forEach { add[$0.key] = $0.value }
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    private func deleteRefreshToken(clientId: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: clientId
        ]
        SecItemDelete(query as CFDictionary)
    }
}
