import AuthenticationServices
import CryptoKit
import Foundation
import Security
import UIKit

// MARK: - Google Drive Credentials (Keychain JSON Payload)

struct GoogleDriveCredentials: Codable, Equatable, Sendable {
    var accessToken: String
    var refreshToken: String
    var clientID: String
    var clientSecret: String
    var expiresAt: Date?

    init(
        accessToken: String = "",
        refreshToken: String = "",
        clientID: String = "",
        clientSecret: String = "",
        expiresAt: Date? = nil
    ) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.clientID = clientID
        self.clientSecret = clientSecret
        self.expiresAt = expiresAt
    }

    var canRefresh: Bool {
        !refreshToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !clientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func needsRefresh(now: Date = Date(), leewaySeconds: TimeInterval = 120) -> Bool {
        if accessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        guard let expiresAt else { return false }
        return now.addingTimeInterval(leewaySeconds) >= expiresAt
    }
}

// MARK: - OAuth 2.0 (PKCE) & Token Lifecycle Extension

extension GoogleDriveClient {
    static let savedClientIDKey = "glassmpv.googleDrive.savedClientID"
    static let oauthPlaygroundURL = URL(
        string: "https://developers.google.com/oauthplayground/?scope=https://www.googleapis.com/auth/drive.readonly"
    )!

    static func loadSavedClientID(defaults: UserDefaults = .standard) -> String {
        (defaults.string(forKey: savedClientIDKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func saveClientID(_ clientID: String, defaults: UserDefaults = .standard) {
        let trimmed = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        defaults.set(trimmed, forKey: savedClientIDKey)
    }

    static func encodeCredentials(_ credentials: GoogleDriveCredentials) -> String {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(credentials),
              let text = String(data: data, encoding: .utf8) else {
            return credentials.accessToken
        }
        return text
    }

    static func decodeCredentials(from secret: String) -> GoogleDriveCredentials? {
        let trimmed = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("{"), let data = trimmed.data(using: .utf8) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            if let decoded = try? decoder.decode(GoogleDriveCredentials.self, from: data) {
                return decoded
            }
            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let access = ((json["access_token"] as? String) ?? (json["accessToken"] as? String) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let refresh = ((json["refresh_token"] as? String) ?? (json["refreshToken"] as? String) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let clientID = ((json["client_id"] as? String) ?? (json["clientID"] as? String) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let clientSecret = ((json["client_secret"] as? String) ?? (json["clientSecret"] as? String) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                var expiresAt: Date?
                if let expiryStr = json["expiry"] as? String {
                    let isoWithFrac = ISO8601DateFormatter()
                    isoWithFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                    expiresAt = isoWithFrac.date(from: expiryStr) ?? ISO8601DateFormatter().date(from: expiryStr)
                } else if let expiresIn = json["expires_in"] as? Double, expiresIn > 0 {
                    expiresAt = Date().addingTimeInterval(expiresIn)
                } else if let expiresInInt = json["expires_in"] as? Int, expiresInInt > 0 {
                    expiresAt = Date().addingTimeInterval(Double(expiresInInt))
                }
                if !access.isEmpty || (!refresh.isEmpty && !clientID.isEmpty) {
                    return GoogleDriveCredentials(
                        accessToken: access,
                        refreshToken: refresh,
                        clientID: clientID,
                        clientSecret: clientSecret,
                        expiresAt: expiresAt
                    )
                }
            }
        }
        let stripped = trimmed.hasPrefix("Bearer ")
            ? String(trimmed.dropFirst("Bearer ".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            : trimmed
        guard !stripped.isEmpty else { return nil }
        return GoogleDriveCredentials(accessToken: stripped)
    }

    static func redirectURI(forClientID rawClientID: String) -> (uri: String, callbackScheme: String)? {
        let trimmed = rawClientID.trimmingCharacters(in: .whitespacesAndNewlines)
        let suffix = ".apps.googleusercontent.com"
        guard trimmed.lowercased().hasSuffix(suffix) else { return nil }
        let prefix = String(trimmed.dropLast(suffix.count))
        guard !prefix.isEmpty, !prefix.contains(" "), !prefix.contains("/") else { return nil }
        let scheme = "com.googleusercontent.apps.\(prefix)"
        return (uri: "\(scheme):/oauth2redirect/google", callbackScheme: scheme)
    }

    static func generatePKCEPair() -> (verifier: String, challenge: String) {
        var bytes = [UInt8](repeating: 0, count: 32)
        let verifierData: Data = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess
            ? Data(bytes)
            : Data((UUID().uuidString + UUID().uuidString).utf8)
        let verifier = base64URLEncode(verifierData)
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return (verifier, base64URLEncode(Data(digest)))
    }

    static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func buildAuthorizationURL(
        clientID: String,
        redirectURI: String,
        codeChallenge: String,
        state: String
    ) -> URL? {
        guard var components = URLComponents(string: authEndpoint) else { return nil }
        components.queryItems = [
            URLQueryItem(name: "client_id", value: clientID.trimmingCharacters(in: .whitespacesAndNewlines)),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: driveReadonlyScope),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "select_account consent"),
            URLQueryItem(name: "code_challenge", value: codeChallenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state)
        ]
        return components.url
    }

    static func parseOAuthCallbackURL(_ url: URL, expectedState: String) throws -> String {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw MediaSourceClientError.serverError("Google 授权回调地址格式无效")
        }
        let items = components.queryItems ?? []
        if let err = items.first(where: { $0.name == "error" })?.value, !err.isEmpty {
            let desc = items.first(where: { $0.name == "error_description" })?.value ?? err
            throw MediaSourceClientError.invalidCredentials("Google 授权未完成：\(desc)")
        }
        if !expectedState.isEmpty {
            let returnedState = items.first(where: { $0.name == "state" })?.value ?? ""
            guard returnedState == expectedState else {
                throw MediaSourceClientError.invalidCredentials("Google 授权状态校验不匹配，请重试")
            }
        }
        guard let code = items.first(where: { $0.name == "code" })?.value, !code.isEmpty else {
            throw MediaSourceClientError.serverError("Google 授权回调缺少 code 参数")
        }
        return code
    }

    static func exchangeAuthorizationCode(
        code: String,
        clientID: String,
        clientSecret: String = "",
        redirectURI: String,
        codeVerifier: String,
        session: URLSession = .shared
    ) async throws -> GoogleDriveCredentials {
        guard let url = URL(string: tokenEndpoint) else {
            throw MediaSourceClientError.invalidURL("Google Token 接口地址无效")
        }
        let trimmedID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSecret = clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        var params: [(String, String)] = [
            ("code", code),
            ("client_id", trimmedID),
            ("redirect_uri", redirectURI),
            ("grant_type", "authorization_code"),
            ("code_verifier", codeVerifier)
        ]
        if !trimmedSecret.isEmpty { params.append(("client_secret", trimmedSecret)) }
        let data = try await postForm(url: url, params: params, serviceName: "Google OAuth", session: session)
        return try parseTokenResponseJSON(data, clientID: trimmedID, clientSecret: trimmedSecret, existingRefreshToken: "")
    }

    static func refreshAccessToken(
        credentials: GoogleDriveCredentials,
        session: URLSession = .shared
    ) async throws -> GoogleDriveCredentials {
        let refreshToken = credentials.refreshToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let clientID = credentials.clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !refreshToken.isEmpty, !clientID.isEmpty else {
            throw MediaSourceClientError.invalidCredentials("Google 登录令牌已过期且缺少 Refresh Token，请重新授权登录")
        }
        guard let url = URL(string: tokenEndpoint) else {
            throw MediaSourceClientError.invalidURL("Google Token 刷新地址无效")
        }
        let trimmedSecret = credentials.clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        var params: [(String, String)] = [
            ("client_id", clientID),
            ("refresh_token", refreshToken),
            ("grant_type", "refresh_token")
        ]
        if !trimmedSecret.isEmpty { params.append(("client_secret", trimmedSecret)) }
        let data = try await postForm(url: url, params: params, serviceName: "Google Token 刷新", session: session)
        return try parseTokenResponseJSON(data, clientID: clientID, clientSecret: trimmedSecret, existingRefreshToken: refreshToken)
    }

    static func parseTokenResponseJSON(
        _ data: Data,
        clientID: String,
        clientSecret: String,
        existingRefreshToken: String,
        now: Date = Date()
    ) throws -> GoogleDriveCredentials {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MediaSourceClientError.serverError("Google OAuth 令牌响应格式异常")
        }
        if let err = root["error"] as? String, !err.isEmpty {
            let desc = (root["error_description"] as? String) ?? err
            throw MediaSourceClientError.invalidCredentials("Google 授权失败：\(desc)")
        }
        guard let accessToken = root["access_token"] as? String, !accessToken.isEmpty else {
            throw MediaSourceClientError.serverError("Google OAuth 响应缺少 access_token")
        }
        let refreshToken = (root["refresh_token"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveRefresh = (refreshToken?.isEmpty == false) ? refreshToken! : existingRefreshToken
        var expiresAt: Date?
        if let expiresIn = root["expires_in"] as? Double, expiresIn > 0 {
            expiresAt = now.addingTimeInterval(expiresIn)
        } else if let expiresInInt = root["expires_in"] as? Int, expiresInInt > 0 {
            expiresAt = now.addingTimeInterval(Double(expiresInInt))
        }
        return GoogleDriveCredentials(
            accessToken: accessToken,
            refreshToken: effectiveRefresh,
            clientID: clientID,
            clientSecret: clientSecret,
            expiresAt: expiresAt
        )
    }

    static func ensureValidCredentials(
        secret: String,
        session: URLSession = .shared,
        onCredentialsRefresh: (@Sendable (String) -> Void)? = nil
    ) async throws -> GoogleDriveCredentials {
        guard var creds = decodeCredentials(from: secret) else {
            throw MediaSourceClientError.invalidCredentials("请先授权登录或粘贴 Google Drive 访问令牌")
        }
        if creds.needsRefresh() {
            if creds.canRefresh {
                creds = try await refreshAccessToken(credentials: creds, session: session)
                onCredentialsRefresh?(encodeCredentials(creds))
            } else if creds.accessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw MediaSourceClientError.invalidCredentials("Google Drive 访问令牌为空，请重新授权登录")
            }
        }
        return creds
    }

    private static func postForm(
        url: URL,
        params: [(String, String)],
        serviceName: String,
        session: URLSession
    ) async throws -> Data {
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let bodyString = params.map { "\(formURLEncode($0.0))=\(formURLEncode($0.1))" }.joined(separator: "&")
        req.httpBody = Data(bodyString.utf8)
        let (data, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            if let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let desc = (root["error_description"] as? String) ?? (root["error"] as? String) ?? "HTTP \(http.statusCode)"
                throw MediaSourceClientError.invalidCredentials("\(serviceName) 失败：\(desc)")
            }
            try validateHTTPResponse(resp, data: data, serviceName: serviceName)
        }
        return data
    }

    private static func formURLEncode(_ text: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
    }
}

// MARK: - iOS Native ASWebAuthenticationSession Runner (OAuth 2.0 + PKCE)

@MainActor
final class GoogleDriveOAuthSession: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var activeSession: ASWebAuthenticationSession?

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        if let keyWindow = scenes.flatMap(\.windows).first(where: \.isKeyWindow) { return keyWindow }
        if let firstWindow = scenes.flatMap(\.windows).first { return firstWindow }
        return ASPresentationAnchor()
    }

    func authorize(clientID: String, clientSecret: String = "") async throws -> GoogleDriveCredentials {
        let trimmedClientID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let redirect = GoogleDriveClient.redirectURI(forClientID: trimmedClientID) else {
            throw MediaSourceClientError.invalidCredentials(
                "请输入有效的 Google iOS OAuth Client ID（格式如 xxxxx.apps.googleusercontent.com）"
            )
        }
        let pkce = GoogleDriveClient.generatePKCEPair()
        let state = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        guard let authURL = GoogleDriveClient.buildAuthorizationURL(
            clientID: trimmedClientID,
            redirectURI: redirect.uri,
            codeChallenge: pkce.challenge,
            state: state
        ) else {
            throw MediaSourceClientError.invalidURL("Google 授权链接构建失败")
        }

        let callbackURL: URL = try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(
                url: authURL,
                callbackURLScheme: redirect.callbackScheme
            ) { [weak self] url, error in
                Task { @MainActor in
                    self?.activeSession = nil
                    if let error {
                        let nsErr = error as NSError
                        if nsErr.domain == ASWebAuthenticationSessionErrorDomain,
                           nsErr.code == ASWebAuthenticationSessionError.canceledLogin.rawValue {
                            continuation.resume(throwing: MediaSourceClientError.invalidCredentials("已取消 Google 授权登录"))
                        } else {
                            continuation.resume(throwing: error)
                        }
                        return
                    }
                    guard let url else {
                        continuation.resume(throwing: MediaSourceClientError.serverError("未收到 Google 授权回调"))
                        return
                    }
                    continuation.resume(returning: url)
                }
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            self.activeSession = session
            if !session.start() {
                self.activeSession = nil
                continuation.resume(throwing: MediaSourceClientError.serverError("无法拉起系统 Google 登录弹窗"))
            }
        }

        let code = try GoogleDriveClient.parseOAuthCallbackURL(callbackURL, expectedState: state)
        return try await GoogleDriveClient.exchangeAuthorizationCode(
            code: code,
            clientID: trimmedClientID,
            clientSecret: clientSecret,
            redirectURI: redirect.uri,
            codeVerifier: pkce.verifier
        )
    }
}
