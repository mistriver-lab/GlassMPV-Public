import Foundation
import CryptoKit
import SwiftUI
import UIKit
import WebKit

// MARK: - Spotify Web API client
//
// NOTE: The Spotify /v1/recommendations endpoint was deprecated on
// 2024-11-27 for apps created after that date (403 for new apps), so this
// app does NOT call it. Recommendations come from Spotify's own generated
// playlists instead: Discover Weekly / Daily Mix / Release Radar, fetched
// via /me/playlists and filtered by name.
//
// TODO (user): create a Spotify Developer app at
// https://developer.spotify.com/dashboard and paste its Client ID into
// `SpotifyConfig.clientID` below. The Client ID is a public identifier,
// NOT a secret. Never put a client secret or a password in this app.

enum SpotifyConfig {
    static let clientIDStorageKey = "GlassMusic.plugin.spotify.clientID"
    /// Built-in public Spotify PKCE Client ID (no client secret required; users can still override via Settings).
    static let defaultPublicClientID = "65b708073fc0480ea92a077233ca87bd"
    static let loopbackRedirectURI = "http://127.0.0.1:5588/login"
    static let redirectURI = "glassmusic://spotify-callback"
    static let scopes = "user-library-read user-library-modify playlist-read-private playlist-read-collaborative playlist-modify-public playlist-modify-private user-read-private user-read-email user-top-read user-read-recently-played user-follow-read"

    static var clientID: String {
        let saved = UserDefaults.standard.string(forKey: clientIDStorageKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !saved.isEmpty && saved != "YOUR_SPOTIFY_CLIENT_ID" {
            return saved
        }
        return defaultPublicClientID
    }

    static var isConfigured: Bool {
        !clientID.isEmpty
    }
}

struct SpotifyTokenResponse: Decodable {
    var accessToken: String?
    var refreshToken: String?
    var expiresIn: Int?
    var tokenType: String?
    var error: String?
    var errorDescription: String?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        accessToken = try c.decodeIfPresent(String.self, forKey: .accessToken)
        refreshToken = try c.decodeIfPresent(String.self, forKey: .refreshToken)
        expiresIn = try c.decodeIfPresent(Int.self, forKey: .expiresIn)
        tokenType = try c.decodeIfPresent(String.self, forKey: .tokenType)
        error = try c.decodeIfPresent(String.self, forKey: .error)
        errorDescription = try c.decodeIfPresent(String.self, forKey: .errorDescription)
    }

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case expiresIn = "expires_in"
        case tokenType = "token_type"
        case error = "error"
        case errorDescription = "error_description"
    }
}

@MainActor
final class SpotifyService: ObservableObject {
    @Published private(set) var isLoggedIn = false
    @Published private(set) var needsReauthentication = false
    @Published private(set) var userProfile: SpotifyUserProfile?
    @Published var isSyncingPlaylists = false
    @Published var syncProgressMessage: String?

    private var accessToken: String?
    private var clientToken: String?
    private var refreshToken: String?
    private var tokenExpiry: Date?
    private var codeVerifier: String?
    private var pendingOAuthState: String?
    private var pendingRedirectURI: String?
    private var signOutEpoch: Int = 0

    private let tokenKey = "GlassMusic.spotify.accessToken"
    private let clientTokenKey = "GlassMusic.spotify.clientToken"
    private let refreshKey = "GlassMusic.spotify.refreshToken"
    private let expiryKey = "GlassMusic.spotify.tokenExpiry"

    init() {
        accessToken = KeychainStore.readOrMigrate(keychainKey: tokenKey, legacyDefaultsKey: tokenKey)
        clientToken = KeychainStore.readOrMigrate(keychainKey: clientTokenKey, legacyDefaultsKey: clientTokenKey)
        refreshToken = KeychainStore.readOrMigrate(keychainKey: refreshKey, legacyDefaultsKey: refreshKey)
        if let ts = UserDefaults.standard.object(forKey: expiryKey) as? Date {
            tokenExpiry = ts
        }
        let hasCookie = !(KeychainStore.read(forKey: LoginPlatform.spotify.keychainKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty
        let hasRefresh = !(refreshToken ?? "").isEmpty
        isLoggedIn = !(accessToken ?? "").isEmpty || hasRefresh || hasCookie
    }

    private func persistSecret(_ value: String?, forKey key: String) {
        if let value, !value.isEmpty {
            KeychainStore.save(value, forKey: key)
        } else {
            KeychainStore.delete(forKey: key)
        }
        UserDefaults.standard.removeObject(forKey: key)
    }

    // MARK: - PKCE auth

    /// Standard external-browser PKCE URL (`glassmusic://spotify-callback`).
    func authorizationURL() -> URL? {
        buildPKCEAuthorizationURL(redirectURI: SpotifyConfig.redirectURI)
    }

    /// Coda-style in-app WKWebView PKCE URL (`http://127.0.0.1:5588/login`), intercepted in-process without starting a local server.
    func inAppPKCEAuthorizationURL() -> URL? {
        buildPKCEAuthorizationURL(redirectURI: SpotifyConfig.loopbackRedirectURI)
    }

    private func buildPKCEAuthorizationURL(redirectURI: String) -> URL? {
        guard SpotifyConfig.isConfigured else { return nil }
        let verifier = Self.randomVerifier()
        let state = Self.randomState()
        codeVerifier = verifier
        pendingOAuthState = state
        pendingRedirectURI = redirectURI
        let challenge = Self.codeChallenge(for: verifier)
        var components = URLComponents(string: "https://accounts.spotify.com/authorize")
        components?.queryItems = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: SpotifyConfig.clientID),
            URLQueryItem(name: "scope", value: SpotifyConfig.scopes),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "show_dialog", value: "false"),
        ]
        return components?.url
    }

    /// Call from the App's onOpenURL when a `glassmusic://spotify-callback?code=...` URL arrives.
    func handleCallback(url: URL) async -> Bool {
        guard
            url.scheme == "glassmusic",
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
            let code = items.first(where: { $0.name == "code" })?.value,
            let verifier = codeVerifier
        else { return false }
        let returnedState = items.first(where: { $0.name == "state" })?.value
        if let expectedState = pendingOAuthState, !expectedState.isEmpty, returnedState != expectedState {
            await AppLogger.shared.log(.spotify, "PKCE callback rejected: OAuth state mismatch")
            return false
        }
        let redirect = pendingRedirectURI ?? SpotifyConfig.redirectURI
        return await exchangeCode(code, verifier: verifier, redirectURI: redirect)
    }

    /// Completes in-app WKWebView PKCE login after intercepting `http://127.0.0.1:5588/login?code=...`.
    /// Also persists any co-captured `sp_dc`/`sp_t` cookie so Pathfinder personalized feeds work immediately.
    func handleInAppPKCECallback(code: String, state: String?, capturedCookie: String? = nil) async -> Bool {
        if let expectedState = pendingOAuthState, !expectedState.isEmpty {
            guard let state, !state.isEmpty, state == expectedState else {
                await AppLogger.shared.log(.spotify, "In-app PKCE callback rejected: missing or mismatched OAuth state")
                return false
            }
        }
        guard let verifier = codeVerifier, !verifier.isEmpty else {
            await AppLogger.shared.log(.spotify, "In-app PKCE callback missing verifier")
            return false
        }
        let redirect = pendingRedirectURI ?? SpotifyConfig.loopbackRedirectURI
        let ok = await exchangeCode(code, verifier: verifier, redirectURI: redirect)
        if ok {
            if let rawCookie = capturedCookie?.trimmingCharacters(in: .whitespacesAndNewlines), !rawCookie.isEmpty {
                KeychainStore.save(rawCookie, forKey: LoginPlatform.spotify.keychainKey)
            }
            codeVerifier = nil
            pendingOAuthState = nil
            pendingRedirectURI = nil
            needsReauthentication = false
            await AppLogger.shared.log(.spotify, "In-app PKCE login succeeded (refreshToken=\(refreshToken != nil), cookie=\(!(capturedCookie ?? "").isEmpty))")
        }
        return ok
    }

    private func exchangeCode(_ code: String, verifier: String, redirectURI: String = SpotifyConfig.redirectURI) async -> Bool {
        guard let tokenURL = URL(string: "https://accounts.spotify.com/api/token") else { return false }
        var request = URLRequest(url: tokenURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let body: [String: String] = [
            "grant_type": "authorization_code",
            "code": code,
            "redirect_uri": redirectURI,
            "client_id": SpotifyConfig.clientID,
            "code_verifier": verifier,
        ]
        request.httpBody = Self.formEncoded(body)
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let token = try JSONDecoder().decode(SpotifyTokenResponse.self, from: data)
            guard let access = token.accessToken, !access.isEmpty else {
                let status = (response as? HTTPURLResponse)?.statusCode ?? -1
                await AppLogger.shared.log(.spotify, "PKCE token exchange failed HTTP \(status): \(token.error ?? "unknown") \(token.errorDescription ?? "")")
                return false
            }
            store(token: token)
            await fetchProfile()
            return true
        } catch {
            await AppLogger.shared.log(.spotify, "PKCE token exchange error: \(error.localizedDescription)")
            return false
        }
    }

    func signOut() {
        signOutEpoch &+= 1
        activeTokenRefreshTask?.cancel()
        activeTokenRefreshTask = nil
        accessToken = nil
        clientToken = nil
        refreshToken = nil
        tokenExpiry = nil
        codeVerifier = nil
        pendingOAuthState = nil
        pendingRedirectURI = nil
        userProfile = nil
        isLoggedIn = false
        needsReauthentication = false
        syncProgressMessage = nil
        persistSecret(nil, forKey: tokenKey)
        persistSecret(nil, forKey: clientTokenKey)
        persistSecret(nil, forKey: refreshKey)
        UserDefaults.standard.removeObject(forKey: expiryKey)
        SpotifyWebTokenBridge.shared.clearPersistentDataStore()
    }

    // MARK: - Token plumbing

    private func store(token: SpotifyTokenResponse) {
        accessToken = token.accessToken
        if let refresh = token.refreshToken, !refresh.isEmpty {
            refreshToken = refresh
        }
        if let seconds = token.expiresIn {
            tokenExpiry = Date().addingTimeInterval(TimeInterval(max(60, seconds - 60)))
        }
        persistSecret(accessToken, forKey: tokenKey)
        persistSecret(refreshToken, forKey: refreshKey)
        if let expiry = tokenExpiry { UserDefaults.standard.set(expiry, forKey: expiryKey) }
        isLoggedIn = accessToken != nil
        if isLoggedIn { needsReauthentication = false }
    }

    private func validAccessToken() async -> String? {
        if let token = accessToken, !token.isEmpty {
            if let expiry = tokenExpiry {
                if Date() < expiry { return token }
            } else {
                return token
            }
        }
        if await refreshTokenSingleFlight() {
            return accessToken
        }
        return nil
    }

    /// Applies a session captured directly from `WebLoginSheet` (real Bearer token + `sp_dc` cookie).
    func applyWebSession(accessToken capturedToken: String?, clientToken capturedClientToken: String? = nil, expiresAtMs: Int64?, spDcCookie: String) async -> Bool {
        let trimmedCookie = spDcCookie.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedCookie.isEmpty {
            KeychainStore.save(trimmedCookie, forKey: LoginPlatform.spotify.keychainKey)
        }
        if let ct = capturedClientToken, !ct.isEmpty {
            self.clientToken = ct
            persistSecret(ct, forKey: clientTokenKey)
        }
        if let token = capturedToken, !token.isEmpty {
            self.accessToken = token
            if let expMs = expiresAtMs, expMs > 0 {
                self.tokenExpiry = Date(timeIntervalSince1970: TimeInterval(expMs) / 1000.0 - 60)
            } else {
                self.tokenExpiry = Date().addingTimeInterval(3000)
            }
            persistSecret(self.accessToken, forKey: tokenKey)
            if let expiry = self.tokenExpiry {
                UserDefaults.standard.set(expiry, forKey: expiryKey)
            }
            self.isLoggedIn = true
            await fetchProfile()
            return true
        }
        if await refreshFromWebCookieIfAvailable() {
            await fetchProfile()
            return true
        }
        return false
    }

    /// Bridges WebLogin `sp_dc` cookie from Keychain into a Spotify Web Player Bearer token.
    /// Uses silent desktop WKWebView bridge when Spotify's direct endpoint enforces TOTP.
    @discardableResult
    func refreshFromWebCookieIfAvailable() async -> Bool {
        guard let rawCookie = KeychainStore.read(forKey: LoginPlatform.spotify.keychainKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !rawCookie.isEmpty else {
            return false
        }
        let cookieHeader = rawCookie.contains("sp_dc=") ? rawCookie : "sp_dc=\(rawCookie)"
        // Fast path: direct endpoint (succeeds when TOTP is not enforced)
        if let url = URL(string: "https://open.spotify.com/get_access_token?reason=transport&productType=web_player") {
            var req = URLRequest(url: url)
            req.timeoutInterval = 5
            req.setValue(BilibiliAudioResolver.desktopUA, forHTTPHeaderField: "User-Agent")
            req.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
            req.setValue("https://open.spotify.com/", forHTTPHeaderField: "Referer")
            if let (data, resp) = try? await URLSession.shared.data(for: req),
               let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
                struct WebTokenResp: Decodable {
                    var accessToken: String?
                    var accessTokenExpirationTimestampMs: Int64?
                    var isAnonymous: Bool?
                }
                if let decoded = try? JSONDecoder().decode(WebTokenResp.self, from: data),
                   let token = decoded.accessToken, !token.isEmpty, decoded.isAnonymous != true {
                    self.accessToken = token
                    if let expMs = decoded.accessTokenExpirationTimestampMs {
                        self.tokenExpiry = Date(timeIntervalSince1970: TimeInterval(expMs) / 1000.0 - 60)
                    } else {
                        self.tokenExpiry = Date().addingTimeInterval(3000)
                    }
                    persistSecret(self.accessToken, forKey: tokenKey)
                    if let expiry = self.tokenExpiry { UserDefaults.standard.set(expiry, forKey: expiryKey) }
                    self.isLoggedIn = true
                    return true
                }
            }
        }
        // Reliable path: silent desktop WKWebView loads open.spotify.com with full cookies so Spotify's own JS computes TOTP, Bearer token, and client-token.
        if let refreshed = await SpotifyWebTokenBridge.shared.refreshAccessToken(usingCookieHeader: cookieHeader) {
            self.accessToken = refreshed.token
            if let ct = refreshed.clientToken, !ct.isEmpty {
                self.clientToken = ct
                persistSecret(ct, forKey: clientTokenKey)
            }
            if let expMs = refreshed.expiresAtMs, expMs > 0 {
                self.tokenExpiry = Date(timeIntervalSince1970: TimeInterval(expMs) / 1000.0 - 60)
            } else {
                self.tokenExpiry = Date().addingTimeInterval(3000)
            }
            persistSecret(self.accessToken, forKey: tokenKey)
            if let expiry = self.tokenExpiry { UserDefaults.standard.set(expiry, forKey: expiryKey) }
            self.isLoggedIn = true
            return true
        }
        return false
    }

    private enum PKCERefreshOutcome {
        case refreshed
        case invalidGrant
        case transientFailure
        case noRefreshToken
    }

    private func refreshAccessTokenDetailed() async -> PKCERefreshOutcome {
        guard let refresh = refreshToken, !refresh.isEmpty else { return .noRefreshToken }
        guard let tokenURL = URL(string: "https://accounts.spotify.com/api/token") else { return .transientFailure }
        var request = URLRequest(url: tokenURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 12
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let body: [String: String] = [
            "grant_type": "refresh_token",
            "refresh_token": refresh,
            "client_id": SpotifyConfig.clientID,
        ]
        request.httpBody = Self.formEncoded(body)
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            let token = try? JSONDecoder().decode(SpotifyTokenResponse.self, from: data)
            if let token, let access = token.accessToken, !access.isEmpty {
                store(token: token)
                return .refreshed
            }
            let errCode = token?.error?.lowercased() ?? ""
            let rawText = String(data: data, encoding: .utf8)?.lowercased() ?? ""
            if errCode == "invalid_grant" || (status == 400 && rawText.contains("invalid_grant")) {
                await AppLogger.shared.log(.spotify, "PKCE refresh_token revoked (invalid_grant), clearing stale refresh token")
                refreshToken = nil
                persistSecret(nil, forKey: refreshKey)
                return .invalidGrant
            }
            await AppLogger.shared.log(.spotify, "PKCE refresh transient failure HTTP \(status): \(errCode)")
            return .transientFailure
        } catch {
            return .transientFailure
        }
    }

    private var isRefreshingWebToken = false
    private var activeTokenRefreshTask: Task<Bool, Never>?
    private var activeHomeFeedTask: Task<SpotifyNativeHomeFeed, Never>?
    private var activeHomeFeedIsForce = false
    private var activeLikedTracksTask: Task<[Track], Never>?
    private var activeLikedTracksIsForce = false
    private var activePlaylistsTask: Task<[SpotifyPlaylist], Never>?
    private var webAPIRateLimitedUntil: Date?
    private var webAPIConsecutive429Count: Int = 0
    private var lastWebAPIRequestAt: Date = .distantPast
    private var authRefreshCooldownUntil: Date = .distantPast
    private var lastHomeWebAPIExtrasAttemptAt: Date = .distantPast
    private var recentlyPlayedRateLimitedUntil: Date = .distantPast
    private var playlistTracksCache: [String: [Track]] = [:]

    private struct CachedHomeWebAPIShelves {
        let playlists: [SpotifyPlaylist]
        let liked: [Track]
        let recent: [Track]
        let topArtists: [SpotifyArtist]
        let topTracks: [Track]
        let savedAlbums: [SpotifyAlbum]
        let newReleases: [SpotifyAlbum]
        let fetchedAt: Date
    }

    private var cachedHomeShelves: CachedHomeWebAPIShelves?
    private var cachedPlaylists: [SpotifyPlaylist] = []
    private var cachedLikedTracks: [Track] = []

    private var isWebAPIRateLimited: Bool {
        if let until = webAPIRateLimitedUntil, Date() < until {
            return true
        }
        return false
    }

    /// Computes Web API HTTP 429 cooldown with exponential streak backoff even when Spotify returns
    /// a short `Retry-After` header (e.g. 20-50s), preventing repeated 429 hammers every 60s.
    nonisolated static func webAPIRateLimitBackoffSeconds(
        headerSeconds: TimeInterval?,
        consecutiveStreak: Int
    ) -> TimeInterval {
        let shift = min(max(0, consecutiveStreak), 4)
        let streakFloor = min(900.0, 60.0 * TimeInterval(1 << shift))
        if let headerSeconds, headerSeconds > 0 {
            return min(max(headerSeconds, streakFloor), 900.0)
        }
        return streakFloor
    }

    private func recordWebAPIRateLimit(response: HTTPURLResponse, path: String, isRetry: Bool = false) async {
        let now = Date()
        let alreadyCooling = isWebAPIRateLimited
        let headerSeconds = response.value(forHTTPHeaderField: "Retry-After")
            .flatMap { TimeInterval($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        let backoffSeconds = Self.webAPIRateLimitBackoffSeconds(
            headerSeconds: headerSeconds,
            consecutiveStreak: webAPIConsecutive429Count
        )
        let proposedUntil = now.addingTimeInterval(backoffSeconds)
        if !alreadyCooling {
            webAPIConsecutive429Count += 1
            webAPIRateLimitedUntil = proposedUntil
            let retryTag = isRetry ? " retry" : ""
            await AppLogger.shared.log(
                .spotify,
                "GET \(path)\(retryTag) returned HTTP 429 — cooling down Web API for \(Int(backoffSeconds))s (header=\(headerSeconds.map { "\(Int($0))s" } ?? "none"), streak=\(webAPIConsecutive429Count))"
            )
        } else if let currentUntil = webAPIRateLimitedUntil, proposedUntil > currentUntil.addingTimeInterval(10) {
            webAPIRateLimitedUntil = proposedUntil
        }
    }

    private func refreshTokenSingleFlight() async -> Bool {
        if let existing = activeTokenRefreshTask {
            return await existing.value
        }
        let epoch = signOutEpoch
        let task = Task<Bool, Never> { @MainActor in
            let pkceOutcome = await self.refreshAccessTokenDetailed()
            guard self.signOutEpoch == epoch, !Task.isCancelled else { return false }
            if pkceOutcome == .refreshed {
                self.needsReauthentication = false
                return true
            }
            var refreshed = false
            if !self.isRefreshingWebToken {
                self.isRefreshingWebToken = true
                refreshed = await self.refreshFromWebCookieIfAvailable()
                self.isRefreshingWebToken = false
            }
            guard self.signOutEpoch == epoch, !Task.isCancelled else { return false }
            if refreshed {
                self.needsReauthentication = false
            } else if pkceOutcome == .invalidGrant {
                // Only flag re-authentication when Spotify explicitly revoked the refresh token and web cookie fallback also failed.
                self.needsReauthentication = true
            }
            return refreshed
        }
        activeTokenRefreshTask = task
        let result = await task.value
        if activeTokenRefreshTask == task {
            activeTokenRefreshTask = nil
        }
        return result
    }

    private func authorizedGET<T: Decodable>(_ path: String, isolateRateLimit: Bool = false) async throws -> T {
        if !isolateRateLimit && isWebAPIRateLimited {
            throw URLError(.resourceUnavailable)
        }
        if Date() < authRefreshCooldownUntil {
            throw URLError(.userAuthenticationRequired)
        }
        // Space out Web API calls slightly to avoid tripping Spotify's burst 429 limiter on WebPlayer tokens.
        let minInterval: TimeInterval = 0.35
        let sinceLast = Date().timeIntervalSince(lastWebAPIRequestAt)
        if sinceLast < minInterval {
            let delayNs = UInt64((minInterval - sinceLast) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: delayNs)
            if !isolateRateLimit && isWebAPIRateLimited {
                throw URLError(.resourceUnavailable)
            }
        }
        lastWebAPIRequestAt = Date()
        guard let token = await validAccessToken() else {
            await AppLogger.shared.log(.spotify, "GET \(path) skipped: no valid access token")
            throw URLError(.userAuthenticationRequired)
        }
        guard let url = URL(string: "https://api.spotify.com/v1\(path)") else {
            throw URLError(.badURL)
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("zh-CN,zh-Hans;q=0.9,zh-TW;q=0.8", forHTTPHeaderField: "Accept-Language")
        if let ct = clientToken, !ct.isEmpty {
            request.setValue("WebPlayer", forHTTPHeaderField: "app-platform")
            request.setValue("https://open.spotify.com", forHTTPHeaderField: "Origin")
            request.setValue("https://open.spotify.com/", forHTTPHeaderField: "Referer")
            request.setValue(BilibiliAudioResolver.desktopUA, forHTTPHeaderField: "User-Agent")
            request.setValue(ct, forHTTPHeaderField: "client-token")
        } else if (refreshToken ?? "").isEmpty {
            request.setValue("WebPlayer", forHTTPHeaderField: "app-platform")
            request.setValue("https://open.spotify.com", forHTTPHeaderField: "Origin")
            request.setValue("https://open.spotify.com/", forHTTPHeaderField: "Referer")
            request.setValue(BilibiliAudioResolver.desktopUA, forHTTPHeaderField: "User-Agent")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode == 429 {
            if !isolateRateLimit {
                await recordWebAPIRateLimit(response: http, path: path)
            }
            throw URLError(.resourceUnavailable)
        }
        if let http = response as? HTTPURLResponse, http.statusCode == 401 || http.statusCode == 403 {
            let hadInFlightRefresh = activeTokenRefreshTask != nil
            if !hadInFlightRefresh {
                await AppLogger.shared.log(.spotify, "GET \(path) returned \(http.statusCode), refreshing token (single-flight)")
            }
            let refreshed = await refreshTokenSingleFlight()
            guard refreshed, let retryToken = accessToken else {
                // Short-circuit subsequent /me/* calls for 45s so a failed token refresh never stalls Home for 200s.
                authRefreshCooldownUntil = Date().addingTimeInterval(45)
                throw URLError(.userAuthenticationRequired)
            }
            authRefreshCooldownUntil = .distantPast
            if !isolateRateLimit && isWebAPIRateLimited {
                throw URLError(.resourceUnavailable)
            }
            request.setValue("Bearer \(retryToken)", forHTTPHeaderField: "Authorization")
            if let ct = clientToken, !ct.isEmpty {
                request.setValue(ct, forHTTPHeaderField: "client-token")
            }
            let (retryData, retryResp) = try await URLSession.shared.data(for: request)
            if let retryHTTP = retryResp as? HTTPURLResponse, retryHTTP.statusCode == 429 {
                if !isolateRateLimit {
                    await recordWebAPIRateLimit(response: retryHTTP, path: path, isRetry: true)
                }
                throw URLError(.resourceUnavailable)
            }
            if let retryHTTP = retryResp as? HTTPURLResponse, !(200..<300).contains(retryHTTP.statusCode) {
                await AppLogger.shared.log(.spotify, "GET \(path) retry failed HTTP \(retryHTTP.statusCode)")
                throw URLError(.badServerResponse)
            }
            if !isolateRateLimit {
                webAPIConsecutive429Count = 0
            }
            return try JSONDecoder().decode(T.self, from: retryData)
        }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            await AppLogger.shared.log(.spotify, "GET \(path) failed HTTP \(http.statusCode)")
            throw URLError(.badServerResponse)
        }
        if !isolateRateLimit {
            webAPIConsecutive429Count = 0
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    // MARK: - Spotube-Style Direct Pathfinder v2 Query Engine (Immune to Web API 429)

    private func storedCookieHeader() -> String? {
        guard let raw = KeychainStore.read(forKey: LoginPlatform.spotify.keychainKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        return raw.contains("=") ? raw : "sp_dc=\(raw)"
    }

    /// Executes a direct Spotube-style Pathfinder v2 persisted GraphQL query (`api-partner.spotify.com/pathfinder/v2/query`)
    /// with automatic single-flight 401/403 token refresh and captured-hash -> built-in-hash fallback.
    private func pathfinderQuery(
        operationName: String,
        variables: [String: Any],
        defaultHash: String,
        timeoutSeconds: TimeInterval = 12.0
    ) async -> [String: Any]? {
        guard let token = await validAccessToken(), !token.isEmpty else {
            return nil
        }
        let cookieHeader = storedCookieHeader()
        let hashes = SpotifyPathfinder.candidateHashes(for: operationName, defaultHash: defaultHash)
        var currentToken = token
        var didRefreshToken = false

        for hash in hashes {
            guard let bodyData = SpotifyPathfinder.buildQueryBody(
                operationName: operationName,
                variables: variables,
                sha256Hash: hash
            ) else {
                continue
            }
            var attempt = 0
            while attempt < 2 {
                attempt += 1
                let result = await SpotifyPathfinder.postQueryBody(
                    bodyData,
                    accessToken: currentToken,
                    clientToken: clientToken,
                    cookieHeader: cookieHeader,
                    timeoutSeconds: timeoutSeconds
                )
                if result.statusCode == 401 || result.statusCode == 403 {
                    guard !didRefreshToken else { return nil }
                    didRefreshToken = true
                    await AppLogger.shared.log(.spotify, "Pathfinder \(operationName) HTTP \(result.statusCode), refreshing token (single-flight)")
                    let refreshed = await refreshTokenSingleFlight()
                    guard refreshed, let freshToken = accessToken, !freshToken.isEmpty else { return nil }
                    currentToken = freshToken
                    continue
                }
                if let data = result.data,
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    if SpotifyPathfinder.isPersistedQueryNotFound(json) {
                        SpotifyPathfinder.clearCapturedHash(for: operationName)
                        break // try next hash
                    }
                    if let dataObj = json["data"] as? [String: Any], !dataObj.isEmpty {
                        return json
                    }
                }
                break
            }
        }
        return nil
    }

    // MARK: - API

    func fetchProfile() async {
        if !isWebAPIRateLimited {
            do {
                let profile: SpotifyUserProfile = try await authorizedGET("/me")
                userProfile = profile
                return
            } catch {
                // Fall through to Pathfinder profileAttributes without clearing existing userProfile
            }
        }
        if let root = await pathfinderQuery(
            operationName: "profileAttributes",
            variables: [:],
            defaultHash: SpotifyPathfinder.Hashes.profileAttributes
        ),
           let profile = SpotifyPathfinder.parseProfileJSON(root) {
            userProfile = profile
        }
    }

    func fetchPlaylists(forceRefresh: Bool = false) async -> [SpotifyPlaylist] {
        if !forceRefresh, let existing = activePlaylistsTask {
            return await existing.value
        }
        let task = Task<[SpotifyPlaylist], Never> { @MainActor in
            await self.performFetchPlaylists(forceRefresh: forceRefresh)
        }
        activePlaylistsTask = task
        let items = await task.value
        if activePlaylistsTask == task {
            activePlaylistsTask = nil
        }
        return items
    }

    private func performFetchPlaylists(forceRefresh: Bool) async -> [SpotifyPlaylist] {
        // Tier 1 (Spotube-style): Direct Pathfinder v2 `libraryV3` (immune to Web API 429)
        var pfPlaylists: [SpotifyPlaylist] = []
        var seenIDs = Set<String>()
        var offset = 0
        let pageSize = 50
        while offset < 250 {
            let variables: [String: Any] = [
                "filters": ["Playlists"],
                "order": NSNull(),
                "textFilter": "",
                "features": [String](),
                "limit": pageSize,
                "offset": offset,
                "flatten": true,
                "expandedFolders": [String](),
                "folderUri": NSNull(),
                "includeFoldersWhenFlattening": true,
            ]
            guard let root = await pathfinderQuery(
                operationName: "libraryV3",
                variables: variables,
                defaultHash: SpotifyPathfinder.Hashes.libraryV3
            ) else {
                break
            }
            let parsed = SpotifyPathfinder.parseLibraryPlaylistsJSON(root)
            for pl in parsed.playlists where seenIDs.insert(pl.id).inserted {
                pfPlaylists.append(pl)
            }
            if parsed.rawItemCount < pageSize { break }
            if let total = parsed.totalCount, offset + pageSize >= total { break }
            offset += pageSize
        }
        if !pfPlaylists.isEmpty {
            cachedPlaylists = pfPlaylists
            await AppLogger.shared.log(.spotify, "Pathfinder libraryV3 loaded \(pfPlaylists.count) playlists")
            return pfPlaylists
        }

        // Tier 2: Web API fallback only when not rate-limited
        if !isWebAPIRateLimited {
            do {
                let page: SpotifyPaging<SpotifyPlaylist> = try await authorizedGET("/me/playlists?limit=50")
                let items = page.items ?? []
                if !items.isEmpty {
                    cachedPlaylists = items
                    return items
                }
            } catch {
                // Fall through to cache
            }
        }
        return forceRefresh ? cachedPlaylists : cachedPlaylists
    }

    /// Spotify's own generated recommendation playlists (the algorithm the
    /// user actually wants). /recommendations is deprecated for new apps.
    func fetchMadeForYou() async -> [SpotifyPlaylist] {
        let all = await fetchPlaylists()
        let names = ["Discover Weekly", "Daily Mix", "Release Radar", "Your Daily Mix"]
        return all.filter { playlist in
            names.contains { playlist.name.localizedCaseInsensitiveContains($0) }
        }
    }

    /// Detects a shared placeholder/playlist cover URL inside a track list (even when only part of the tracks duplicate it).
    nonisolated static func detectPlaceholderArtworkURL(in tracks: [Track], playlistArtworkURL: URL? = nil) -> String? {
        guard tracks.count >= 2 else { return nil }
        var counts: [String: Int] = [:]
        for t in tracks {
            guard let urlStr = t.artworkURL?.absoluteString, !urlStr.isEmpty else { continue }
            counts[urlStr, default: 0] += 1
        }
        if let plURL = playlistArtworkURL?.absoluteString, !plURL.isEmpty, (counts[plURL] ?? 0) >= 2 {
            return plURL
        }
        if counts.count == 1, let only = counts.keys.first {
            return only
        }
        if tracks.count >= 5, let (mostCommon, freq) = counts.max(by: { $0.value < $1.value }) {
            let ratio = Double(freq) / Double(tracks.count)
            if freq >= 3 && ratio >= 0.30 {
                return mostCommon
            }
        }
        return nil
    }

    /// Fast non-blocking playlist fetch: returns immediately from cache or Embed/Pathfinder with any duplicated
    /// playlist placeholder cover blanked out so tracks never render rows of copied playlist artwork.
    func fetchPlaylistTracksFast(_ playlistID: String, playlistArtworkURL: URL? = nil, force: Bool = false) async -> [Track] {
        let cleanID = playlistID
            .replacingOccurrences(of: "spotify:playlist:", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanID.isEmpty else { return [] }

        if !force, let cached = playlistTracksCache[cleanID], !cached.isEmpty {
            return cached
        }

        // Tier 1 (Spotube-style): Direct Pathfinder v2 `fetchPlaylist` (works for private playlists, Daily Mix, and 429 sessions)
        var pfTracks: [Track] = []
        var pfSeen = Set<String>()
        var pfOffset = 0
        let pfLimit = 100
        while pfOffset < 300 {
            let vars: [String: Any] = [
                "uri": "spotify:playlist:\(cleanID)",
                "offset": pfOffset,
                "limit": pfLimit,
                "enableWatchFeedEntrypoint": true,
            ]
            guard let root = await pathfinderQuery(
                operationName: "fetchPlaylist",
                variables: vars,
                defaultHash: SpotifyPathfinder.Hashes.fetchPlaylist
            ) else {
                break
            }
            let parsed = SpotifyPathfinder.parsePlaylistTracksJSON(root)
            for t in parsed.tracks where pfSeen.insert(t.id).inserted {
                pfTracks.append(t)
            }
            if parsed.rawItemCount < pfLimit { break }
            if let total = parsed.totalCount, pfOffset + pfLimit >= total { break }
            pfOffset += pfLimit
        }
        if !pfTracks.isEmpty {
            if let placeholder = Self.detectPlaceholderArtworkURL(in: pfTracks, playlistArtworkURL: playlistArtworkURL) {
                for idx in pfTracks.indices where pfTracks[idx].artworkURL?.absoluteString == placeholder {
                    pfTracks[idx].artworkURL = nil
                }
            }
            playlistTracksCache[cleanID] = pfTracks
            await AppLogger.shared.log(.metadata, "Spotify Direct Pathfinder loaded \(pfTracks.count) tracks for playlist \(cleanID)")
            return pfTracks
        }

        // Skip Web API for algorithmic Spotify playlists (37i9dQZF1...) or when Web API is cooling down from HTTP 429.
        let skipWebAPI = cleanID.hasPrefix("37i9dQZF1") || isWebAPIRateLimited
        if !skipWebAPI {
            do {
                let page: SpotifyPaging<SpotifyPlaylistTrackItem> = try await authorizedGET("/playlists/\(cleanID)/tracks?limit=100")
                let tracks = (page.items ?? []).compactMap { $0.track?.asTrack() }
                if !tracks.isEmpty {
                    playlistTracksCache[cleanID] = tracks
                    return tracks
                }
            } catch {
                await AppLogger.shared.log(.metadata, "Spotify Web API playlist \(cleanID) failed/empty, falling back to Embed/Pathfinder")
            }
        }

        let rawCookie = KeychainStore.read(forKey: LoginPlatform.spotify.keychainKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let cookieHeader: String? = (rawCookie?.isEmpty == false)
            ? (rawCookie!.contains("sp_dc=") ? rawCookie! : "sp_dc=\(rawCookie!)")
            : nil

        // Tier 2: Spotify Embed JSON (fast HTTP GET; handles algorithmic 37i9dQZF1... playlists)
        var embedTracks = await Self.fetchEmbedPlaylistTracks(playlistID: cleanID, cookieHeader: cookieHeader)
        if !embedTracks.isEmpty {
            if let placeholder = Self.detectPlaceholderArtworkURL(in: embedTracks, playlistArtworkURL: playlistArtworkURL) {
                for idx in embedTracks.indices where embedTracks[idx].artworkURL?.absoluteString == placeholder {
                    embedTracks[idx].artworkURL = nil
                }
            }
            playlistTracksCache[cleanID] = embedTracks
            await AppLogger.shared.log(.metadata, "Spotify Embed loaded \(embedTracks.count) tracks for playlist \(cleanID)")
            return embedTracks
        }

        // Tier 3: Pathfinder WKWebView interceptor (personalized Daily Mix / Discover Weekly)
        var pathfinderTracks = await SpotifyWebTokenBridge.shared.fetchPlaylistTracks(
            playlistID: cleanID,
            usingCookieHeader: cookieHeader,
            timeoutSeconds: 14.0
        )
        if !pathfinderTracks.isEmpty {
            if let placeholder = Self.detectPlaceholderArtworkURL(in: pathfinderTracks, playlistArtworkURL: playlistArtworkURL) {
                for idx in pathfinderTracks.indices where pathfinderTracks[idx].artworkURL?.absoluteString == placeholder {
                    pathfinderTracks[idx].artworkURL = nil
                }
            }
            playlistTracksCache[cleanID] = pathfinderTracks
            await AppLogger.shared.log(.metadata, "Spotify Pathfinder loaded \(pathfinderTracks.count) tracks for playlist \(cleanID)")
            return pathfinderTracks
        }
        return pathfinderTracks
    }

    /// Streams per-track artwork backfill in batches (no 40-track cap) and writes back to the in-memory playlist cache.
    func enrichPlaylistTrackArtworksStreaming(
        playlistID: String,
        tracks: [Track],
        playlistArtworkURL: URL? = nil,
        onBatchUpdated: @MainActor @escaping ([Track]) -> Void
    ) async -> [Track] {
        guard !tracks.isEmpty else { return tracks }
        var updated = tracks
        if let placeholder = Self.detectPlaceholderArtworkURL(in: updated, playlistArtworkURL: playlistArtworkURL) {
            for idx in updated.indices where updated[idx].artworkURL?.absoluteString == placeholder {
                updated[idx].artworkURL = nil
            }
        }
        let cleanID = playlistID
            .replacingOccurrences(of: "spotify:playlist:", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // Pass 1: Fast batch Web API `/tracks?ids=...` when not rate-limited
        let spotifyIDs: [String] = updated.compactMap { track in
            guard track.artworkURL == nil, track.id.hasPrefix("sp:") else { return nil }
            let raw = String(track.id.dropFirst(3))
            guard raw.count >= 15, !raw.hasPrefix("embed_") else { return nil }
            return raw
        }

        if !spotifyIDs.isEmpty, !isWebAPIRateLimited, await validAccessToken() != nil {
            var artBySpotifyID: [String: (url: URL, album: String?)] = [:]
            var offset = 0
            while offset < spotifyIDs.count && !isWebAPIRateLimited {
                let end = min(offset + 50, spotifyIDs.count)
                let chunk = Array(spotifyIDs[offset..<end])
                offset = end
                let idsParam = chunk.joined(separator: ",")
                if let resp: SpotifyTracksBatchResponse = try? await authorizedGET("/tracks?ids=\(idsParam)") {
                    for item in resp.tracks ?? [] {
                        guard let st = item, !st.id.isEmpty, let art = st.artworkURL else { continue }
                        artBySpotifyID[st.id] = (art, st.album?.name)
                    }
                }
            }
            if !artBySpotifyID.isEmpty {
                for idx in updated.indices where updated[idx].id.hasPrefix("sp:") {
                    let spID = String(updated[idx].id.dropFirst(3))
                    if let hit = artBySpotifyID[spID] {
                        updated[idx].artworkURL = hit.url
                        if let albumName = hit.album, !albumName.isEmpty {
                            updated[idx].album = albumName
                        }
                    }
                }
                if !cleanID.isEmpty { playlistTracksCache[cleanID] = updated }
                await onBatchUpdated(updated)
            }
        }

        // Pass 2: Full oEmbed backfill (no 40-track cap), 8 concurrent workers streaming updates every 6 hits
        let stillNeedingIndices: [Int] = updated.indices.filter { idx in
            guard updated[idx].id.hasPrefix("sp:"), updated[idx].artworkURL == nil else { return false }
            let raw = String(updated[idx].id.dropFirst(3))
            return raw.count >= 15 && !raw.hasPrefix("embed_")
        }

        if !stillNeedingIndices.isEmpty {
            await withTaskGroup(of: (Int, URL?).self) { group in
                var nextPos = 0
                let maxConcurrent = 8
                var pendingUpdates = 0

                while nextPos < min(maxConcurrent, stillNeedingIndices.count) {
                    let rowIdx = stillNeedingIndices[nextPos]
                    let spID = String(updated[rowIdx].id.dropFirst(3))
                    group.addTask {
                        let url = await Self.fetchOEmbedTrackArtwork(spotifyTrackID: spID)
                        return (rowIdx, url)
                    }
                    nextPos += 1
                }

                for await (rowIdx, url) in group {
                    if let url {
                        updated[rowIdx].artworkURL = url
                        pendingUpdates += 1
                        if pendingUpdates >= 6 {
                            pendingUpdates = 0
                            if !cleanID.isEmpty { playlistTracksCache[cleanID] = updated }
                            await onBatchUpdated(updated)
                        }
                    }
                    if nextPos < stillNeedingIndices.count && !Task.isCancelled {
                        let nextIdx = stillNeedingIndices[nextPos]
                        let spID = String(updated[nextIdx].id.dropFirst(3))
                        group.addTask {
                            let url = await Self.fetchOEmbedTrackArtwork(spotifyTrackID: spID)
                            return (nextIdx, url)
                        }
                        nextPos += 1
                    }
                }
            }
            if !cleanID.isEmpty { playlistTracksCache[cleanID] = updated }
            await onBatchUpdated(updated)
        }
        return updated
    }

    /// Fetches playlist tracks using a 3-tier resilient cascade (kept for background batch sync compatibility).
    func fetchPlaylistTracks(_ playlistID: String) async -> [Track] {
        let fast = await fetchPlaylistTracksFast(playlistID)
        guard !fast.isEmpty else { return [] }
        return await enrichPlaylistTrackArtworks(fast)
    }

    /// Backfills per-track album artwork when Spotify Embed returns all tracks with the same playlist cover.
    /// Pass 1: Batch Web API `GET /v1/tracks?ids=...` (up to 50 IDs per request, ~200ms).
    /// Pass 2: Public Spotify oEmbed (`open.spotify.com/oembed`) for any remaining tracks without unique artwork.
    func enrichPlaylistTrackArtworks(_ tracks: [Track]) async -> [Track] {
        guard !tracks.isEmpty else { return tracks }
        let uniqueArts = Set(tracks.compactMap { $0.artworkURL?.absoluteString })
        let hasSharedPlaceholder = tracks.count >= 2 && uniqueArts.count <= 1
        let sharedPlaceholderURL = hasSharedPlaceholder ? uniqueArts.first : nil
        let needsAny = hasSharedPlaceholder || tracks.contains { $0.artworkURL == nil }
        guard needsAny else { return tracks }

        var updated = tracks
        var artBySpotifyID: [String: (url: URL, album: String?)] = [:]

        // Extract valid Spotify track IDs
        let spotifyIDs: [String] = updated.compactMap { track in
            guard track.id.hasPrefix("sp:") else { return nil }
            let raw = String(track.id.dropFirst(3))
            guard raw.count >= 15, !raw.hasPrefix("embed_") else { return nil }
            return raw
        }

        // Pass 1: Fast batch Web API `/tracks?ids=...` (50 tracks per HTTP request)
        if !spotifyIDs.isEmpty, await validAccessToken() != nil {
            var offset = 0
            while offset < spotifyIDs.count {
                let end = min(offset + 50, spotifyIDs.count)
                let chunk = Array(spotifyIDs[offset..<end])
                offset = end
                let idsParam = chunk.joined(separator: ",")
                if let resp: SpotifyTracksBatchResponse = try? await authorizedGET("/tracks?ids=\(idsParam)") {
                    for item in resp.tracks ?? [] {
                        guard let st = item, !st.id.isEmpty, let art = st.artworkURL else { continue }
                        artBySpotifyID[st.id] = (art, st.album?.name)
                    }
                }
            }
        }

        // Apply Pass 1 results
        for idx in updated.indices {
            guard updated[idx].id.hasPrefix("sp:") else { continue }
            let spID = String(updated[idx].id.dropFirst(3))
            if let hit = artBySpotifyID[spID] {
                updated[idx].artworkURL = hit.url
                if let albumName = hit.album, !albumName.isEmpty {
                    updated[idx].album = albumName
                }
            }
        }

        // Pass 2: Public Spotify oEmbed fallback for tracks still stuck on the shared playlist cover or nil
        let stillNeedingIndices: [Int] = updated.indices.filter { idx in
            guard updated[idx].id.hasPrefix("sp:") else { return false }
            let raw = String(updated[idx].id.dropFirst(3))
            guard raw.count >= 15, !raw.hasPrefix("embed_") else { return false }
            let cur = updated[idx].artworkURL?.absoluteString
            return cur == nil || (sharedPlaceholderURL != nil && cur == sharedPlaceholderURL)
        }

        if !stillNeedingIndices.isEmpty {
            let capped = Array(stillNeedingIndices.prefix(40))
            let oembedResults: [(Int, URL)] = await withTaskGroup(of: (Int, URL?).self) { group in
                var results: [(Int, URL)] = []
                var nextPos = 0
                let maxConcurrent = 6

                while nextPos < min(maxConcurrent, capped.count) {
                    let rowIdx = capped[nextPos]
                    let spID = String(updated[rowIdx].id.dropFirst(3))
                    group.addTask {
                        let url = await Self.fetchOEmbedTrackArtwork(spotifyTrackID: spID)
                        return (rowIdx, url)
                    }
                    nextPos += 1
                }

                for await (rowIdx, url) in group {
                    if let url {
                        results.append((rowIdx, url))
                    }
                    if nextPos < capped.count {
                        let nextRowIdx = capped[nextPos]
                        let spID = String(updated[nextRowIdx].id.dropFirst(3))
                        nextPos += 1
                        group.addTask {
                            let u = await Self.fetchOEmbedTrackArtwork(spotifyTrackID: spID)
                            return (nextRowIdx, u)
                        }
                    }
                }
                return results
            }

            for (rowIdx, url) in oembedResults {
                updated[rowIdx].artworkURL = url
            }
        }

        return updated
    }

    /// Zero-auth public Spotify oEmbed endpoint returning the official per-track album cover thumbnail.
    nonisolated static func fetchOEmbedTrackArtwork(spotifyTrackID: String) async -> URL? {
        guard !spotifyTrackID.isEmpty,
              let url = URL(string: "https://open.spotify.com/oembed?url=https://open.spotify.com/track/\(spotifyTrackID)") else {
            return nil
        }
        var req = URLRequest(url: url, timeoutInterval: 6)
        req.setValue(BilibiliAudioResolver.desktopUA, forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                return nil
            }
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let thumb = json["thumbnail_url"] as? String,
                  !thumb.isEmpty else {
                return nil
            }
            return URL(string: thumb)
        } catch {
            return nil
        }
    }

    /// Fetches tracks from `https://open.spotify.com/embed/playlist/{id}` via `__NEXT_DATA__` JSON.
    nonisolated static func fetchEmbedPlaylistTracks(playlistID: String, cookieHeader: String? = nil) async -> [Track] {
        let cleanID = playlistID
            .replacingOccurrences(of: "spotify:playlist:", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanID.isEmpty,
              let url = URL(string: "https://open.spotify.com/embed/playlist/\(cleanID)") else {
            return []
        }
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.setValue(BilibiliAudioResolver.desktopUA, forHTTPHeaderField: "User-Agent")
        req.setValue("zh-CN,zh;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")
        if let cookieHeader, !cookieHeader.isEmpty {
            req.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        }
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                return []
            }
            guard let html = String(data: data, encoding: .utf8) else { return [] }
            return parseEmbedPlaylistTracks(from: html)
        } catch {
            return []
        }
    }

    /// Pure deterministic parser for Spotify Embed `__NEXT_DATA__` JSON track lists.
    nonisolated static func parseEmbedPlaylistTracks(from html: String) -> [Track] {
        guard let markerRange = html.range(of: #"<script id="__NEXT_DATA__" type="application/json">"#) else {
            return []
        }
        let afterMarker = html[markerRange.upperBound...]
        guard let endRange = afterMarker.range(of: "</script>") else {
            return []
        }
        let jsonString = String(afterMarker[..<endRange.lowerBound])
        guard let jsonData = jsonString.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
              let props = root["props"] as? [String: Any],
              let pageProps = props["pageProps"] as? [String: Any],
              let state = pageProps["state"] as? [String: Any],
              let data = state["data"] as? [String: Any],
              let entity = data["entity"] as? [String: Any] else {
            return []
        }

        // Playlist cover art fallback when individual embed items omit artwork
        let coverSources = (entity["visualIdentity"] as? [String: Any])?["image"] as? [[String: Any]]
            ?? ((entity["coverArt"] as? [String: Any])?["sources"] as? [[String: Any]])
        let fallbackArtURL = (coverSources?.first?["url"] as? String).flatMap(URL.init(string:))

        guard let trackList = entity["trackList"] as? [[String: Any]] else { return [] }
        let entityType = (entity["type"] as? String)?.lowercased() ?? ""
        let resolvedEntityAlbum = entityType == "album" ? ((entity["name"] as? String) ?? "") : ""
        var result: [Track] = []
        var seen = Set<String>()
        for (idx, item) in trackList.enumerated() {
            let title = (item["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { continue }
            let subtitle = (item["subtitle"] as? String ?? "")
                .replacingOccurrences(of: "\u{00A0}", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let uri = item["uri"] as? String ?? ""
            let spID = uri.split(separator: ":").last.map(String.init) ?? "embed_\(idx)_\(title.hashValue)"
            let trackID = "sp:\(spID)"
            guard seen.insert(trackID).inserted else { continue }
            let durationMs = item["duration"] as? Double ?? (item["duration"] as? Int).map(Double.init)
            result.append(Track(
                id: trackID,
                title: title,
                artist: subtitle.isEmpty ? "未知艺人" : subtitle,
                album: resolvedEntityAlbum,
                duration: durationMs.map { $0 / 1000.0 },
                artworkURL: fallbackArtURL
            ))
        }
        return result
    }

    func fetchLikedTracks(forceRefresh: Bool = false) async -> [Track] {
        if let existing = activeLikedTracksTask, (!forceRefresh || activeLikedTracksIsForce) {
            return await existing.value
        }
        let task = Task<[Track], Never> { @MainActor in
            await self.performFetchLikedTracks(forceRefresh: forceRefresh)
        }
        activeLikedTracksTask = task
        activeLikedTracksIsForce = forceRefresh
        let tracks = await task.value
        if activeLikedTracksTask == task {
            activeLikedTracksTask = nil
            activeLikedTracksIsForce = false
        }
        return tracks
    }

    private func performFetchLikedTracks(forceRefresh: Bool) async -> [Track] {
        if !forceRefresh, !cachedLikedTracks.isEmpty {
            return cachedLikedTracks
        }

        // Tier 1 (Spotube-style): Direct Pathfinder v2 `fetchLibraryTracks` (paginated, immune to Web API 429)
        var pfTracks: [Track] = []
        var pfSeen = Set<String>()
        var pfOffset = 0
        let pfLimit = 50
        while pfOffset < 2000 {
            let vars: [String: Any] = [
                "offset": pfOffset,
                "limit": pfLimit,
            ]
            guard let root = await pathfinderQuery(
                operationName: "fetchLibraryTracks",
                variables: vars,
                defaultHash: SpotifyPathfinder.Hashes.fetchLibraryTracks
            ) else {
                break
            }
            let parsed = SpotifyPathfinder.parseLibraryTracksJSON(root)
            for t in parsed.tracks where pfSeen.insert(t.id).inserted {
                pfTracks.append(t)
            }
            if parsed.rawItemCount < pfLimit { break }
            if let total = parsed.totalCount, pfOffset + pfLimit >= total { break }
            pfOffset += pfLimit
        }
        if !pfTracks.isEmpty {
            cachedLikedTracks = pfTracks
            await AppLogger.shared.log(.spotify, "Pathfinder fetchLibraryTracks loaded \(pfTracks.count) liked tracks")
            return pfTracks
        }

        // Tier 2: Web API `/me/tracks` fallback only when not rate-limited
        if !isWebAPIRateLimited {
            var all: [Track] = []
            var offset = 0
            while offset < 3000 {
                if isWebAPIRateLimited { break }
                let page: SpotifyPaging<SpotifyPlaylistTrackItem>? = try? await authorizedGET("/me/tracks?limit=50&offset=\(offset)")
                guard let page else { break }
                let items = page.items ?? []
                all.append(contentsOf: items.compactMap { $0.track?.asTrack() })
                if items.count < 50 { break }
                offset += 50
            }
            if !all.isEmpty {
                cachedLikedTracks = all
                return all
            }
        }

        // Tier 3: Silent WKWebView fallback only if Direct Pathfinder & Web API both returned empty
        if let cookieHeader = storedCookieHeader() {
            let bridged = await SpotifyWebTokenBridge.shared.fetchLikedTracks(
                usingCookieHeader: cookieHeader,
                timeoutSeconds: 10.0,
                forceRefresh: forceRefresh
            )
            if !bridged.isEmpty {
                cachedLikedTracks = bridged
                await AppLogger.shared.log(.spotify, "Spotify WKWebView Pathfinder loaded \(bridged.count) liked tracks")
                return bridged
            }
        }
        return cachedLikedTracks
    }

    func fetchRecentlyPlayed() async -> [Track] {
        // `/me/player/recently-played` is frequently 429-throttled on WebPlayer tokens.
        // Isolate its cooldown locally (30m) so it never poisons the global Web API limiter.
        guard Date() >= recentlyPlayedRateLimitedUntil else { return [] }
        do {
            let resp: SpotifyRecentlyPlayedResponse = try await authorizedGET(
                "/me/player/recently-played?limit=20",
                isolateRateLimit: true
            )
            var seen = Set<String>()
            var result: [Track] = []
            for item in (resp.items ?? []) {
                if let track = item.track?.asTrack(), seen.insert(track.id).inserted {
                    result.append(track)
                }
            }
            return result
        } catch let err as URLError where err.code == .resourceUnavailable {
            recentlyPlayedRateLimitedUntil = Date().addingTimeInterval(1800)
            await AppLogger.shared.log(.spotify, "GET /me/player/recently-played isolated 429 — local cooldown 30m (global Web API unaffected)")
            return []
        } catch {
            return []
        }
    }

    func fetchTopArtists() async -> [SpotifyArtist] {
        do {
            let page: SpotifyPaging<SpotifyArtist> = try await authorizedGET("/me/top/artists?time_range=short_term&limit=12")
            return page.items ?? []
        } catch {
            return []
        }
    }

    func fetchTopTracks() async -> [Track] {
        do {
            let page: SpotifyPaging<SpotifyTrack> = try await authorizedGET("/me/top/tracks?time_range=short_term&limit=20")
            return (page.items ?? []).map { $0.asTrack() }
        } catch {
            return []
        }
    }

    func fetchSavedAlbums() async -> [SpotifyAlbum] {
        let variables: [String: Any] = [
            "filters": ["Albums"],
            "order": NSNull(),
            "textFilter": "",
            "features": [String](),
            "limit": 24,
            "offset": 0,
            "flatten": true,
            "expandedFolders": [String](),
            "folderUri": NSNull(),
            "includeFoldersWhenFlattening": true,
        ]
        if let root = await pathfinderQuery(
            operationName: "libraryV3",
            variables: variables,
            defaultHash: SpotifyPathfinder.Hashes.libraryV3
        ), root["data"] != nil {
            // Pathfinder libraryV3 succeeded — trust its result even when empty (0 saved albums)
            // so we never hammer Web API GET /me/albums and trigger HTTP 429 cooldowns.
            return SpotifyPathfinder.parseLibraryAlbumsJSON(root)
        }
        guard !isWebAPIRateLimited else { return [] }
        do {
            let page: SpotifyPaging<SpotifySavedAlbumItem> = try await authorizedGET("/me/albums?limit=16")
            return (page.items ?? []).compactMap { $0.album }
        } catch {
            return []
        }
    }

    func fetchNewReleases() async -> [SpotifyAlbum] {
        do {
            let resp: SpotifyNewReleasesResponse = try await authorizedGET("/browse/new-releases?limit=16")
            return resp.albums?.items ?? []
        } catch {
            return []
        }
    }

    /// Fetches Spotify personal library shelves Pathfinder-first (Spotube architecture: `libraryV3` + `fetchLibraryTracks`)
    /// so Playlists, Liked Songs, and Saved Albums always sync cleanly even when `api.spotify.com/v1` returns HTTP 429.
    private func fetchHomeWebAPIShelves(forceRefresh: Bool = false) async -> (
        playlists: [SpotifyPlaylist],
        liked: [Track],
        recent: [Track],
        topArtists: [SpotifyArtist],
        topTracks: [Track],
        savedAlbums: [SpotifyAlbum],
        newReleases: [SpotifyAlbum]
    ) {
        let prev = cachedHomeShelves
        if !forceRefresh,
           let prev,
           Date().timeIntervalSince(prev.fetchedAt) < 180,
           (!prev.playlists.isEmpty || !prev.liked.isEmpty) {
            return (prev.playlists, prev.liked, prev.recent, prev.topArtists, prev.topTracks, prev.savedAlbums, prev.newReleases)
        }

        // Phase 1: Spotube Direct Pathfinder v2 calls in parallel (zero Web API 429 impact)
        async let pfPlaylistsTask = fetchPlaylists(forceRefresh: forceRefresh)
        async let pfLikedTask = fetchLikedTracks(forceRefresh: forceRefresh)
        async let pfAlbumsTask = fetchSavedAlbums()

        let fetchedPlaylists = await pfPlaylistsTask
        let fetchedLiked = await pfLikedTask
        let fetchedSavedAlbums = await pfAlbumsTask

        let allPlaylists = fetchedPlaylists.isEmpty ? (prev?.playlists ?? cachedPlaylists) : fetchedPlaylists
        let likedTracks = fetchedLiked.isEmpty ? (prev?.liked ?? cachedLikedTracks) : fetchedLiked
        let savedAlbums = fetchedSavedAlbums.isEmpty ? (prev?.savedAlbums ?? []) : fetchedSavedAlbums

        // Phase 2: Optional Web API extras — strictly throttled by attempt timestamp (30m TTL even on empty/429)
        // so foreground resumes and Home refreshes never hammer `/me/player/recently-played` into HTTP 429 cooldown loops.
        var recentTracks = prev?.recent ?? []
        var topArtists = prev?.topArtists ?? []
        var topTracks = prev?.topTracks ?? []
        var newReleases = prev?.newReleases ?? []

        let sinceLastExtrasAttempt = Date().timeIntervalSince(lastHomeWebAPIExtrasAttemptAt)
        let extrasAllowed = forceRefresh ? (sinceLastExtrasAttempt >= 120) : (sinceLastExtrasAttempt >= 1800)
        if !isWebAPIRateLimited && Date() >= authRefreshCooldownUntil && extrasAllowed && recentTracks.isEmpty {
            lastHomeWebAPIExtrasAttemptAt = Date()
            let fetchedRecent = await fetchRecentlyPlayed()
            if !fetchedRecent.isEmpty { recentTracks = fetchedRecent }
            if !isWebAPIRateLimited && Date() >= authRefreshCooldownUntil && topArtists.isEmpty {
                let fetchedTopArtists = await fetchTopArtists()
                if !fetchedTopArtists.isEmpty { topArtists = fetchedTopArtists }
            }
            if !isWebAPIRateLimited && Date() >= authRefreshCooldownUntil && topTracks.isEmpty {
                let fetchedTopTracks = await fetchTopTracks()
                if !fetchedTopTracks.isEmpty { topTracks = fetchedTopTracks }
            }
            if !isWebAPIRateLimited && Date() >= authRefreshCooldownUntil && savedAlbums.isEmpty && newReleases.isEmpty {
                let fetchedNewReleases = await fetchNewReleases()
                if !fetchedNewReleases.isEmpty { newReleases = fetchedNewReleases }
            }
        }

        if !allPlaylists.isEmpty || !likedTracks.isEmpty || !recentTracks.isEmpty || !savedAlbums.isEmpty {
            cachedHomeShelves = CachedHomeWebAPIShelves(
                playlists: allPlaylists,
                liked: likedTracks,
                recent: recentTracks,
                topArtists: topArtists,
                topTracks: topTracks,
                savedAlbums: savedAlbums,
                newReleases: newReleases,
                fetchedAt: Date()
            )
        }
        return (allPlaylists, likedTracks, recentTracks, topArtists, topTracks, savedAlbums, newReleases)
    }

    /// Fetches authentic Spotify native Home feed (Spotube-style Direct Pathfinder v2 `home` + `libraryV3` + `fetchLibraryTracks`),
    /// without mixing Apple RSS / iTunes fallback data and with single-flight coalescing to prevent WKWebView races.
    func fetchNativeHomeFeed(forceRefresh: Bool = false) async -> SpotifyNativeHomeFeed {
        if let existing = activeHomeFeedTask, (!forceRefresh || activeHomeFeedIsForce) {
            return await existing.value
        }
        let task = Task<SpotifyNativeHomeFeed, Never> { @MainActor in
            await self.performFetchNativeHomeFeed(forceRefresh: forceRefresh)
        }
        activeHomeFeedTask = task
        activeHomeFeedIsForce = forceRefresh
        let feed = await task.value
        if activeHomeFeedTask == task {
            activeHomeFeedTask = nil
            activeHomeFeedIsForce = false
        }
        return feed
    }

    private func fetchDirectHomeSections(
        token: String?,
        cookieHeader: String?,
        forceRefresh: Bool
    ) async -> [SpotifyNativeHomeSection] {
        guard let tok = token, !tok.isEmpty else { return [] }
        let spT = SpotifyPathfinder.extractCookieValue(named: "sp_t", from: cookieHeader) ?? ""
        let vars: [String: Any] = [
            "timeZone": TimeZone.current.identifier,
            "sp_t": spT,
            "facet": "",
            "sectionItemsLimit": 50,
        ]
        // Try Spotube dynamic/built-in Pathfinder v2 `home` first
        if let root = await pathfinderQuery(
            operationName: "home",
            variables: vars,
            defaultHash: SpotifyPathfinder.Hashes.home,
            timeoutSeconds: 10.0
        ) {
            let parsed = SpotifyPathfinder.parseHomeJSON(root)
            if !parsed.isEmpty {
                await AppLogger.shared.log(.spotify, "Direct Pathfinder Home v2 succeeded: \(parsed.count) sections (forceRefresh=\(forceRefresh))")
                return parsed
            }
        }
        // Fallback to previously captured raw template if schema/variables differ
        let templateSections = await SpotifyWebTokenBridge.fetchDirectPathfinderHome(
            accessToken: tok,
            clientToken: clientToken,
            cookieHeader: cookieHeader
        )
        if !templateSections.isEmpty {
            await AppLogger.shared.log(.spotify, "Direct Pathfinder Home template succeeded: \(templateSections.count) sections (forceRefresh=\(forceRefresh))")
        }
        return templateSections
    }

    private func performFetchNativeHomeFeed(forceRefresh: Bool) async -> SpotifyNativeHomeFeed {
        let cookieHeader = storedCookieHeader()

        // Ensure we have a fresh Bearer token BEFORE launching Direct Pathfinder (fixes post-sleep expired token)
        var currentToken = await validAccessToken()
        if (currentToken ?? "").isEmpty, cookieHeader != nil {
            _ = await refreshTokenSingleFlight()
            currentToken = accessToken
        }

        // Phase 1 (Spotube-style Direct Pathfinder v2): run `home` + personal `libraryV3`/`fetchLibraryTracks` in parallel!
        async let directHomeTask = fetchDirectHomeSections(
            token: currentToken,
            cookieHeader: cookieHeader,
            forceRefresh: forceRefresh
        )

        async let shelvesTask = fetchHomeWebAPIShelves(forceRefresh: forceRefresh)

        var pathfinderSections = await directHomeTask
        var shelves = await shelvesTask

        // Phase 2: Only launch hidden WKWebView if Direct Pathfinder Home returned empty AND we have a web cookie.
        // Pure PKCE users without sp_dc skip the hidden WKWebView wait and render personal shelves immediately.
        if pathfinderSections.isEmpty, let cookieHeader, !cookieHeader.isEmpty {
            let hasUsefulShelves = !shelves.playlists.isEmpty || !shelves.liked.isEmpty || !shelves.recent.isEmpty
            let bridgeTimeout: TimeInterval = hasUsefulShelves ? 6.0 : 10.0
            let homeCapture = await SpotifyWebTokenBridge.shared.fetchNativeHomeCapture(
                usingCookieHeader: cookieHeader,
                timeoutSeconds: bridgeTimeout,
                forceRefresh: forceRefresh
            )
            pathfinderSections = homeCapture.sections
            if let freshToken = homeCapture.token, !freshToken.isEmpty {
                if (refreshToken ?? "").isEmpty {
                    _ = await applyWebSession(
                        accessToken: freshToken,
                        clientToken: homeCapture.clientToken,
                        expiresAtMs: nil,
                        spDcCookie: cookieHeader
                    )
                } else if let ct = homeCapture.clientToken, !ct.isEmpty {
                    self.clientToken = ct
                    persistSecret(ct, forKey: clientTokenKey)
                }
                if shelves.playlists.isEmpty && shelves.liked.isEmpty {
                    shelves = await fetchHomeWebAPIShelves(forceRefresh: forceRefresh)
                }
            }
        }

        let allPlaylists = shelves.playlists
        let likedTracks = shelves.liked
        let recentTracks = shelves.recent
        let topArtists = shelves.topArtists
        let topTracks = shelves.topTracks
        let savedAlbums = shelves.savedAlbums
        let newReleases = shelves.newReleases

        await AppLogger.shared.log(.spotify, "Native Home feed: pathfinder=\(pathfinderSections.count) sections, playlists=\(allPlaylists.count), liked=\(likedTracks.count), recent=\(recentTracks.count)")

        let mfyKeywords = ["Discover Weekly", "Daily Mix", "Release Radar", "Your Daily Mix", "On Repeat", "Repeat Rewind", "Daylist", "每日混音", "每周发现", "新歌雷达"]
        let madeForYou = allPlaylists.filter { pl in
            mfyKeywords.contains { pl.name.localizedCaseInsensitiveContains($0) }
        }

        let rawFeed = SpotifyNativeHomeFeed(
            sections: pathfinderSections,
            madeForYou: madeForYou,
            playlists: allPlaylists,
            likedTracks: likedTracks,
            recentTracks: recentTracks,
            topArtists: topArtists,
            topTracks: topTracks,
            savedAlbums: savedAlbums,
            newReleases: newReleases
        )
        // 下拉强制刷新时，如果服务端实际未返回任何新内容，返回空 feed 让 UI 诚实提示超时而不是伪装“已刷新”
        if forceRefresh && rawFeed.isEmpty {
            return rawFeed
        }
        let feed = rawFeed.mergingEmptyShelves(from: Self.loadCachedHomeFeed())
        if !feed.isEmpty {
            Self.saveCachedHomeFeed(feed)
        }
        return feed
    }

    // MARK: - Instant Disk Cache for Spotify Native Home (0ms Cold Start)

    nonisolated private static let homeCacheKey = "GlassMusic.spotifyNativeHomeCache.v1"

    nonisolated static func loadCachedHomeFeed() -> SpotifyNativeHomeFeed? {
        guard let data = UserDefaults.standard.data(forKey: homeCacheKey),
              let snap = try? JSONDecoder().decode(SpotifyNativeHomeCacheSnapshot.self, from: data) else {
            return nil
        }
        return snap.asFeed()
    }

    nonisolated static func saveCachedHomeFeed(_ feed: SpotifyNativeHomeFeed) {
        let snap = SpotifyNativeHomeCacheSnapshot(feed: feed)
        if let data = try? JSONEncoder().encode(snap) {
            UserDefaults.standard.set(data, forKey: homeCacheKey)
        }
    }

    /// Syncs the signed-in user's Spotify playlists and Liked Songs directly into LibraryStore.
    func syncPersonalPlaylists(into library: LibraryStore, fallbackFeed: SpotifyNativeHomeFeed? = nil) async -> String {
        isSyncingPlaylists = true
        syncProgressMessage = "正在连接 Spotify 同步歌单…"
        defer {
            isSyncingPlaylists = false
        }

        let rawCookie = KeychainStore.read(forKey: LoginPlatform.spotify.keychainKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let cookieHeader: String? = (rawCookie?.isEmpty == false)
            ? (rawCookie!.contains("sp_dc=") ? rawCookie! : "sp_dc=\(rawCookie!)")
            : nil

        if (accessToken ?? "").isEmpty || (tokenExpiry ?? .distantPast) < Date() {
            _ = await refreshFromWebCookieIfAvailable()
        }
        if isLoggedIn, let token = accessToken, !token.isEmpty {
            await fetchProfile()
        }
        var syncedCount = 0
        var totalTracks = 0

        var liked = await fetchLikedTracks(forceRefresh: true)
        if liked.isEmpty {
            let feed = fallbackFeed ?? Self.loadCachedHomeFeed()
            if let cachedLiked = feed?.likedTracks, !cachedLiked.isEmpty {
                liked = cachedLiked
            }
        }
        if !liked.isEmpty {
            _ = library.mergeLikedFromRemote(liked)
            library.upsertSyncedPlaylist(id: "plugin:spotify:liked", name: "已点赞的歌曲", tracks: liked)
            syncedCount += 1
            totalTracks += liked.count
        }
        var playlists = await fetchPlaylists(forceRefresh: true)
        // Spotube-style Pathfinder v2 libraryV3 fallback when api.spotify.com/v1/me/playlists is restricted or returns empty.
        if playlists.isEmpty, let cookieHeader {
            syncProgressMessage = "正在通过 Spotify Web 通道读取歌单列表…"
            let webSession = await SpotifyWebTokenBridge.shared.fetchLibraryPlaylists(
                usingCookieHeader: cookieHeader,
                timeoutSeconds: 18.0
            )
            if let freshToken = webSession.token, !freshToken.isEmpty {
                self.accessToken = freshToken
                self.tokenExpiry = Date().addingTimeInterval(3000)
                persistSecret(freshToken, forKey: tokenKey)
                UserDefaults.standard.set(self.tokenExpiry, forKey: expiryKey)
                self.isLoggedIn = true
            }
            if let ct = webSession.clientToken, !ct.isEmpty {
                self.clientToken = ct
                persistSecret(ct, forKey: clientTokenKey)
            }
            playlists = webSession.playlists
            if playlists.isEmpty {
                playlists = await fetchPlaylists()
            }
        }
        // Final fallback: harvest playlist IDs from current/cached Spotify Native Home feed so any visible playlist can be synced.
        if playlists.isEmpty {
            let feed = fallbackFeed ?? Self.loadCachedHomeFeed()
            if let feed {
                var seen = Set<String>()
                var harvested: [SpotifyPlaylist] = []
                for pl in feed.playlists + feed.madeForYou {
                    if !pl.id.isEmpty, seen.insert(pl.id).inserted {
                        harvested.append(pl)
                    }
                }
                for sec in feed.sections {
                    for item in sec.items where item.kind == .playlist && !item.spotifyID.isEmpty {
                        if seen.insert(item.spotifyID).inserted {
                            harvested.append(SpotifyPlaylist(
                                id: item.spotifyID,
                                name: item.title,
                                description: item.subtitle.isEmpty ? nil : item.subtitle,
                                images: item.artworkURL.map { [SpotifyImage(url: $0.absoluteString)] }
                            ))
                        }
                    }
                }
                playlists = harvested
            }
        }

        await AppLogger.shared.log(.spotify, "syncPersonalPlaylists found \(playlists.count) playlists, \(liked.count) liked tracks")
        let targets = Array(playlists.prefix(15))
        for (idx, pl) in targets.enumerated() {
            syncProgressMessage = "正在同步 Spotify 歌单 (\(idx + 1)/\(targets.count))：\(pl.name)"
            var tracks = await fetchPlaylistTracksFast(pl.id, playlistArtworkURL: pl.artworkURL, force: true)
            if tracks.isEmpty, let publicFallback = await PublicMetadataService.fetchPublicSpotifyPlaylist(id: pl.id) {
                tracks = publicFallback.tracks
            }
            if !tracks.isEmpty {
                library.upsertSyncedPlaylist(id: "plugin:spotify:\(pl.id)", name: pl.name, tracks: tracks)
                syncedCount += 1
                totalTracks += tracks.count
            }
        }
        if syncedCount > 0 {
            let msg = "已同步 \(syncedCount) 个 Spotify 歌单（共 \(totalTracks) 首）"
            syncProgressMessage = msg
            return msg
        }
        let err = "未获取到 Spotify 歌单（请确认代理可访问 open.spotify.com，或重新登录 Spotify / 粘贴歌单链接导入）"
        syncProgressMessage = err
        return err
    }

    func searchTracks(_ query: String) async -> [Track] {
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else { return [] }
        do {
            let result: SpotifySearchResponse = try await authorizedGET("/search?q=\(encoded)&type=track&limit=20")
            return (result.tracks?.items ?? []).map { $0.asTrack() }
        } catch {
            return []
        }
    }

    /// 一次搜全四类（搜索页的 歌曲 / 专辑 / 艺人 / 歌单 四个筛选项），支持分页。
    /// 当 Spotify Web API 触发 429 冷却或返回空时，自动无缝回退至 Pathfinder v2 `searchTracks`（不受 Web API 429 影响）。
    func searchAll(_ query: String, offset: Int = 0, limit: Int = 25) async -> (tracks: [Track], albums: [SpotifyAlbum], artists: [SpotifyArtist], playlists: [SpotifyPlaylist]) {
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else { return ([], [], [], []) }
        let clampedLimit = max(1, min(limit, 50))
        let clampedOffset = max(0, offset)

        if !isWebAPIRateLimited {
            do {
                if clampedOffset > 0 {
                    let result: SpotifySearchAllResponse = try await authorizedGET("/search?q=\(encoded)&type=track&limit=\(clampedLimit)&offset=\(clampedOffset)")
                    let tracks = (result.tracks?.items ?? []).map { $0.asTrack() }
                    if !tracks.isEmpty {
                        return (tracks, [], [], [])
                    }
                } else {
                    let result: SpotifySearchAllResponse = try await authorizedGET("/search?q=\(encoded)&type=track,album,artist,playlist&limit=\(clampedLimit)")
                    let tracks = (result.tracks?.items ?? []).map { $0.asTrack() }
                    let albums = result.albums?.items ?? []
                    let artists = result.artists?.items ?? []
                    let playlists = result.playlists?.items ?? []
                    if !tracks.isEmpty || !albums.isEmpty || !artists.isEmpty || !playlists.isEmpty {
                        return (tracks, albums, artists, playlists)
                    }
                }
            } catch {
                // Fall through to Pathfinder searchTracks below.
            }
        }

        // Fallback: Direct Pathfinder v2 `searchTracks` (immune to Web API 429 cooldowns).
        let pfVars: [String: Any] = [
            "searchTerm": query,
            "offset": clampedOffset,
            "limit": clampedLimit,
            "includePreReleases": false,
            "numberOfTopResults": min(clampedLimit, 20),
            "includeAudiobooks": false,
            "includeAuthors": false,
        ]
        if let root = await pathfinderQuery(
            operationName: "searchTracks",
            variables: pfVars,
            defaultHash: SpotifyPathfinder.Hashes.searchTracks
        ) {
            let parsed = SpotifyPathfinder.parseSearchTracksAsFullTracks(root)
            if !parsed.tracks.isEmpty || !parsed.albums.isEmpty || !parsed.artists.isEmpty {
                await AppLogger.shared.log(
                    .spotify,
                    "Pathfinder searchTracks fallback hit for '\(query)': tracks=\(parsed.tracks.count), albums=\(parsed.albums.count), artists=\(parsed.artists.count)"
                )
                return (parsed.tracks, clampedOffset == 0 ? parsed.albums : [], clampedOffset == 0 ? parsed.artists : [], [])
            }
        }
        return ([], [], [], [])
    }

    /// 专辑里的歌（专辑页点开后播，含 Embed 兜底绕过 429）。
    func fetchAlbumTracks(_ albumID: String) async -> [Track] {
        let cleanID = albumID
            .replacingOccurrences(of: "spotify:album:", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanID.isEmpty else { return [] }
        if !isWebAPIRateLimited {
            do {
                let page: SpotifyPaging<SpotifyTrack> = try await authorizedGET("/albums/\(cleanID)/tracks?limit=50")
                let tracks = (page.items ?? []).map { item -> Track in
                    var t = item.asTrack()
                    if t.spotifyAlbumID == nil { t.spotifyAlbumID = cleanID }
                    return t
                }
                if !tracks.isEmpty { return tracks }
            } catch {
                // fall through to Spotify Embed album JSON
            }
        }
        let embedTracks = await Self.fetchEmbedAlbumTracks(albumID: cleanID)
        return embedTracks.map { item in
            var t = item
            if t.spotifyAlbumID == nil { t.spotifyAlbumID = cleanID }
            return t
        }
    }

    /// 直接通过 Spotify 官方接口反查当前曲目的真实专辑（优先使用 spotifyAlbumID / spotifyID，次选严格匹配搜索），
    /// 彻底避免回退 iTunes US 导致中文专辑变成英文/拼音或同名歌曲错乱。
    func fetchAlbumForTrack(_ track: Track) async -> PublicAlbum? {
        guard isLoggedIn, !isWebAPIRateLimited else { return nil }

        // 1. Direct lookup by Spotify album ID
        if let rawAlbumID = track.spotifyAlbumID?
            .replacingOccurrences(of: "spotify:album:", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !rawAlbumID.isEmpty {
            if let album: SpotifyAlbum = try? await authorizedGET("/albums/\(rawAlbumID)"),
               !album.name.isEmpty {
                return PublicAlbum(
                    id: abs(album.id.hashValue),
                    title: TextDisplayConverter.display(album.name),
                    artist: album.artistNames.isEmpty ? track.displayArtist : TextDisplayConverter.display(album.artistNames),
                    artworkURL: album.artworkURL ?? track.artworkURL,
                    trackCount: 0,
                    releaseYear: nil,
                    spotifyAlbumID: album.id.isEmpty ? rawAlbumID : album.id
                )
            }
        }

        // 2. Direct lookup by Spotify track ID (exact album binding from Spotify DB)
        let rawTrackID: String? = {
            if let sid = track.spotifyID, !sid.isEmpty {
                return sid.replacingOccurrences(of: "spotify:track:", with: "")
            }
            if track.id.hasPrefix("spotify:") {
                let suffix = String(track.id.dropFirst("spotify:".count))
                return suffix.isEmpty ? nil : suffix
            }
            return nil
        }()
        if let spTrackID = rawTrackID, !spTrackID.isEmpty {
            if let spTrack: SpotifyTrack = try? await authorizedGET("/tracks/\(spTrackID)"),
               let album = spTrack.album,
               !album.name.isEmpty {
                let artistName = !album.artistNames.isEmpty
                    ? album.artistNames
                    : (!spTrack.artistNames.isEmpty ? spTrack.artistNames : track.displayArtist)
                return PublicAlbum(
                    id: abs(album.id.hashValue),
                    title: TextDisplayConverter.display(album.name),
                    artist: TextDisplayConverter.display(artistName),
                    artworkURL: album.artworkURL ?? track.artworkURL,
                    trackCount: 0,
                    releaseYear: nil,
                    spotifyAlbumID: album.id.isEmpty ? nil : album.id
                )
            }
        }

        // 3. Fallback: search Spotify tracks with strict title + artist verification and studio-album preference
        let cleanTitle = ArtistNormalizer.cleanTitleForSearch(track.title)
        let primaryArtist = ArtistNormalizer.primaryArtist(from: track.artist)
        let query = "\(cleanTitle) \(primaryArtist)".trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty,
              let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let result: SpotifySearchAllResponse = try? await authorizedGET("/search?q=\(encoded)&type=track&market=TW&limit=12") else {
            return nil
        }

        let normTitle = ArtistNormalizer.toSimplifiedChinese(cleanTitle).lowercased().filter { $0.isLetter || $0.isNumber }
        let normArtist = ArtistNormalizer.toSimplifiedChinese(primaryArtist).lowercased().filter { $0.isLetter || $0.isNumber }
        let titleMentionsOST = Self.isSoundtrackOrCompilationName(cleanTitle)
        let items = result.tracks?.items ?? []

        let scored: [(track: SpotifyTrack, score: Int)] = items.compactMap { cand in
            guard let album = cand.album, !album.name.isEmpty else { return nil }
            let ct = ArtistNormalizer.toSimplifiedChinese(ArtistNormalizer.cleanTitleForSearch(cand.name)).lowercased().filter { $0.isLetter || $0.isNumber }
            let ca = ArtistNormalizer.toSimplifiedChinese(cand.artistNames).lowercased().filter { $0.isLetter || $0.isNumber }
            let titleExact = !normTitle.isEmpty && ct == normTitle
            let titleOK = titleExact || (!normTitle.isEmpty && (ct.contains(normTitle) || normTitle.contains(ct)))
            let artistOK = normArtist.isEmpty || ca.contains(normArtist) || normArtist.contains(ca)
            guard titleOK && artistOK else { return nil }

            var score = titleExact ? 40 : 20
            let albumType = (album.albumType ?? "").lowercased()
            if albumType == "album" {
                score += 25
            } else if albumType == "single" {
                score += 18
            } else if albumType == "compilation" {
                score -= 35
            }
            let albumArtistNorm = ArtistNormalizer.toSimplifiedChinese(album.artistNames).lowercased().filter { $0.isLetter || $0.isNumber }
            if !normArtist.isEmpty && (albumArtistNorm.contains(normArtist) || normArtist.contains(albumArtistNorm)) {
                score += 20
            } else if albumArtistNorm.contains("various") || albumArtistNorm.contains("群星") {
                score -= 30
            }
            if !titleMentionsOST && Self.isSoundtrackOrCompilationName(album.name) {
                score -= 45
            }
            if ArtistNormalizer.containsChinese(cleanTitle) && ArtistNormalizer.containsChinese(album.name) {
                score += 12
            }
            score += min(10, (cand.popularity ?? 0) / 10)
            return (cand, score)
        }
        let matched = scored.max(by: { $0.score < $1.score })?.track
        if let album = matched?.album, !album.name.isEmpty {
            let artistName = !album.artistNames.isEmpty
                ? album.artistNames
                : (matched?.artistNames.isEmpty == false ? matched!.artistNames : track.displayArtist)
            return PublicAlbum(
                id: abs(album.id.hashValue),
                title: TextDisplayConverter.display(album.name),
                artist: TextDisplayConverter.display(artistName),
                artworkURL: album.artworkURL ?? track.artworkURL,
                trackCount: album.totalTracks ?? 0,
                releaseYear: album.releaseDate.map { String($0.prefix(4)) },
                spotifyAlbumID: album.id.isEmpty ? nil : album.id
            )
        }
        return nil
    }

    nonisolated static func isSoundtrackOrCompilationName(_ name: String) -> Bool {
        let lower = name.lowercased()
        let markers = [
            "original motion picture", "motion picture soundtrack", "soundtrack",
            "original score", "ost", "电影原声", "原声带", "影视原声",
            "various artists", "greatest hits", "compilation", "best of", "精选"
        ]
        return markers.contains { lower.contains($0) }
    }

    /// 通过 Spotify 专辑名 + 艺人名反查完整专辑曲目（用于专辑对象尚未携带 spotifyAlbumID 时）。
    func searchAlbumTracksByTitle(albumName: String, artistName: String) async -> [Track] {
        guard isLoggedIn, !isWebAPIRateLimited else { return [] }
        let cleanAlbum = albumName.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanArtist = ArtistNormalizer.primaryArtist(from: artistName)
        let query = "\(cleanAlbum) \(cleanArtist)".trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty,
              let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let res: SpotifySearchAllResponse = try? await authorizedGET("/search?q=\(encoded)&type=album&market=TW&limit=6"),
              let albums = res.albums?.items, !albums.isEmpty else {
            return []
        }
        let normAlbum = ArtistNormalizer.toSimplifiedChinese(cleanAlbum).lowercased().filter { $0.isLetter || $0.isNumber }
        let best = albums.first { cand in
            let cn = ArtistNormalizer.toSimplifiedChinese(cand.name).lowercased().filter { $0.isLetter || $0.isNumber }
            return !normAlbum.isEmpty && (cn == normAlbum || cn.contains(normAlbum) || normAlbum.contains(cn))
        } ?? albums.first
        guard let albumID = best?.id, !albumID.isEmpty else { return [] }
        return await fetchAlbumTracks(albumID)
    }

    private static func fetchEmbedAlbumTracks(albumID: String) async -> [Track] {
        guard let url = URL(string: "https://open.spotify.com/embed/album/\(albumID)") else { return [] }
        var req = URLRequest(url: url)
        req.timeoutInterval = 10
        req.setValue(BilibiliAudioResolver.desktopUA, forHTTPHeaderField: "User-Agent")
        req.setValue("zh-CN,zh-Hans;q=0.9,zh-TW;q=0.8", forHTTPHeaderField: "Accept-Language")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let html = String(data: data, encoding: .utf8) else {
            return []
        }
        return parseEmbedPlaylistTracks(from: html)
    }

    /// 艺人的专辑（艺人页点开后列）。
    func fetchArtistAlbums(_ artistID: String) async -> [SpotifyAlbum] {
        do {
            let page: SpotifyPaging<SpotifyAlbum> = try await authorizedGET("/artists/\(artistID)/albums?limit=20&include_groups=album,single")
            return page.items ?? []
        } catch {
            return []
        }
    }

    /// 完整 Spotify 歌手主页（热门单曲 + 专辑 + 单曲/EP + 相似艺人）。
    func fetchArtistProfile(name: String) async -> ArtistProfileData? {
        guard isLoggedIn else { return nil }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else {
            return nil
        }
        do {
            let searchRes: SpotifySearchAllResponse = try await authorizedGET("/search?q=\(encoded)&type=artist&market=TW&limit=5")
            guard let artists = searchRes.artists?.items, !artists.isEmpty else { return nil }
            let lowerTarget = trimmed.lowercased()
            let matched = artists.first { $0.name.lowercased() == lowerTarget } ?? artists[0]
            guard !matched.id.isEmpty else { return nil }

            let topResp: SpotifyTopTracksResp? = try? await authorizedGET("/artists/\(matched.id)/top-tracks?market=TW")
            let albumsPage: SpotifyPaging<SpotifyArtistAlbumItem>? = try? await authorizedGET("/artists/\(matched.id)/albums?include_groups=album,single&market=TW&limit=50")
            let relatedResp: SpotifyRelatedArtistsResp? = try? await authorizedGET("/artists/\(matched.id)/related-artists")
            let topTracks = (topResp?.tracks ?? []).map { $0.asTrack() }

            var seenNames = Set<String>()
            var fullAlbums: [PublicAlbum] = []
            var singles: [PublicAlbum] = []
            for item in (albumsPage?.items ?? []) {
                let key = item.name.lowercased()
                guard seenNames.insert(key).inserted else { continue }
                let count = item.total_tracks ?? 0
                let year = item.release_date.map { String($0.prefix(4)) }
                let artURL = item.images?.first?.url.flatMap { URL(string: $0) }
                let stableID = abs(item.id.hashValue)
                let pub = PublicAlbum(
                    id: stableID,
                    title: item.name,
                    artist: matched.name,
                    artworkURL: artURL,
                    trackCount: count,
                    releaseYear: year,
                    spotifyAlbumID: item.id
                )
                if item.album_type == "album" || count >= 5 {
                    fullAlbums.append(pub)
                } else {
                    singles.append(pub)
                }
            }

            let related: [AggregatedArtist] = (relatedResp?.artists ?? []).prefix(10).map { a in
                AggregatedArtist(
                    id: "sp:\(a.id)",
                    name: a.name,
                    artworkURL: a.images?.first?.url.flatMap { URL(string: $0) },
                    albumCount: nil,
                    trackCount: nil,
                    sourceLabel: "Spotify"
                )
            }
            let heroArtwork = matched.images?.first?.url.flatMap { URL(string: $0) }
                ?? fullAlbums.first?.artworkURL
                ?? topTracks.first?.artworkURL
            let latest = fullAlbums.first ?? singles.first
            return ArtistProfileData(
                name: matched.name,
                artworkURL: heroArtwork,
                bio: matched.genres?.prefix(3).joined(separator: " · "),
                latestRelease: latest,
                topTracks: topTracks,
                albums: Array(fullAlbums.prefix(18)),
                singlesAndEPs: Array(singles.prefix(12)),
                similarArtists: related
            )
        } catch {
            return nil
        }
    }

    private nonisolated static let formAllowedCharacters: CharacterSet = {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: "-._~")
        return set
    }()

    nonisolated static func formEncoded(_ body: [String: String]) -> Data? {
        body.keys.sorted().map { key in
            let k = key.addingPercentEncoding(withAllowedCharacters: formAllowedCharacters) ?? key
            let v = (body[key] ?? "").addingPercentEncoding(withAllowedCharacters: formAllowedCharacters) ?? ""
            return "\(k)=\(v)"
        }.joined(separator: "&").data(using: .utf8)
    }

    // MARK: - PKCE helpers

    private static func randomVerifier() -> String {
        var bytes = [UInt8](repeating: 0, count: 48)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func randomState() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func codeChallenge(for verifier: String) -> String {
        let hash = SHA256.hash(data: Data(verifier.utf8))
        return Data(hash).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

// MARK: - Search-all response (歌曲 / 专辑 / 艺人 / 歌单 四类一次返回)

struct SpotifySearchAllResponse: Decodable {
    var tracks: SpotifyPaging<SpotifyTrack>?
    var albums: SpotifyPaging<SpotifyAlbum>?
    var artists: SpotifyPaging<SpotifyArtist>?
    var playlists: SpotifyPaging<SpotifyPlaylist>?
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tracks = try c.decodeIfPresent(SpotifyPaging<SpotifyTrack>.self, forKey: .tracks)
        albums = try c.decodeIfPresent(SpotifyPaging<SpotifyAlbum>.self, forKey: .albums)
        artists = try c.decodeIfPresent(SpotifyPaging<SpotifyArtist>.self, forKey: .artists)
        playlists = try c.decodeIfPresent(SpotifyPaging<SpotifyPlaylist>.self, forKey: .playlists)
    }
    enum CodingKeys: String, CodingKey { case tracks, albums, artists, playlists }
}

extension SpotifyAlbum: Identifiable {}
extension SpotifyArtist: Identifiable {}

private struct SpotifyTopTracksResp: Decodable {
    var tracks: [SpotifyTrack]?
}

private struct SpotifyRelatedArtistsResp: Decodable {
    var artists: [SpotifyArtist]?
}

private struct SpotifyArtistAlbumItem: Decodable {
    var id: String
    var name: String
    var album_type: String?
    var total_tracks: Int?
    var release_date: String?
    var images: [SpotifyImage]?
}

private struct SpotifyRecentlyPlayedResponse: Decodable {
    struct Item: Decodable {
        var track: SpotifyTrack?
    }
    var items: [Item]?
}

private struct SpotifySavedAlbumItem: Decodable {
    var album: SpotifyAlbum?
}

private struct SpotifyNewReleasesResponse: Decodable {
    var albums: SpotifyPaging<SpotifyAlbum>?
}

private struct SpotifyTracksBatchResponse: Decodable {
    var tracks: [SpotifyTrack?]?
}

// MARK: - Native Spotify Home Models (Spotube-style Pathfinder + Web API)

struct SpotifyNativeHomeItem: Identifiable, Sendable, Codable {
    enum Kind: String, Sendable, Codable {
        case playlist
        case album
        case artist
        case track
    }

    let id: String
    let spotifyID: String
    let kind: Kind
    let title: String
    let subtitle: String
    let artworkURL: URL?
}

struct SpotifyNativeHomeSection: Identifiable, Sendable, Codable {
    let id: String
    let title: String
    let items: [SpotifyNativeHomeItem]
    var isShortcut: Bool = false

    /// Normalizes raw Pathfinder / WebView / cached sections to match official Spotify Home layout:
    /// 1) Coalesces all `isShortcut` sections into one deduplicated shortcut bucket.
    /// 2) Merges repeated same-title sections (e.g. multiple 1-card "根据你最近的收听习惯推荐" feed cards)
    ///    into a single horizontal shelf at the first occurrence's position.
    /// 3) Deduplicates singleton sections already covered by multi-card shelves, keeping at most 1–2
    ///    standalone Spotlight cards and folding excess loose singletons into a multi-card "为你精选" shelf.
    nonisolated static func normalize(_ sections: [SpotifyNativeHomeSection]) -> [SpotifyNativeHomeSection] {
        guard !sections.isEmpty else { return [] }

        var shortcutItems: [SpotifyNativeHomeItem] = []
        var shortcutSeen = Set<String>()
        var shortcutID: String?
        var shortcutTitle = "快捷入口"

        struct Bucket {
            var id: String
            var title: String
            var items: [SpotifyNativeHomeItem]
            var seenKeys: Set<String>
        }

        var buckets: [Bucket] = []
        var titleToIndex: [String: Int] = [:]

        func itemKey(_ item: SpotifyNativeHomeItem) -> String {
            "\(item.kind.rawValue):\(item.spotifyID)"
        }

        func canonicalTitle(_ raw: String) -> (display: String, key: String) {
            let trimmed = TextDisplayConverter.display(raw).trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed == "Spotify 推荐" || trimmed == "为你推荐" {
                return ("为你推荐", "为你推荐")
            }
            return (trimmed, trimmed.lowercased())
        }

        for sec in sections {
            if sec.isShortcut {
                if shortcutID == nil {
                    shortcutID = sec.id
                    let t = TextDisplayConverter.display(sec.title).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !t.isEmpty { shortcutTitle = t }
                }
                for item in sec.items {
                    if shortcutSeen.insert(itemKey(item)).inserted {
                        shortcutItems.append(item)
                    }
                }
                continue
            }

            let (displayTitle, key) = canonicalTitle(sec.title)
            if let existingIdx = titleToIndex[key] {
                for item in sec.items {
                    if buckets[existingIdx].seenKeys.insert(itemKey(item)).inserted {
                        buckets[existingIdx].items.append(item)
                    }
                }
            } else {
                var deduped: [SpotifyNativeHomeItem] = []
                var seen = Set<String>()
                for item in sec.items {
                    if seen.insert(itemKey(item)).inserted {
                        deduped.append(item)
                    }
                }
                guard !deduped.isEmpty else { continue }
                titleToIndex[key] = buckets.count
                buckets.append(Bucket(id: sec.id, title: displayTitle, items: deduped, seenKeys: seen))
            }
        }

        // Collect all items already present in multi-card shelves so redundant singletons are dropped.
        var multiCardKeys = Set<String>()
        for bucket in buckets where bucket.items.count >= 2 {
            for item in bucket.items {
                multiCardKeys.insert(itemKey(item))
            }
        }

        var filteredBuckets: [Bucket] = []
        for bucket in buckets {
            if bucket.items.count == 1, let only = bucket.items.first, multiCardKeys.contains(itemKey(only)) {
                continue
            }
            filteredBuckets.append(bucket)
        }

        // If 3+ distinct singleton sections remain, keep the first as an official full-width Spotlight card
        // and fold the remaining singletons (>= 2 cards) into a single horizontal shelf ("为你精选").
        let singletonIndices = filteredBuckets.indices.filter { filteredBuckets[$0].items.count == 1 }
        var finalSections: [SpotifyNativeHomeSection] = []

        if !shortcutItems.isEmpty {
            finalSections.append(SpotifyNativeHomeSection(
                id: shortcutID ?? "spotify-shortcuts",
                title: shortcutTitle,
                items: shortcutItems,
                isShortcut: true
            ))
        }

        if singletonIndices.count >= 3 {
            let keepSpotlightIndex = singletonIndices[0]
            let foldInsertIndex = singletonIndices[1]
            let foldSet = Set(singletonIndices.dropFirst())
            var foldedItems: [SpotifyNativeHomeItem] = []
            var foldedSeen = Set<String>()
            for idx in singletonIndices.dropFirst() {
                if let only = filteredBuckets[idx].items.first, foldedSeen.insert(itemKey(only)).inserted {
                    foldedItems.append(only)
                }
            }

            for (idx, bucket) in filteredBuckets.enumerated() {
                if idx == foldInsertIndex && !foldedItems.isEmpty {
                    finalSections.append(SpotifyNativeHomeSection(
                        id: "spotify-curated-picks",
                        title: "为你精选",
                        items: foldedItems,
                        isShortcut: false
                    ))
                    continue
                }
                if foldSet.contains(idx) {
                    continue
                }
                if idx == keepSpotlightIndex || bucket.items.count >= 2 {
                    finalSections.append(SpotifyNativeHomeSection(
                        id: bucket.id,
                        title: bucket.title,
                        items: bucket.items,
                        isShortcut: false
                    ))
                }
            }
        } else {
            for bucket in filteredBuckets {
                finalSections.append(SpotifyNativeHomeSection(
                    id: bucket.id,
                    title: bucket.title,
                    items: bucket.items,
                    isShortcut: false
                ))
            }
        }

        return finalSections
    }
}

struct SpotifyNativeHomeCacheSnapshot: Codable {
    struct CachedPlaylist: Codable {
        let id: String
        let name: String
        let description: String?
        let artworkURL: String?
        let trackCount: Int?
    }
    struct CachedArtist: Codable {
        let id: String
        let name: String
        let artworkURL: String?
    }
    struct CachedAlbum: Codable {
        let id: String
        let name: String
        let artist: String
        let artworkURL: String?
    }

    let sections: [SpotifyNativeHomeSection]
    let madeForYou: [CachedPlaylist]
    let playlists: [CachedPlaylist]
    let likedTracks: [Track]
    let recentTracks: [Track]
    let topArtists: [CachedArtist]
    let topTracks: [Track]
    let savedAlbums: [CachedAlbum]
    let newReleases: [CachedAlbum]

    init(feed: SpotifyNativeHomeFeed) {
        self.sections = SpotifyNativeHomeSection.normalize(feed.sections)
        self.madeForYou = feed.madeForYou.map {
            CachedPlaylist(id: $0.id, name: $0.name, description: $0.description, artworkURL: $0.artworkURL?.absoluteString, trackCount: $0.trackCount)
        }
        self.playlists = feed.playlists.prefix(24).map {
            CachedPlaylist(id: $0.id, name: $0.name, description: $0.description, artworkURL: $0.artworkURL?.absoluteString, trackCount: $0.trackCount)
        }
        self.likedTracks = Array(feed.likedTracks.prefix(30))
        self.recentTracks = Array(feed.recentTracks.prefix(20))
        self.topArtists = feed.topArtists.prefix(15).map {
            CachedArtist(id: $0.id, name: $0.name, artworkURL: $0.artworkURL?.absoluteString)
        }
        self.topTracks = Array(feed.topTracks.prefix(20))
        self.savedAlbums = feed.savedAlbums.prefix(15).map {
            CachedAlbum(id: $0.id, name: $0.name, artist: $0.artistNames, artworkURL: $0.artworkURL?.absoluteString)
        }
        self.newReleases = feed.newReleases.prefix(15).map {
            CachedAlbum(id: $0.id, name: $0.name, artist: $0.artistNames, artworkURL: $0.artworkURL?.absoluteString)
        }
    }

    func asFeed() -> SpotifyNativeHomeFeed {
        SpotifyNativeHomeFeed(
            sections: SpotifyNativeHomeSection.normalize(sections),
            madeForYou: madeForYou.map {
                SpotifyPlaylist(id: $0.id, name: $0.name, description: $0.description, images: $0.artworkURL.map { [SpotifyImage(url: $0)] }, trackCount: $0.trackCount)
            },
            playlists: playlists.map {
                SpotifyPlaylist(id: $0.id, name: $0.name, description: $0.description, images: $0.artworkURL.map { [SpotifyImage(url: $0)] }, trackCount: $0.trackCount)
            },
            likedTracks: likedTracks,
            recentTracks: recentTracks,
            topArtists: topArtists.compactMap { artist in
                let payload: [String: Any] = [
                    "id": artist.id,
                    "name": artist.name,
                    "images": artist.artworkURL.map { [["url": $0]] } ?? []
                ]
                guard let data = try? JSONSerialization.data(withJSONObject: payload) else { return nil }
                return try? JSONDecoder().decode(SpotifyArtist.self, from: data)
            },
            topTracks: topTracks,
            savedAlbums: savedAlbums.compactMap { album in
                let payload: [String: Any] = [
                    "id": album.id,
                    "name": album.name,
                    "images": album.artworkURL.map { [["url": $0]] } ?? [],
                    "artists": [["id": "", "name": album.artist]]
                ]
                guard let data = try? JSONSerialization.data(withJSONObject: payload) else { return nil }
                return try? JSONDecoder().decode(SpotifyAlbum.self, from: data)
            },
            newReleases: newReleases.compactMap { album in
                let payload: [String: Any] = [
                    "id": album.id,
                    "name": album.name,
                    "images": album.artworkURL.map { [["url": $0]] } ?? [],
                    "artists": [["id": "", "name": album.artist]]
                ]
                guard let data = try? JSONSerialization.data(withJSONObject: payload) else { return nil }
                return try? JSONDecoder().decode(SpotifyAlbum.self, from: data)
            }
        )
    }
}

struct SpotifyNativeHomeFeed: Sendable {
    var sections: [SpotifyNativeHomeSection] = []
    var madeForYou: [SpotifyPlaylist] = []
    var playlists: [SpotifyPlaylist] = []
    var likedTracks: [Track] = []
    var recentTracks: [Track] = []
    var topArtists: [SpotifyArtist] = []
    var topTracks: [Track] = []
    var savedAlbums: [SpotifyAlbum] = []
    var newReleases: [SpotifyAlbum] = []

    var isEmpty: Bool {
        sections.isEmpty && madeForYou.isEmpty && playlists.isEmpty
            && likedTracks.isEmpty && recentTracks.isEmpty
            && topArtists.isEmpty && topTracks.isEmpty
            && savedAlbums.isEmpty && newReleases.isEmpty
    }

    var contentSignature: String {
        let secSig = sections.prefix(4).map { sec in
            let ids = sec.items.prefix(3).map(\.spotifyID).joined(separator: ",")
            return "\(sec.title)[\(ids)]"
        }.joined(separator: "|")
        let plSig = playlists.prefix(4).map(\.id).joined(separator: ",")
        let lkSig = "\(likedTracks.count):\(likedTracks.first?.id ?? "-")"
        return "\(sections.count)|\(secSig)|pl:\(playlists.count):\(plSig)|lk:\(lkSig)"
    }

    /// Preserves non-empty cached shelves when a refresh hits HTTP 429 or partial failure,
    /// preventing `pathfinder=28 sections, playlists=0, liked=0` from wiping out cached library shelves.
    func mergingEmptyShelves(from cached: SpotifyNativeHomeFeed?) -> SpotifyNativeHomeFeed {
        guard let cached else { return self }
        return SpotifyNativeHomeFeed(
            sections: sections.isEmpty ? cached.sections : sections,
            madeForYou: madeForYou.isEmpty ? cached.madeForYou : madeForYou,
            playlists: playlists.isEmpty ? cached.playlists : playlists,
            likedTracks: likedTracks.isEmpty ? cached.likedTracks : likedTracks,
            recentTracks: recentTracks.isEmpty ? cached.recentTracks : recentTracks,
            topArtists: topArtists.isEmpty ? cached.topArtists : topArtists,
            topTracks: topTracks.isEmpty ? cached.topTracks : topTracks,
            savedAlbums: savedAlbums.isEmpty ? cached.savedAlbums : savedAlbums,
            newReleases: newReleases.isEmpty ? cached.newReleases : newReleases
        )
    }
}

// MARK: - Spotube-Style Direct Pathfinder v2 Client & Parsers (`api-partner.spotify.com/pathfinder/v2/query`)

enum SpotifyPathfinder {
    static let endpoint = "https://api-partner.spotify.com/pathfinder/v2/query"

    /// Verified persisted query SHA-256 hashes aligned with Spotube (`sonic-liberation/spotube-plugin-spotify`).
    enum Hashes {
        static let home = "3357ffed7961629ba92b4e0a41514e4d5004a14355c964c23ce442205c9e44a1"
        static let fetchLibraryTracks = "087278b20b743578a6262c2b0b4bcd20d879c503cc359a2285baf083ef944240"
        static let libraryV3 = "390c78e5b951029bad359785e69b07b536a509c581cbcd0aded5e5067f187455"
        static let fetchPlaylist = "cd2275433b29f7316176e7b5b5e098ae7744724e1a52d63549c76636b3257749"
        static let addToLibrary = "a3c1ff58e6a36fec5fe1e3a193dc95d9071d96b9ba53c5ba9c1494fb1ee73915"
        static let removeFromLibrary = "a3c1ff58e6a36fec5fe1e3a193dc95d9071d96b9ba53c5ba9c1494fb1ee73915"
        static let profileAttributes = "53bcb064f6cd18c23f752bc324a791194d20df612d8e1239c735144ab0399ced"
        static let searchTracks = "bc1ca2fcd0ba1013a0fc88e6cc4f190af501851e3dafd3e1ef85840297694428"
    }

    private static let capturedHashesKey = "GlassMusic.spotifyPathfinderHashes.v1"

    static func saveCapturedHash(_ hash: String, for operationName: String) {
        let op = operationName.trimmingCharacters(in: .whitespacesAndNewlines)
        let h = hash.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !op.isEmpty, h.count == 64 else { return }
        var map = UserDefaults.standard.dictionary(forKey: capturedHashesKey) as? [String: String] ?? [:]
        map[op] = h
        UserDefaults.standard.set(map, forKey: capturedHashesKey)
    }

    static func clearCapturedHash(for operationName: String) {
        var map = UserDefaults.standard.dictionary(forKey: capturedHashesKey) as? [String: String] ?? [:]
        if map.removeValue(forKey: operationName) != nil {
            UserDefaults.standard.set(map, forKey: capturedHashesKey)
        }
    }

    static func candidateHashes(for operationName: String, defaultHash: String) -> [String] {
        var list: [String] = []
        if let map = UserDefaults.standard.dictionary(forKey: capturedHashesKey) as? [String: String],
           let captured = map[operationName], captured.count == 64 {
            list.append(captured)
        }
        if !list.contains(defaultHash) {
            list.append(defaultHash)
        }
        return list
    }

    static func extractCookieValue(named name: String, from cookieHeader: String?) -> String? {
        guard let cookieHeader, !cookieHeader.isEmpty else { return nil }
        for part in cookieHeader.split(separator: ";") {
            let kv = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let eq = kv.firstIndex(of: "=") else { continue }
            let k = String(kv[..<eq]).trimmingCharacters(in: .whitespaces)
            if k == name {
                let v = String(kv[kv.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
                return v.isEmpty ? nil : v
            }
        }
        return nil
    }

    static func isPersistedQueryNotFound(_ root: [String: Any]) -> Bool {
        guard let errors = root["errors"] as? [[String: Any]] else { return false }
        for err in errors {
            let msg = (err["message"] as? String ?? "").lowercased()
            if msg.contains("persistedquerynotfound") || msg.contains("persisted query") {
                return true
            }
        }
        return false
    }

    struct RawQueryResult: Sendable {
        let statusCode: Int
        let data: Data?
    }

    static func buildQueryBody(
        operationName: String,
        variables: [String: Any],
        sha256Hash: String
    ) -> Data? {
        let payload: [String: Any] = [
            "variables": variables,
            "operationName": operationName,
            "extensions": [
                "persistedQuery": [
                    "version": 1,
                    "sha256Hash": sha256Hash,
                ]
            ],
        ]
        return try? JSONSerialization.data(withJSONObject: payload)
    }

    static func postQueryBody(
        _ body: Data,
        accessToken: String,
        clientToken: String?,
        cookieHeader: String?,
        timeoutSeconds: TimeInterval = 12.0
    ) async -> RawQueryResult {
        guard let url = URL(string: endpoint) else { return RawQueryResult(statusCode: -1, data: nil) }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeoutSeconds
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        if let ct = clientToken, !ct.isEmpty {
            request.setValue(ct, forHTTPHeaderField: "client-token")
        }
        if let cookieHeader, !cookieHeader.isEmpty {
            request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        }
        request.setValue("application/json;charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("zh-CN,zh-Hans;q=0.9,zh-TW;q=0.8", forHTTPHeaderField: "Accept-Language")
        request.setValue("no-cache, no-store", forHTTPHeaderField: "Cache-Control")
        request.setValue("WebPlayer", forHTTPHeaderField: "app-platform")
        request.setValue("https://open.spotify.com", forHTTPHeaderField: "Origin")
        request.setValue("https://open.spotify.com/", forHTTPHeaderField: "Referer")
        request.setValue(BilibiliAudioResolver.desktopUA, forHTTPHeaderField: "User-Agent")
        request.httpBody = body

        do {
            let (data, resp) = try await URLSession.shared.data(for: request)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
            guard (200..<300).contains(code) else {
                return RawQueryResult(statusCode: code, data: nil)
            }
            return RawQueryResult(statusCode: code, data: data)
        } catch {
            return RawQueryResult(statusCode: -1, data: nil)
        }
    }

    private static func pickBestImageURL(from sources: [[String: Any]]?) -> URL? {
        guard let sources, !sources.isEmpty else { return nil }
        // Prefer ~300px or highest reasonable quality rather than 64px tiny thumbnail
        let sorted = sources.sorted { a, b in
            let wa = (a["width"] as? Int) ?? 0
            let wb = (b["width"] as? Int) ?? 0
            return wa > wb
        }
        if let medium = sorted.first(where: { ((($0["width"] as? Int) ?? 0) >= 240 && (($0["width"] as? Int) ?? 0) <= 640) }),
           let urlStr = medium["url"] as? String, let u = URL(string: urlStr) {
            return u
        }
        for s in sorted {
            if let urlStr = s["url"] as? String, !urlStr.isEmpty, let u = URL(string: urlStr) {
                return u
            }
        }
        return nil
    }

    private static func stripHTML(_ text: String) -> String {
        text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func parseHomeJSON(_ root: [String: Any]) -> [SpotifyNativeHomeSection] {
        guard let dataObj = root["data"] as? [String: Any] else { return [] }
        let homeObj = (dataObj["home"] as? [String: Any]) ?? (dataObj["browseStart"] as? [String: Any])
        let container = (homeObj?["sectionContainer"] as? [String: Any]) ?? (homeObj?["sections"] as? [String: Any])
        let rawItems = ((container?["sections"] as? [String: Any])?["items"] as? [[String: Any]])
            ?? (container?["items"] as? [[String: Any]])
            ?? []
        guard !rawItems.isEmpty else { return [] }

        var result: [SpotifyNativeHomeSection] = []
        for (idx, sec) in rawItems.enumerated() {
            let secData = sec["data"] as? [String: Any] ?? [:]
            let secType = (secData["__typename"] as? String) ?? ""
            let titleObj = secData["title"] as? [String: Any]
            let rawTitle = (titleObj?["transformedLabel"] as? String)
                ?? (titleObj?["text"] as? String)
                ?? ""
            let sectionItemsObj = sec["sectionItems"] as? [String: Any]
            let entries = sectionItemsObj?["items"] as? [[String: Any]] ?? []
            var cards: [SpotifyNativeHomeItem] = []

            for entry in entries {
                let content = entry["content"] as? [String: Any]
                var d = content?["data"] as? [String: Any]
                if let nested = d?["data"] as? [String: Any], (d?["uri"] as? String) == nil {
                    d = nested
                }
                guard let d else { continue }
                let uri = (d["uri"] as? String) ?? (entry["uri"] as? String) ?? ""
                guard !uri.isEmpty else { continue }

                let kind: SpotifyNativeHomeItem.Kind
                let name: String
                let subtitle: String
                var artworkURL: URL?

                if uri.hasPrefix("spotify:playlist:") {
                    kind = .playlist
                    name = (d["name"] as? String) ?? ""
                    let desc = stripHTML((d["description"] as? String) ?? "")
                    let owner = ((d["ownerV2"] as? [String: Any])?["data"] as? [String: Any])?["name"] as? String ?? ""
                    subtitle = !desc.isEmpty ? desc : owner
                    let imgs = (d["images"] as? [String: Any])?["items"] as? [[String: Any]]
                    artworkURL = pickBestImageURL(from: imgs?.first?["sources"] as? [[String: Any]])
                        ?? pickBestImageURL(from: (d["coverArt"] as? [String: Any])?["sources"] as? [[String: Any]])
                } else if uri.hasPrefix("spotify:album:") {
                    kind = .album
                    name = (d["name"] as? String) ?? ""
                    let artists = ((d["artists"] as? [String: Any])?["items"] as? [[String: Any]] ?? [])
                        .compactMap { (($0["profile"] as? [String: Any])?["name"] as? String) ?? ($0["name"] as? String) }
                        .joined(separator: ", ")
                    subtitle = artists
                    artworkURL = pickBestImageURL(from: (d["coverArt"] as? [String: Any])?["sources"] as? [[String: Any]])
                } else if uri.hasPrefix("spotify:artist:") {
                    kind = .artist
                    name = ((d["profile"] as? [String: Any])?["name"] as? String) ?? (d["name"] as? String) ?? ""
                    subtitle = "艺人"
                    artworkURL = pickBestImageURL(from: ((d["visuals"] as? [String: Any])?["avatarImage"] as? [String: Any])?["sources"] as? [[String: Any]])
                } else if uri.hasPrefix("spotify:track:") {
                    kind = .track
                    name = (d["name"] as? String) ?? ""
                    let artists = ((d["artists"] as? [String: Any])?["items"] as? [[String: Any]] ?? [])
                        .compactMap { (($0["profile"] as? [String: Any])?["name"] as? String) ?? ($0["name"] as? String) }
                        .joined(separator: ", ")
                    subtitle = artists
                    let albumObj = d["albumOfTrack"] as? [String: Any]
                    artworkURL = pickBestImageURL(from: (albumObj?["coverArt"] as? [String: Any])?["sources"] as? [[String: Any]])
                } else {
                    continue
                }

                guard !name.isEmpty else { continue }
                let parts = uri.split(separator: ":")
                let itemID = parts.count >= 3 ? String(parts[2]) : uri
                cards.append(SpotifyNativeHomeItem(
                    id: "\(uri)#\(cards.count)",
                    spotifyID: itemID,
                    kind: kind,
                    title: TextDisplayConverter.display(name),
                    subtitle: TextDisplayConverter.display(subtitle),
                    artworkURL: artworkURL
                ))
            }
            if !cards.isEmpty {
                let isShortcut = (secType == "HomeShortsSectionData") || (rawTitle.isEmpty && idx == 0 && cards.count <= 8)
                let secURI = (sec["uri"] as? String) ?? "section-\(idx)"
                let resolvedTitle = rawTitle.isEmpty ? (isShortcut ? "快捷入口" : "为你推荐") : TextDisplayConverter.display(rawTitle)
                result.append(SpotifyNativeHomeSection(
                    id: "\(secURI)#\(idx)",
                    title: resolvedTitle,
                    items: cards,
                    isShortcut: isShortcut
                ))
            }
        }
        return SpotifyNativeHomeSection.normalize(result)
    }

    static func parseLibraryTracksJSON(_ root: [String: Any]) -> (tracks: [Track], rawItemCount: Int, totalCount: Int?) {
        guard let dataObj = root["data"] as? [String: Any],
              let meObj = dataObj["me"] as? [String: Any],
              let libObj = meObj["library"] as? [String: Any],
              let tracksObj = libObj["tracks"] as? [String: Any],
              let rawItems = tracksObj["items"] as? [[String: Any]] else {
            return ([], 0, nil)
        }
        let totalCount = tracksObj["totalCount"] as? Int
        var tracks: [Track] = []
        var seen = Set<String>()
        for entry in rawItems {
            let trackWrapper = entry["track"] as? [String: Any]
            guard let td = trackWrapper?["data"] as? [String: Any] else { continue }
            let uri = (trackWrapper?["_uri"] as? String) ?? (td["uri"] as? String) ?? ""
            guard uri.hasPrefix("spotify:track:") else { continue }
            let tid = String(uri.dropFirst("spotify:track:".count))
            guard !tid.isEmpty, seen.insert(tid).inserted else { continue }
            guard let name = td["name"] as? String, !name.isEmpty else { continue }
            let artistItems = (td["artists"] as? [String: Any])?["items"] as? [[String: Any]] ?? []
            let artists = artistItems
                .compactMap { (($0["profile"] as? [String: Any])?["name"] as? String) ?? ($0["name"] as? String) }
                .filter { !$0.isEmpty }
                .joined(separator: ", ")
            let albumObj = td["albumOfTrack"] as? [String: Any]
            let albumName = (albumObj?["name"] as? String) ?? ""
            let artURL = pickBestImageURL(from: (albumObj?["coverArt"] as? [String: Any])?["sources"] as? [[String: Any]])
            let durMs = ((td["duration"] as? [String: Any])?["totalMilliseconds"] as? NSNumber)?.doubleValue
                ?? ((td["trackDuration"] as? [String: Any])?["totalMilliseconds"] as? NSNumber)?.doubleValue
                ?? 0
            tracks.append(Track(
                id: "sp:\(tid)",
                title: name,
                artist: artists.isEmpty ? "未知艺人" : artists,
                album: albumName,
                duration: durMs > 0 ? durMs / 1000.0 : nil,
                artworkURL: artURL
            ))
        }
        return (tracks, rawItems.count, totalCount)
    }

    static func parseLibraryPlaylistsJSON(_ root: [String: Any]) -> (playlists: [SpotifyPlaylist], rawItemCount: Int, totalCount: Int?) {
        guard let dataObj = root["data"] as? [String: Any],
              let meObj = dataObj["me"] as? [String: Any],
              let libObj = (meObj["libraryV3"] as? [String: Any]) ?? (meObj["library"] as? [String: Any]),
              let rawItems = libObj["items"] as? [[String: Any]] else {
            return ([], 0, nil)
        }
        let totalCount = libObj["totalCount"] as? Int
        var playlists: [SpotifyPlaylist] = []
        var seen = Set<String>()
        for entry in rawItems {
            let itemObj = entry["item"] as? [String: Any]
            let node = (itemObj?["data"] as? [String: Any]) ?? (entry["data"] as? [String: Any]) ?? entry
            let uri = (itemObj?["_uri"] as? String) ?? (node["uri"] as? String) ?? ""
            guard uri.hasPrefix("spotify:playlist:") else { continue }
            let pid = String(uri.dropFirst("spotify:playlist:".count))
            guard !pid.isEmpty, seen.insert(pid).inserted else { continue }
            guard let name = node["name"] as? String, !name.isEmpty else { continue }
            let desc = stripHTML((node["description"] as? String) ?? "")
            let imgs = (node["images"] as? [String: Any])?["items"] as? [[String: Any]]
            let artURL = pickBestImageURL(from: imgs?.first?["sources"] as? [[String: Any]])
                ?? pickBestImageURL(from: (node["coverArt"] as? [String: Any])?["sources"] as? [[String: Any]])
            let ownerName = ((node["ownerV2"] as? [String: Any])?["data"] as? [String: Any])?["name"] as? String
            let trackTotal = ((node["content"] as? [String: Any])?["totalCount"] as? Int)
            playlists.append(SpotifyPlaylist(
                id: pid,
                name: name,
                description: desc.isEmpty ? nil : desc,
                images: artURL.map { [SpotifyImage(url: $0.absoluteString)] },
                trackCount: trackTotal,
                ownerName: ownerName
            ))
        }
        return (playlists, rawItems.count, totalCount)
    }

    static func parseLibraryAlbumsJSON(_ root: [String: Any]) -> [SpotifyAlbum] {
        guard let dataObj = root["data"] as? [String: Any],
              let meObj = dataObj["me"] as? [String: Any],
              let libObj = meObj["libraryV3"] as? [String: Any],
              let rawItems = libObj["items"] as? [[String: Any]] else {
            return []
        }
        var albums: [SpotifyAlbum] = []
        var seen = Set<String>()
        for entry in rawItems {
            let itemObj = entry["item"] as? [String: Any]
            guard let node = itemObj?["data"] as? [String: Any] else { continue }
            let uri = (itemObj?["_uri"] as? String) ?? (node["uri"] as? String) ?? ""
            guard uri.hasPrefix("spotify:album:") else { continue }
            let aid = String(uri.dropFirst("spotify:album:".count))
            guard !aid.isEmpty, seen.insert(aid).inserted else { continue }
            guard let name = node["name"] as? String, !name.isEmpty else { continue }
            let artistItems = (node["artists"] as? [String: Any])?["items"] as? [[String: Any]] ?? []
            let artists: [[String: Any]] = artistItems.compactMap { a in
                let aname = ((a["profile"] as? [String: Any])?["name"] as? String) ?? (a["name"] as? String) ?? ""
                return aname.isEmpty ? nil : ["id": "", "name": aname]
            }
            let artURL = pickBestImageURL(from: (node["coverArt"] as? [String: Any])?["sources"] as? [[String: Any]])
            let payload: [String: Any] = [
                "id": aid,
                "name": name,
                "images": artURL.map { [["url": $0.absoluteString]] } ?? [],
                "artists": artists,
            ]
            if let data = try? JSONSerialization.data(withJSONObject: payload),
               let album = try? JSONDecoder().decode(SpotifyAlbum.self, from: data) {
                albums.append(album)
            }
        }
        return albums
    }

    static func parsePlaylistTracksJSON(_ root: [String: Any]) -> (tracks: [Track], rawItemCount: Int, totalCount: Int?) {
        guard let dataObj = root["data"] as? [String: Any],
              let plObj = (dataObj["playlistV2"] as? [String: Any]) ?? (dataObj["playlist"] as? [String: Any]),
              let contentObj = plObj["content"] as? [String: Any],
              let rawItems = contentObj["items"] as? [[String: Any]] else {
            return ([], 0, nil)
        }
        let totalCount = contentObj["totalCount"] as? Int
        var tracks: [Track] = []
        var seen = Set<String>()
        for entry in rawItems {
            guard let td = (entry["itemV2"] as? [String: Any])?["data"] as? [String: Any] else { continue }
            let uri = (td["uri"] as? String) ?? ""
            guard uri.hasPrefix("spotify:track:") else { continue }
            let tid = String(uri.dropFirst("spotify:track:".count))
            guard !tid.isEmpty, seen.insert(tid).inserted else { continue }
            guard let name = td["name"] as? String, !name.isEmpty else { continue }
            let artistItems = (td["artists"] as? [String: Any])?["items"] as? [[String: Any]] ?? []
            let artists = artistItems
                .compactMap { (($0["profile"] as? [String: Any])?["name"] as? String) ?? ($0["name"] as? String) }
                .filter { !$0.isEmpty }
                .joined(separator: ", ")
            let albumObj = td["albumOfTrack"] as? [String: Any]
            let albumName = (albumObj?["name"] as? String) ?? ""
            let artURL = pickBestImageURL(from: (albumObj?["coverArt"] as? [String: Any])?["sources"] as? [[String: Any]])
            let durMs = ((td["trackDuration"] as? [String: Any])?["totalMilliseconds"] as? NSNumber)?.doubleValue
                ?? ((td["duration"] as? [String: Any])?["totalMilliseconds"] as? NSNumber)?.doubleValue
                ?? 0
            tracks.append(Track(
                id: "sp:\(tid)",
                title: name,
                artist: artists.isEmpty ? "未知艺人" : artists,
                album: albumName,
                duration: durMs > 0 ? durMs / 1000.0 : nil,
                artworkURL: artURL
            ))
        }
        return (tracks, rawItems.count, totalCount)
    }

    static func parseProfileJSON(_ root: [String: Any]) -> SpotifyUserProfile? {
        guard let dataObj = root["data"] as? [String: Any],
              let meObj = dataObj["me"] as? [String: Any],
              let prof = meObj["profile"] as? [String: Any] else {
            return nil
        }
        let username = (prof["username"] as? String) ?? ""
        let name = (prof["name"] as? String) ?? username
        guard !name.isEmpty else { return nil }
        let avatarURL = pickBestImageURL(from: (prof["avatar"] as? [String: Any])?["sources"] as? [[String: Any]])
        let payload: [String: Any] = [
            "id": username.isEmpty ? name : username,
            "display_name": name,
            "images": avatarURL.map { [["url": $0.absoluteString]] } ?? [],
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload) else { return nil }
        return try? JSONDecoder().decode(SpotifyUserProfile.self, from: data)
    }

    struct SearchTrackCandidate: Sendable {
        let id: String
        let name: String
        let artists: [String]
        let durationMs: Int?
    }

    static func parseSearchTracksJSON(_ root: [String: Any]) -> [SearchTrackCandidate] {
        guard let dataObj = root["data"] as? [String: Any],
              let searchObj = dataObj["searchV2"] as? [String: Any],
              let tracksObj = searchObj["tracksV2"] as? [String: Any],
              let items = tracksObj["items"] as? [[String: Any]] else {
            return []
        }
        var results: [SearchTrackCandidate] = []
        for entry in items {
            guard let td = (entry["item"] as? [String: Any])?["data"] as? [String: Any] else { continue }
            let uri = (td["uri"] as? String) ?? ""
            let id = (td["id"] as? String) ?? (uri.hasPrefix("spotify:track:") ? String(uri.dropFirst("spotify:track:".count)) : "")
            guard !id.isEmpty, let name = td["name"] as? String, !name.isEmpty else { continue }
            let artistItems = (td["artists"] as? [String: Any])?["items"] as? [[String: Any]] ?? []
            let artists = artistItems.compactMap { (($0["profile"] as? [String: Any])?["name"] as? String) ?? ($0["name"] as? String) }
            let durMs = ((td["duration"] as? [String: Any])?["totalMilliseconds"] as? NSNumber)?.intValue
            results.append(SearchTrackCandidate(id: id, name: name, artists: artists, durationMs: durMs))
        }
        return results
    }

    /// Parses Pathfinder `searchTracks` response into full `Track` + derived `SpotifyAlbum` + `SpotifyArtist` lists
    /// so user search still returns rich covers and metadata even while Spotify Web API `/search` is in HTTP 429 cooldown.
    static func parseSearchTracksAsFullTracks(_ root: [String: Any]) -> (tracks: [Track], albums: [SpotifyAlbum], artists: [SpotifyArtist]) {
        guard let dataObj = root["data"] as? [String: Any],
              let searchObj = dataObj["searchV2"] as? [String: Any],
              let tracksObj = searchObj["tracksV2"] as? [String: Any],
              let items = tracksObj["items"] as? [[String: Any]] else {
            return ([], [], [])
        }
        var tracks: [Track] = []
        var albums: [SpotifyAlbum] = []
        var artists: [SpotifyArtist] = []
        var seenAlbumIDs = Set<String>()
        var seenArtistKeys = Set<String>()

        for entry in items {
            guard let td = (entry["item"] as? [String: Any])?["data"] as? [String: Any] else { continue }
            let uri = (td["uri"] as? String) ?? ""
            let id = (td["id"] as? String) ?? (uri.hasPrefix("spotify:track:") ? String(uri.dropFirst("spotify:track:".count)) : "")
            guard !id.isEmpty, let name = td["name"] as? String, !name.isEmpty else { continue }

            let artistItems = (td["artists"] as? [String: Any])?["items"] as? [[String: Any]] ?? []
            let artistNames = artistItems.compactMap { (($0["profile"] as? [String: Any])?["name"] as? String) ?? ($0["name"] as? String) }
            let joinedArtist = artistNames.isEmpty ? "未知艺人" : artistNames.joined(separator: " / ")

            let albumObj = td["albumOfTrack"] as? [String: Any]
            let albumName = (albumObj?["name"] as? String) ?? ""
            let albumURI = (albumObj?["uri"] as? String) ?? ""
            let albumID = (albumObj?["id"] as? String) ?? (albumURI.hasPrefix("spotify:album:") ? String(albumURI.dropFirst("spotify:album:".count)) : "")
            let coverSources = (albumObj?["coverArt"] as? [String: Any])?["sources"] as? [[String: Any]]
            let artworkURL = pickBestImageURL(from: coverSources)

            let durMs = ((td["duration"] as? [String: Any])?["totalMilliseconds"] as? NSNumber)?.intValue
            let durationSec = durMs.map { Double($0) / 1000.0 }

            tracks.append(
                Track(
                    id: "spotify:\(id)",
                    title: name,
                    artist: joinedArtist,
                    album: albumName,
                    duration: durationSec,
                    artworkURL: artworkURL,
                    spotifyID: id,
                    spotifyAlbumID: albumID.isEmpty ? nil : albumID
                )
            )

            if !albumID.isEmpty, !albumName.isEmpty, seenAlbumIDs.insert(albumID).inserted {
                let spImages: [SpotifyImage]? = artworkURL.map { [SpotifyImage(url: $0.absoluteString)] }
                let spArtists: [SpotifyArtist]? = artistNames.map { SpotifyArtist(id: "", name: $0, images: nil) }
                albums.append(
                    SpotifyAlbum(
                        id: albumID,
                        name: albumName,
                        images: spImages,
                        artists: spArtists,
                        releaseDate: nil,
                        totalTracks: nil
                    )
                )
            }

            for aItem in artistItems {
                let aName = ((aItem["profile"] as? [String: Any])?["name"] as? String) ?? (aItem["name"] as? String) ?? ""
                let aURI = (aItem["uri"] as? String) ?? ""
                let aID = aURI.hasPrefix("spotify:artist:") ? String(aURI.dropFirst("spotify:artist:".count)) : aName
                let key = aName.lowercased()
                guard !aName.isEmpty, seenArtistKeys.insert(key).inserted else { continue }
                let spImages: [SpotifyImage]? = artworkURL.map { [SpotifyImage(url: $0.absoluteString)] }
                artists.append(SpotifyArtist(id: aID, name: aName, images: spImages))
            }
        }
        return (tracks, albums, artists)
    }
}

// MARK: - Silent WKWebView Bridge for Spotify Web Player Bearer Token, Pathfinder v2 Home & Library (Zero-TOTP Maintenance)

@MainActor
final class SpotifyWebTokenBridge: NSObject {
    static let shared = SpotifyWebTokenBridge()

    struct WebTokenCapture: Sendable {
        let token: String
        let clientToken: String?
        let expiresAtMs: Int64?
    }

    struct WebLibraryCapture: Sendable {
        let token: String?
        let clientToken: String?
        let playlists: [SpotifyPlaylist]
    }

    struct WebHomeCapture: Sendable {
        let sections: [SpotifyNativeHomeSection]
        let token: String?
        let clientToken: String?
    }

    private var cachedBlockRuleList: WKContentRuleList?
    private static let persistentStoreID = UUID(uuidString: "9C1A7F3E-4B28-4D10-8A5C-7E6F0B2D3A41")!

    func makeSpotifyDataStore() -> WKWebsiteDataStore {
        if #available(iOS 17.0, *) {
            return WKWebsiteDataStore(forIdentifier: Self.persistentStoreID)
        }
        return .default()
    }

    func clearPersistentDataStore() {
        let store = makeSpotifyDataStore()
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        store.fetchDataRecords(ofTypes: types) { records in
            let spRecords = records.filter { $0.displayName.lowercased().contains("spotify") }
            if !spRecords.isEmpty {
                store.removeData(ofTypes: types, for: spRecords, completionHandler: {})
            }
        }
    }

    /// Compiles and caches a lightweight content rule list blocking only heavy media/fonts
    /// so Spotify's React web player boots quickly and reliably triggers Pathfinder GraphQL calls.
    private func attachNonEssentialResourceBlocker(to ucc: WKUserContentController, completion: @escaping @MainActor () -> Void) {
        if let existing = cachedBlockRuleList {
            ucc.add(existing)
            completion()
            return
        }
        let rules = """
        [
          {
            "trigger": {
              "url-filter": ".*",
              "resource-type": ["media", "font"]
            },
            "action": { "type": "block" }
          }
        ]
        """
        WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "GlassMusicSpotifyFastPathfinderV2",
            encodedContentRuleList: rules
        ) { [weak self] ruleList, _ in
            Task { @MainActor in
                if let ruleList {
                    self?.cachedBlockRuleList = ruleList
                    ucc.add(ruleList)
                }
                completion()
            }
        }
    }

    static let tokenHookScript = """
    (function() {
      if (window.__gmSpotifyHooked) return;
      window.__gmSpotifyHooked = true;
      var lastToken = '';
      var lastClientToken = '';
      var lastExpires = 0;

      function emitIfReady() {
        if (!lastToken || lastToken.length < 40) return;
        try {
          window.webkit.messageHandlers.spAuth.postMessage({
            accessToken: lastToken,
            clientToken: lastClientToken || '',
            expiresAtMs: lastExpires || (Date.now() + 3300000)
          });
        } catch (e) {}
      }

      function inspectHeaders(headers) {
        if (!headers) return;
        try {
          var auth = null;
          var ct = null;
          if (typeof headers.get === 'function') {
            auth = headers.get('Authorization') || headers.get('authorization');
            ct = headers.get('client-token') || headers.get('Client-Token');
          } else {
            auth = headers['Authorization'] || headers['authorization'];
            ct = headers['client-token'] || headers['Client-Token'];
          }
          if (ct && typeof ct === 'string' && ct.length > 10) {
            lastClientToken = ct.trim();
          }
          if (auth && typeof auth === 'string' && auth.indexOf('Bearer ') === 0) {
            var tok = auth.slice(7).trim();
            if (tok.length > 40) {
              lastToken = tok;
              emitIfReady();
            }
          }
        } catch (e) {}
      }

      var origFetch = window.fetch;
      if (typeof origFetch === 'function') {
        window.fetch = function(input, init) {
          try {
            var reqUrl = (typeof input === 'string') ? input : (input && input.url ? input.url : '');
            if (reqUrl.indexOf('spotify.com') !== -1) {
              inspectHeaders((init && init.headers) || (input && input.headers));
            }
          } catch (e) {}
          var p = origFetch.apply(this, arguments);
          try {
            var u = (typeof input === 'string') ? input : (input && input.url ? input.url : '');
            if (u.indexOf('get_access_token') !== -1 || u.indexOf('/api/token') !== -1) {
              p.then(function(res) {
                res.clone().json().then(function(data) {
                  if (data && data.accessToken && data.isAnonymous !== true) {
                    lastToken = data.accessToken;
                    lastExpires = data.accessTokenExpirationTimestampMs || (Date.now() + 3300000);
                    emitIfReady();
                  }
                }).catch(function(){});
              }).catch(function(){});
            }
          } catch (e) {}
          return p;
        };
      }

      var origSetHeader = XMLHttpRequest.prototype.setRequestHeader;
      XMLHttpRequest.prototype.setRequestHeader = function(name, value) {
        try {
          if (name && typeof value === 'string') {
            var lower = name.toLowerCase();
            if (lower === 'client-token' && value.length > 10) {
              lastClientToken = value.trim();
            } else if (lower === 'authorization' && value.indexOf('Bearer ') === 0) {
              var tok = value.slice(7).trim();
              if (tok.length > 40) {
                lastToken = tok;
                emitIfReady();
              }
            }
          }
        } catch (e) {}
        return origSetHeader.apply(this, arguments);
      };
    })();
    """

    private var webView: WKWebView?
    private var bridge: SpotifyMsgBridge?
    private var continuation: CheckedContinuation<WebTokenCapture?, Never>?
    private var timeoutTask: Task<Void, Never>?
    private var bestCapture: WebTokenCapture?

    func refreshAccessToken(usingCookieHeader cookieHeader: String, timeoutSeconds: TimeInterval = 12.0) async -> WebTokenCapture? {
        finish(with: nil)

        let cookies = Self.makeHTTPCookies(from: cookieHeader)
        guard !cookies.isEmpty else { return nil }

        return await withCheckedContinuation { cont in
            self.continuation = cont
            self.bestCapture = nil
            let config = WKWebViewConfiguration()
            config.websiteDataStore = self.makeSpotifyDataStore()
            let prefs = WKWebpagePreferences()
            prefs.preferredContentMode = .desktop
            config.defaultWebpagePreferences = prefs

            let msgBridge = SpotifyMsgBridge { [weak self] dict in
                guard let self, let token = dict["accessToken"] as? String, token.count > 40 else { return }
                let rawCT = (dict["clientToken"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let ct = (rawCT?.isEmpty == false) ? rawCT : self.bestCapture?.clientToken
                let expMs = (dict["expiresAtMs"] as? NSNumber)?.int64Value ?? self.bestCapture?.expiresAtMs
                let capture = WebTokenCapture(token: token, clientToken: ct, expiresAtMs: expMs)
                self.bestCapture = capture
                // Once we have both Bearer token and client-token (or after a short grace window), finish immediately.
                if ct != nil {
                    self.finish(with: capture)
                }
            }
            self.bridge = msgBridge

            let ucc = WKUserContentController()
            ucc.add(msgBridge, name: "spAuth")
            ucc.addUserScript(WKUserScript(
                source: Self.tokenHookScript,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false
            ))
            config.userContentController = ucc

            let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 1280, height: 800), configuration: config)
            wv.alpha = 0.01
            wv.isUserInteractionEnabled = false
            wv.customUserAgent = BilibiliAudioResolver.desktopUA
            Self.attachHiddenWebView(wv)
            self.webView = wv

            Self.injectCookies(cookies, into: config.websiteDataStore.httpCookieStore) {
                Task { @MainActor [weak wv] in
                    if let url = URL(string: "https://open.spotify.com/") {
                        wv?.load(URLRequest(url: url))
                    }
                }
            }

            timeoutTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                await MainActor.run {
                    guard let self else { return }
                    self.finish(with: self.bestCapture)
                }
            }
        }
    }

    private func finish(with result: WebTokenCapture?) {
        timeoutTask?.cancel()
        timeoutTask = nil
        bestCapture = nil
        if let wv = webView {
            wv.stopLoading()
            wv.configuration.userContentController.removeScriptMessageHandler(forName: "spAuth")
            wv.loadHTMLString("", baseURL: nil)
            wv.removeFromSuperview()
        }
        webView = nil
        bridge = nil
        if let cont = continuation {
            continuation = nil
            cont.resume(returning: result)
        }
    }

    private var homeWebView: WKWebView?
    private var homeBridge: SpotifyMsgBridge?
    private var homeContinuation: CheckedContinuation<WebHomeCapture, Never>?
    private var homeTimeoutTask: Task<Void, Never>?

    private var libraryWebView: WKWebView?
    private var libraryBridge: SpotifyMsgBridge?
    private var libraryContinuation: CheckedContinuation<WebLibraryCapture, Never>?
    private var libraryTimeoutTask: Task<Void, Never>?
    private var latestLibToken: String?
    private var latestLibClientToken: String?

    private var playlistWebView: WKWebView?
    private var playlistBridge: SpotifyMsgBridge?
    private var playlistContinuation: CheckedContinuation<[Track], Never>?
    private var playlistTimeoutTask: Task<Void, Never>?
    private var likedWebView: WKWebView?
    private var likedBridge: SpotifyMsgBridge?
    private var likedContinuation: CheckedContinuation<[Track], Never>?
    private var likedTimeoutTask: Task<Void, Never>?

    /// Intercepts both Pathfinder v1 (GET) and Pathfinder v2 (POST JSON) responses for Home & LibraryV3.
    private static let pathfinderHookScript = """
    (function() {
      if (window.__gmSpotifyPathfinderHooked) return;
      window.__gmSpotifyPathfinderHooked = true;
      var homeSent = false;
      var libSent = false;
      var playlistSent = false;
      var likedSent = false;
      var lastToken = '';
      var lastClientToken = '';

      function extractSections(json) {
        try {
          var home = (json && json.data && json.data.home) || (json && json.data && json.data.browseStart);
          var container = home && (home.sectionContainer || home.sections);
          var rawSections = (container && container.sections && container.sections.items) || (container && container.items) || [];
          if (!Array.isArray(rawSections) || rawSections.length === 0) return null;
          var out = [];
          for (var i = 0; i < rawSections.length; i++) {
            var sec = rawSections[i];
            if (!sec) continue;
            var secTitle = (sec.data && sec.data.title && (sec.data.title.transformedLabel || sec.data.title.text)) || '';
            var secType = (sec.data && sec.data.__typename) || '';
            var rawItems = (sec.sectionItems && sec.sectionItems.items) || [];
            if (!Array.isArray(rawItems) || rawItems.length === 0) continue;
            var isShortcut = (secType === 'HomeShortsSectionData') || (!secTitle && i === 0 && rawItems.length <= 8);
            var items = [];
            for (var j = 0; j < rawItems.length; j++) {
              var entry = rawItems[j];
              var content = entry && entry.content && entry.content.data;
              if (content && content.data && !content.uri) {
                content = content.data;
              }
              if (!content) continue;
              var uri = content.uri || entry.uri || '';
              var parts = uri.split(':');
              var kind = parts.length >= 3 ? parts[1] : '';
              var spId = parts.length >= 3 ? parts[2] : '';
              if (!spId) continue;
              var title = content.name || (content.profile && content.profile.name) || '';
              if (!title) continue;
              var subtitle = '';
              if (content.description) {
                subtitle = String(content.description).replace(/<[^>]+>/g, '');
              } else if (content.artists && Array.isArray(content.artists.items)) {
                subtitle = content.artists.items.map(function(a) { return (a.profile && a.profile.name) || a.name || ''; }).filter(Boolean).join(', ');
              } else if (content.ownerV2 && content.ownerV2.data && content.ownerV2.data.name) {
                subtitle = content.ownerV2.data.name;
              }
              var art = '';
              var imgSources = (content.images && content.images.items && content.images.items[0] && content.images.items[0].sources)
                || (content.coverArt && content.coverArt.sources)
                || (content.albumOfTrack && content.albumOfTrack.coverArt && content.albumOfTrack.coverArt.sources)
                || (content.visuals && content.visuals.avatarImage && content.visuals.avatarImage.sources)
                || [];
              if (Array.isArray(imgSources) && imgSources.length > 0) {
                art = imgSources[0].url || '';
              }
              if (kind === 'playlist' || kind === 'album' || kind === 'artist' || kind === 'track') {
                items.push({ id: uri, spotifyID: spId, kind: kind, title: title, subtitle: subtitle, artworkURL: art });
              }
            }
            if (items.length > 0) {
              out.push({ id: sec.uri || ('sec_' + i), title: secTitle || (isShortcut ? '快捷入口' : 'Spotify 推荐'), isShortcut: !!isShortcut, items: items });
            }
          }
          return out.length > 0 ? out : null;
        } catch (e) { return null; }
      }

      function extractLibraryPlaylists(json) {
        try {
          var lib = json && json.data && json.data.me && (json.data.me.libraryV3 || json.data.me.library);
          var rawItems = (lib && lib.items) || [];
          if (!Array.isArray(rawItems) || rawItems.length === 0) return null;
          var playlists = [];
          var seen = {};
          for (var i = 0; i < rawItems.length; i++) {
            var entry = rawItems[i];
            var node = (entry && entry.item && entry.item.data) || (entry && entry.data) || entry;
            if (!node) continue;
            var uri = node.uri || (entry && entry.item && entry.item._uri) || '';
            if (uri.indexOf('spotify:playlist:') !== 0) continue;
            var pid = uri.split(':')[2] || '';
            if (!pid || seen[pid]) continue;
            seen[pid] = true;
            var name = node.name || '';
            if (!name) continue;
            var art = '';
            var imgSources = (node.images && node.images.items && node.images.items[0] && node.images.items[0].sources)
              || (node.coverArt && node.coverArt.sources) || [];
            if (Array.isArray(imgSources) && imgSources.length > 0) {
              art = imgSources[0].url || '';
            }
            playlists.push({
              id: pid,
              name: name,
              description: node.description || '',
              artworkURL: art
            });
          }
          return playlists.length > 0 ? playlists : null;
        } catch (e) { return null; }
      }

      function extractPlaylistTracks(json) {
        try {
          var pl = json && json.data && (json.data.playlistV2 || json.data.playlist);
          var content = pl && pl.content;
          var rawItems = (content && content.items) || [];
          if (!Array.isArray(rawItems) || rawItems.length === 0) return null;
          var tracks = [];
          var seen = {};
          for (var i = 0; i < rawItems.length; i++) {
            var entry = rawItems[i];
            var td = entry && entry.itemV2 && entry.itemV2.data;
            if (!td) continue;
            var uri = td.uri || '';
            if (uri.indexOf('spotify:track:') !== 0) continue;
            var tid = uri.split(':')[2] || '';
            var name = td.name || '';
            if (!tid || !name || seen[tid]) continue;
            seen[tid] = true;
            var artists = (td.artists && Array.isArray(td.artists.items))
              ? td.artists.items.map(function(a) { return (a.profile && a.profile.name) || a.name || ''; }).filter(Boolean).join(', ')
              : '';
            var albumObj = td.albumOfTrack || {};
            var albumName = albumObj.name || '';
            var art = '';
            var sources = (albumObj.coverArt && albumObj.coverArt.sources) || [];
            if (Array.isArray(sources) && sources.length > 0) {
              art = sources[0].url || '';
            }
            var durMs = (td.trackDuration && td.trackDuration.totalMilliseconds) || (td.duration && td.duration.totalMilliseconds) || 0;
            tracks.push({
              id: tid,
              title: name,
              artist: artists,
              album: albumName,
              durationMs: durMs,
              artworkURL: art
            });
          }
          return tracks.length > 0 ? tracks : null;
        } catch (e) { return null; }
      }

      function extractLikedTracks(json) {
        try {
          var lib = json && json.data && json.data.me && json.data.me.library;
          var rawItems = (lib && lib.tracks && lib.tracks.items) || [];
          if (!Array.isArray(rawItems) || rawItems.length === 0) return null;
          var tracks = [];
          var seen = {};
          for (var i = 0; i < rawItems.length; i++) {
            var entry = rawItems[i];
            var td = entry && entry.track && entry.track.data;
            if (!td) continue;
            var uri = (entry.track && entry.track._uri) || td.uri || '';
            if (uri.indexOf('spotify:track:') !== 0) continue;
            var tid = uri.split(':')[2] || '';
            var name = td.name || '';
            if (!tid || !name || seen[tid]) continue;
            seen[tid] = true;
            var artists = (td.artists && Array.isArray(td.artists.items))
              ? td.artists.items.map(function(a) { return (a.profile && a.profile.name) || a.name || ''; }).filter(Boolean).join(', ')
              : '';
            var albumObj = td.albumOfTrack || {};
            var albumName = albumObj.name || '';
            var art = '';
            var sources = (albumObj.coverArt && albumObj.coverArt.sources) || [];
            if (Array.isArray(sources) && sources.length > 0) {
              art = sources[0].url || '';
            }
            var durMs = (td.duration && td.duration.totalMilliseconds) || (td.trackDuration && td.trackDuration.totalMilliseconds) || 0;
            tracks.push({
              id: tid,
              title: name,
              artist: artists,
              album: albumName,
              durationMs: durMs,
              artworkURL: art
            });
          }
          return tracks.length > 0 ? tracks : null;
        } catch (e) { return null; }
      }

      var origFetch = window.fetch;
      if (typeof origFetch === 'function') {
        window.fetch = function(input, init) {
          try {
            var headers = (init && init.headers) || (input && input.headers);
            if (headers) {
              var auth = typeof headers.get === 'function' ? (headers.get('Authorization') || headers.get('authorization')) : (headers['Authorization'] || headers['authorization']);
              var ct = typeof headers.get === 'function' ? (headers.get('client-token') || headers.get('Client-Token')) : (headers['client-token'] || headers['Client-Token']);
              if (auth && auth.indexOf('Bearer ') === 0) lastToken = auth.slice(7).trim();
              if (ct && ct.length > 10) lastClientToken = ct.trim();
            }
          } catch (e) {}

          var p = origFetch.apply(this, arguments);
          try {
            var u = (typeof input === 'string') ? input : (input && input.url ? input.url : '');
            var reqBody = (init && typeof init.body === 'string') ? init.body : '';
            if (u.indexOf('api-partner.spotify.com/pathfinder') !== -1) {
              var capturedOp = '';
              var capturedHash = '';
              try {
                if (reqBody && reqBody.indexOf('persistedQuery') !== -1) {
                  var parsedReq = JSON.parse(reqBody);
                  capturedOp = parsedReq.operationName || '';
                  capturedHash = (parsedReq.extensions && parsedReq.extensions.persistedQuery && parsedReq.extensions.persistedQuery.sha256Hash) || '';
                }
              } catch (e) {}
              p.then(function(res) {
                res.clone().json().then(function(data) {
                  if (!homeSent && window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.spHome) {
                    var sections = extractSections(data);
                    if (sections && sections.length > 0) {
                      homeSent = true;
                      window.webkit.messageHandlers.spHome.postMessage({
                        sections: sections,
                        accessToken: lastToken,
                        clientToken: lastClientToken,
                        homeURL: u,
                        homeBody: reqBody,
                        operationName: capturedOp,
                        sha256Hash: capturedHash
                      });
                    }
                  }
                  if (!libSent && window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.spLibrary) {
                    var pls = extractLibraryPlaylists(data);
                    if (pls && pls.length > 0) {
                      libSent = true;
                      window.webkit.messageHandlers.spLibrary.postMessage({
                        playlists: pls,
                        accessToken: lastToken,
                        clientToken: lastClientToken,
                        operationName: capturedOp,
                        sha256Hash: capturedHash
                      });
                    }
                  }
                  if (!playlistSent && window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.spPlaylist) {
                    var trks = extractPlaylistTracks(data);
                    if (trks && trks.length > 0) {
                      playlistSent = true;
                      window.webkit.messageHandlers.spPlaylist.postMessage({
                        tracks: trks,
                        operationName: capturedOp,
                        sha256Hash: capturedHash
                      });
                    }
                  }
                  if (!likedSent && window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.spLikedTracks) {
                    var lks = extractLikedTracks(data);
                    if (lks && lks.length > 0) {
                      likedSent = true;
                      window.webkit.messageHandlers.spLikedTracks.postMessage({
                        tracks: lks,
                        operationName: capturedOp,
                        sha256Hash: capturedHash
                      });
                    }
                  }
                }).catch(function(){});
              }).catch(function(){});
            }
          } catch (e) {}
          return p;
        };
      }
    })();
    """

    func fetchNativeHomeSections(usingCookieHeader cookieHeader: String?, timeoutSeconds: TimeInterval = 14.0) async -> [SpotifyNativeHomeSection] {
        await fetchNativeHomeCapture(usingCookieHeader: cookieHeader, timeoutSeconds: timeoutSeconds).sections
    }

    // MARK: - Spotube-Style Direct Pathfinder Home POST (Sub-Second, Zero IndexedDB Staleness)

    nonisolated private static let pathfinderHomeURLKey = "GlassMusic.spotifyPathfinderHomeURL.v1"
    nonisolated private static let pathfinderHomeBodyKey = "GlassMusic.spotifyPathfinderHomeBody.v1"

    nonisolated static func savePathfinderHomeTemplate(url: String, body: String) {
        UserDefaults.standard.set(url, forKey: pathfinderHomeURLKey)
        UserDefaults.standard.set(body, forKey: pathfinderHomeBodyKey)
    }

    nonisolated static func fetchDirectPathfinderHome(
        accessToken: String,
        clientToken: String?,
        cookieHeader: String? = nil
    ) async -> [SpotifyNativeHomeSection] {
        guard let urlStr = UserDefaults.standard.string(forKey: pathfinderHomeURLKey),
              let bodyStr = UserDefaults.standard.string(forKey: pathfinderHomeBodyKey),
              let url = URL(string: urlStr),
              !bodyStr.isEmpty else {
            return []
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 8
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        if let ct = clientToken, !ct.isEmpty {
            request.setValue(ct, forHTTPHeaderField: "client-token")
        }
        if let cookieHeader, !cookieHeader.isEmpty {
            request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        }
        request.setValue("application/json;charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("zh-CN,zh-Hans;q=0.9,zh-TW;q=0.8", forHTTPHeaderField: "Accept-Language")
        request.setValue("no-cache, no-store", forHTTPHeaderField: "Cache-Control")
        request.setValue("WebPlayer", forHTTPHeaderField: "app-platform")
        request.setValue("https://open.spotify.com", forHTTPHeaderField: "Origin")
        request.setValue("https://open.spotify.com/", forHTTPHeaderField: "Referer")
        request.setValue(BilibiliAudioResolver.desktopUA, forHTTPHeaderField: "User-Agent")
        request.httpBody = Data(bodyStr.utf8)

        guard let (data, resp) = try? await URLSession.shared.data(for: request),
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return []
        }
        return SpotifyPathfinder.parseHomeJSON(root)
    }

    nonisolated private static func parseDirectPathfinderHomeJSON(_ root: [String: Any]) -> [SpotifyNativeHomeSection] {
        guard let dataObj = root["data"] as? [String: Any],
              let homeObj = dataObj["home"] as? [String: Any],
              let sc = homeObj["sectionContainer"] as? [String: Any],
              let sectionsObj = sc["sections"] as? [String: Any],
              let rawItems = sectionsObj["items"] as? [[String: Any]] else {
            return []
        }
        var result: [SpotifyNativeHomeSection] = []
        for (idx, sec) in rawItems.enumerated() {
            let secData = sec["data"] as? [String: Any] ?? [:]
            let titleObj = secData["title"] as? [String: Any]
            let title = (titleObj?["transformedLabel"] as? String)
                ?? (titleObj?["text"] as? String)
                ?? (idx == 0 ? "快捷入口" : "")
            let sectionItemsObj = sec["sectionItems"] as? [String: Any]
            let entries = sectionItemsObj?["items"] as? [[String: Any]] ?? []
            var cards: [SpotifyNativeHomeItem] = []
            for entry in entries {
                let content = entry["content"] as? [String: Any]
                guard let d = content?["data"] as? [String: Any] else { continue }
                let uri = (entry["uri"] as? String) ?? (d["uri"] as? String) ?? ""
                guard !uri.isEmpty else { continue }
                let kind: SpotifyNativeHomeItem.Kind
                let name: String
                let subtitle: String
                var artworkStr: String?

                if uri.hasPrefix("spotify:playlist:") {
                    kind = .playlist
                    name = (d["name"] as? String) ?? ""
                    let desc = (d["description"] as? String) ?? ""
                    let owner = ((d["ownerV2"] as? [String: Any])?["data"] as? [String: Any])?["name"] as? String ?? ""
                    subtitle = !desc.isEmpty ? desc : owner
                    if let imgs = (d["images"] as? [String: Any])?["items"] as? [[String: Any]],
                       let sources = imgs.first?["sources"] as? [[String: Any]] {
                        artworkStr = sources.first?["url"] as? String
                    }
                } else if uri.hasPrefix("spotify:album:") {
                    kind = .album
                    name = (d["name"] as? String) ?? ""
                    let artists = ((d["artists"] as? [String: Any])?["items"] as? [[String: Any]] ?? [])
                        .compactMap { ($0["profile"] as? [String: Any])?["name"] as? String }
                        .joined(separator: ", ")
                    subtitle = artists
                    if let sources = (d["coverArt"] as? [String: Any])?["sources"] as? [[String: Any]] {
                        artworkStr = sources.first?["url"] as? String
                    }
                } else if uri.hasPrefix("spotify:artist:") {
                    kind = .artist
                    name = ((d["profile"] as? [String: Any])?["name"] as? String) ?? (d["name"] as? String) ?? ""
                    subtitle = "艺人"
                    if let sources = ((d["visuals"] as? [String: Any])?["avatarImage"] as? [String: Any])?["sources"] as? [[String: Any]] {
                        artworkStr = sources.first?["url"] as? String
                    }
                } else {
                    continue
                }
                guard !name.isEmpty else { continue }
                let parts = uri.split(separator: ":")
                let itemID = parts.count >= 3 ? String(parts[2]) : uri
                cards.append(SpotifyNativeHomeItem(
                    id: "\(uri)#\(cards.count)",
                    spotifyID: itemID,
                    kind: kind,
                    title: TextDisplayConverter.display(name),
                    subtitle: TextDisplayConverter.display(subtitle),
                    artworkURL: artworkStr.flatMap { URL(string: $0) }
                ))
            }
            if !cards.isEmpty {
                let secURI = (sec["uri"] as? String) ?? "section-\(idx)"
                result.append(SpotifyNativeHomeSection(
                    id: "\(secURI)#\(idx)",
                    title: title.isEmpty ? "为你推荐" : TextDisplayConverter.display(title),
                    items: cards,
                    isShortcut: idx == 0 && cards.count <= 8
                ))
            }
        }
        return SpotifyNativeHomeSection.normalize(result)
    }

    func fetchNativeHomeCapture(usingCookieHeader cookieHeader: String?, timeoutSeconds: TimeInterval = 12.0, forceRefresh: Bool = false) async -> WebHomeCapture {
        finishHome(with: WebHomeCapture(sections: [], token: nil, clientToken: nil))

        return await withCheckedContinuation { cont in
            self.homeContinuation = cont
            let config = WKWebViewConfiguration()
            config.websiteDataStore = self.makeSpotifyDataStore()
            let prefs = WKWebpagePreferences()
            prefs.preferredContentMode = .desktop
            config.defaultWebpagePreferences = prefs

            let msgBridge = SpotifyMsgBridge { [weak self] dict in
                guard let self, let rawSections = dict["sections"] as? [[String: Any]] else { return }
                let parsed = Self.parseHomeSections(rawSections)
                let tok = (dict["accessToken"] as? String).flatMap { $0.count > 40 ? $0 : nil }
                let ct = (dict["clientToken"] as? String).flatMap { $0.count > 10 ? $0 : nil }
                if let homeURL = dict["homeURL"] as? String, !homeURL.isEmpty,
                   let homeBody = dict["homeBody"] as? String, homeBody.contains("persistedQuery") {
                    Self.savePathfinderHomeTemplate(url: homeURL, body: homeBody)
                }
                if let op = dict["operationName"] as? String, !op.isEmpty,
                   let hash = dict["sha256Hash"] as? String, hash.count == 64 {
                    SpotifyPathfinder.saveCapturedHash(hash, for: op)
                }
                if !parsed.isEmpty {
                    self.finishHome(with: WebHomeCapture(sections: parsed, token: tok, clientToken: ct))
                }
            }
            self.homeBridge = msgBridge

            let ucc = WKUserContentController()
            ucc.add(msgBridge, name: "spHome")
            ucc.addUserScript(WKUserScript(
                source: Self.pathfinderHookScript,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false
            ))
            config.userContentController = ucc

            let startWebView: @MainActor () -> Void = { [weak self] in
                guard let self, self.homeContinuation != nil else { return }
                let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 1280, height: 800), configuration: config)
                wv.alpha = 0.01
                wv.isUserInteractionEnabled = false
                wv.customUserAgent = BilibiliAudioResolver.desktopUA
                wv.navigationDelegate = self
                Self.attachHiddenWebView(wv)
                self.homeWebView = wv

                let loadHome: @MainActor @Sendable () -> Void = { [weak wv] in
                    if let url = URL(string: "https://open.spotify.com/") {
                        let req = URLRequest(
                            url: url,
                            cachePolicy: .reloadIgnoringLocalCacheData,
                            timeoutInterval: timeoutSeconds
                        )
                        wv?.load(req)
                    }
                }

                let injectAndLoad: @MainActor @Sendable () -> Void = {
                    if let header = cookieHeader, !header.isEmpty {
                        let cookies = Self.makeHTTPCookies(from: header)
                        if !cookies.isEmpty {
                            Self.injectCookies(cookies, into: config.websiteDataStore.httpCookieStore) {
                                Task { @MainActor in loadHome() }
                            }
                        } else {
                            loadHome()
                        }
                    } else {
                        loadHome()
                    }
                }

                if forceRefresh {
                    // Purge HTTP/Fetch/ServiceWorker AND IndexedDB cache (Spotify Web stores stale Home state in IndexedDB;
                    // auth cookies are re-injected right after via injectAndLoad).
                    let cacheTypes: Set<String> = [
                        WKWebsiteDataTypeDiskCache,
                        WKWebsiteDataTypeMemoryCache,
                        WKWebsiteDataTypeFetchCache,
                        WKWebsiteDataTypeServiceWorkerRegistrations,
                        WKWebsiteDataTypeIndexedDBDatabases
                    ]
                    config.websiteDataStore.removeData(ofTypes: cacheTypes, modifiedSince: .distantPast) {
                        Task { @MainActor in injectAndLoad() }
                    }
                } else {
                    injectAndLoad()
                }
            }

            self.attachNonEssentialResourceBlocker(to: ucc) {
                startWebView()
            }

            homeTimeoutTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                await MainActor.run {
                    self?.finishHome(with: WebHomeCapture(sections: [], token: nil, clientToken: nil))
                }
            }
        }
    }

    /// Spotube-style Pathfinder v2 `libraryV3` interceptor to fetch the signed-in user's playlists
    /// even when `api.spotify.com/v1/me/playlists` rejects Web Player tokens.
    func fetchLibraryPlaylists(usingCookieHeader cookieHeader: String, timeoutSeconds: TimeInterval = 14.0) async -> WebLibraryCapture {
        finishLibrary(with: WebLibraryCapture(token: nil, clientToken: nil, playlists: []))

        let cookies = Self.makeHTTPCookies(from: cookieHeader)
        guard !cookies.isEmpty else {
            return WebLibraryCapture(token: nil, clientToken: nil, playlists: [])
        }

        return await withCheckedContinuation { cont in
            self.libraryContinuation = cont
            self.latestLibToken = nil
            self.latestLibClientToken = nil
            let config = WKWebViewConfiguration()
            config.websiteDataStore = self.makeSpotifyDataStore()
            let prefs = WKWebpagePreferences()
            prefs.preferredContentMode = .desktop
            config.defaultWebpagePreferences = prefs

            let msgBridge = SpotifyMsgBridge { [weak self] dict in
                guard let self else { return }
                if let tok = dict["accessToken"] as? String, tok.count > 40 {
                    self.latestLibToken = tok
                }
                if let ct = dict["clientToken"] as? String, ct.count > 10 {
                    self.latestLibClientToken = ct
                }
                if let op = dict["operationName"] as? String, !op.isEmpty,
                   let hash = dict["sha256Hash"] as? String, hash.count == 64 {
                    SpotifyPathfinder.saveCapturedHash(hash, for: op)
                }
                guard let rawPls = dict["playlists"] as? [[String: Any]] else { return }
                let parsed: [SpotifyPlaylist] = rawPls.compactMap { item -> SpotifyPlaylist? in
                    guard let id = item["id"] as? String, !id.isEmpty,
                          let name = item["name"] as? String, !name.isEmpty else { return nil }
                    let desc = item["description"] as? String
                    let art = item["artworkURL"] as? String
                    let imgs: [SpotifyImage]? = (art?.isEmpty == false) ? [SpotifyImage(url: art!)] : nil
                    return SpotifyPlaylist(id: id, name: name, description: desc, images: imgs, trackCount: nil)
                }
                if !parsed.isEmpty {
                    self.finishLibrary(with: WebLibraryCapture(
                        token: self.latestLibToken,
                        clientToken: self.latestLibClientToken,
                        playlists: parsed
                    ))
                }
            }
            self.libraryBridge = msgBridge

            let ucc = WKUserContentController()
            ucc.add(msgBridge, name: "spLibrary")
            ucc.addUserScript(WKUserScript(
                source: Self.pathfinderHookScript,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false
            ))
            config.userContentController = ucc

            let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 1280, height: 800), configuration: config)
            wv.alpha = 0.01
            wv.isUserInteractionEnabled = false
            wv.customUserAgent = BilibiliAudioResolver.desktopUA
            wv.navigationDelegate = self
            Self.attachHiddenWebView(wv)
            self.libraryWebView = wv

            Self.injectCookies(cookies, into: config.websiteDataStore.httpCookieStore) {
                Task { @MainActor [weak wv] in
                    if let url = URL(string: "https://open.spotify.com/") {
                        wv?.load(URLRequest(url: url))
                    }
                }
            }

            libraryTimeoutTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                await MainActor.run {
                    guard let self else { return }
                    self.finishLibrary(with: WebLibraryCapture(
                        token: self.latestLibToken,
                        clientToken: self.latestLibClientToken,
                        playlists: []
                    ))
                }
            }
        }
    }

    private func finishHome(with result: WebHomeCapture) {
        homeTimeoutTask?.cancel()
        homeTimeoutTask = nil
        if let wv = homeWebView {
            wv.stopLoading()
            wv.navigationDelegate = nil
            wv.configuration.userContentController.removeScriptMessageHandler(forName: "spHome")
            wv.loadHTMLString("", baseURL: nil)
            wv.removeFromSuperview()
        }
        homeWebView = nil
        homeBridge = nil
        if let cont = homeContinuation {
            homeContinuation = nil
            cont.resume(returning: result)
        }
    }

    private func finishLibrary(with result: WebLibraryCapture) {
        libraryTimeoutTask?.cancel()
        libraryTimeoutTask = nil
        if let wv = libraryWebView {
            wv.stopLoading()
            wv.navigationDelegate = nil
            wv.configuration.userContentController.removeScriptMessageHandler(forName: "spLibrary")
            wv.loadHTMLString("", baseURL: nil)
            wv.removeFromSuperview()
        }
        libraryWebView = nil
        libraryBridge = nil
        if let cont = libraryContinuation {
            libraryContinuation = nil
            cont.resume(returning: result)
        }
    }

    /// Intercepts Spotify Pathfinder `playlistV2` response for algorithmic/personalized playlists
    /// (Daily Mix / 每日推荐 / Discover Weekly) that return 404 on public Web API.
    func fetchPlaylistTracks(playlistID: String, usingCookieHeader cookieHeader: String?, timeoutSeconds: TimeInterval = 14.0) async -> [Track] {
        finishPlaylist(with: [])

        return await withCheckedContinuation { cont in
            self.playlistContinuation = cont
            let config = WKWebViewConfiguration()
            config.websiteDataStore = self.makeSpotifyDataStore()
            let prefs = WKWebpagePreferences()
            prefs.preferredContentMode = .desktop
            config.defaultWebpagePreferences = prefs

            let msgBridge = SpotifyMsgBridge { [weak self] dict in
                guard let self, let rawTracks = dict["tracks"] as? [[String: Any]] else { return }
                let parsed: [Track] = rawTracks.compactMap { item in
                    guard let tid = item["id"] as? String, !tid.isEmpty,
                          let title = item["title"] as? String, !title.isEmpty else { return nil }
                    let artist = (item["artist"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let album = item["album"] as? String ?? ""
                    let artStr = item["artworkURL"] as? String ?? ""
                    let durMs = (item["durationMs"] as? NSNumber)?.doubleValue ?? 0
                    return Track(
                        id: "sp:\(tid)",
                        title: title,
                        artist: artist.isEmpty ? "未知艺人" : artist,
                        album: album,
                        duration: durMs > 0 ? durMs / 1000.0 : nil,
                        artworkURL: artStr.isEmpty ? nil : URL(string: artStr)
                    )
                }
                if !parsed.isEmpty {
                    self.finishPlaylist(with: parsed)
                }
            }
            self.playlistBridge = msgBridge

            let ucc = WKUserContentController()
            ucc.add(msgBridge, name: "spPlaylist")
            ucc.addUserScript(WKUserScript(
                source: Self.pathfinderHookScript,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false
            ))
            config.userContentController = ucc

            let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 1280, height: 800), configuration: config)
            wv.alpha = 0.01
            wv.isUserInteractionEnabled = false
            wv.customUserAgent = BilibiliAudioResolver.desktopUA
            Self.attachHiddenWebView(wv)
            self.playlistWebView = wv

            let loadPlaylist: @MainActor () -> Void = { [weak wv] in
                if let url = URL(string: "https://open.spotify.com/playlist/\(playlistID)") {
                    wv?.load(URLRequest(url: url))
                }
            }

            if let header = cookieHeader, !header.isEmpty {
                let cookies = Self.makeHTTPCookies(from: header)
                if !cookies.isEmpty {
                    Self.injectCookies(cookies, into: config.websiteDataStore.httpCookieStore) {
                        Task { @MainActor in loadPlaylist() }
                    }
                } else {
                    loadPlaylist()
                }
            } else {
                loadPlaylist()
            }

            playlistTimeoutTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                await MainActor.run {
                    self?.finishPlaylist(with: [])
                }
            }
        }
    }

    private func finishPlaylist(with result: [Track]) {
        playlistTimeoutTask?.cancel()
        playlistTimeoutTask = nil
        if let wv = playlistWebView {
            wv.stopLoading()
            wv.configuration.userContentController.removeScriptMessageHandler(forName: "spPlaylist")
            wv.loadHTMLString("", baseURL: nil)
            wv.removeFromSuperview()
        }
        playlistWebView = nil
        playlistBridge = nil
        if let cont = playlistContinuation {
            playlistContinuation = nil
            cont.resume(returning: result)
        }
    }

    /// Intercepts Spotify Pathfinder `fetchLibraryTracks` response from `open.spotify.com/collection/tracks`
    /// as a last-resort fallback if both Direct Pathfinder v2 and Web API fail.
    func fetchLikedTracks(usingCookieHeader cookieHeader: String, timeoutSeconds: TimeInterval = 10.0, forceRefresh: Bool = false) async -> [Track] {
        finishLiked(with: [])
        let cookies = Self.makeHTTPCookies(from: cookieHeader)
        guard !cookies.isEmpty else { return [] }

        return await withCheckedContinuation { cont in
            self.likedContinuation = cont
            let config = WKWebViewConfiguration()
            config.websiteDataStore = self.makeSpotifyDataStore()
            let prefs = WKWebpagePreferences()
            prefs.preferredContentMode = .desktop
            config.defaultWebpagePreferences = prefs

            let msgBridge = SpotifyMsgBridge { [weak self] dict in
                guard let self else { return }
                if let op = dict["operationName"] as? String, !op.isEmpty,
                   let hash = dict["sha256Hash"] as? String, hash.count == 64 {
                    SpotifyPathfinder.saveCapturedHash(hash, for: op)
                }
                guard let rawTracks = dict["tracks"] as? [[String: Any]] else { return }
                let parsed: [Track] = rawTracks.compactMap { item in
                    guard let tid = item["id"] as? String, !tid.isEmpty,
                          let title = item["title"] as? String, !title.isEmpty else { return nil }
                    let artist = (item["artist"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let album = item["album"] as? String ?? ""
                    let artStr = item["artworkURL"] as? String ?? ""
                    let durMs = (item["durationMs"] as? NSNumber)?.doubleValue ?? 0
                    return Track(
                        id: "sp:\(tid)",
                        title: title,
                        artist: artist.isEmpty ? "未知艺人" : artist,
                        album: album,
                        duration: durMs > 0 ? durMs / 1000.0 : nil,
                        artworkURL: artStr.isEmpty ? nil : URL(string: artStr)
                    )
                }
                if !parsed.isEmpty {
                    self.finishLiked(with: parsed)
                }
            }
            self.likedBridge = msgBridge

            let ucc = WKUserContentController()
            ucc.add(msgBridge, name: "spLikedTracks")
            ucc.addUserScript(WKUserScript(
                source: Self.pathfinderHookScript,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false
            ))
            config.userContentController = ucc

            let startWebView: @MainActor () -> Void = { [weak self] in
                guard let self, self.likedContinuation != nil else { return }
                let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 1280, height: 800), configuration: config)
                wv.alpha = 0.01
                wv.isUserInteractionEnabled = false
                wv.customUserAgent = BilibiliAudioResolver.desktopUA
                Self.attachHiddenWebView(wv)
                self.likedWebView = wv

                let loadLiked: @MainActor @Sendable () -> Void = { [weak wv] in
                    if let url = URL(string: "https://open.spotify.com/collection/tracks") {
                        wv?.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeoutSeconds))
                    }
                }
                let injectAndLoad: @MainActor @Sendable () -> Void = {
                    Self.injectCookies(cookies, into: config.websiteDataStore.httpCookieStore) {
                        Task { @MainActor in loadLiked() }
                    }
                }
                if forceRefresh {
                    let cacheTypes: Set<String> = [
                        WKWebsiteDataTypeDiskCache,
                        WKWebsiteDataTypeMemoryCache,
                        WKWebsiteDataTypeFetchCache,
                        WKWebsiteDataTypeIndexedDBDatabases,
                    ]
                    config.websiteDataStore.removeData(ofTypes: cacheTypes, modifiedSince: .distantPast) {
                        Task { @MainActor in injectAndLoad() }
                    }
                } else {
                    injectAndLoad()
                }
            }

            self.attachNonEssentialResourceBlocker(to: ucc) {
                startWebView()
            }

            likedTimeoutTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                await MainActor.run {
                    self?.finishLiked(with: [])
                }
            }
        }
    }

    private func finishLiked(with result: [Track]) {
        likedTimeoutTask?.cancel()
        likedTimeoutTask = nil
        if let wv = likedWebView {
            wv.stopLoading()
            wv.configuration.userContentController.removeScriptMessageHandler(forName: "spLikedTracks")
            wv.loadHTMLString("", baseURL: nil)
            wv.removeFromSuperview()
        }
        likedWebView = nil
        likedBridge = nil
        if let cont = likedContinuation {
            likedContinuation = nil
            cont.resume(returning: result)
        }
    }

    private static func parseHomeSections(_ raw: [[String: Any]]) -> [SpotifyNativeHomeSection] {
        var result: [SpotifyNativeHomeSection] = []
        for sec in raw {
            let secID = sec["id"] as? String ?? UUID().uuidString
            let title = (sec["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard let rawItems = sec["items"] as? [[String: Any]] else { continue }
            let items: [SpotifyNativeHomeItem] = rawItems.compactMap { dict in
                guard let id = dict["id"] as? String,
                      let spID = dict["spotifyID"] as? String,
                      let kindRaw = dict["kind"] as? String,
                      let kind = SpotifyNativeHomeItem.Kind(rawValue: kindRaw),
                      let itemTitle = dict["title"] as? String, !itemTitle.isEmpty else {
                    return nil
                }
                let subtitle = dict["subtitle"] as? String ?? ""
                let artStr = dict["artworkURL"] as? String ?? ""
                return SpotifyNativeHomeItem(
                    id: id,
                    spotifyID: spID,
                    kind: kind,
                    title: itemTitle,
                    subtitle: subtitle,
                    artworkURL: artStr.isEmpty ? nil : URL(string: artStr)
                )
            }
            if !items.isEmpty {
                let isShortcut = (sec["isShortcut"] as? Bool) ?? false
                result.append(SpotifyNativeHomeSection(
                    id: secID,
                    title: title.isEmpty ? (isShortcut ? "快捷入口" : "为你推荐") : title,
                    items: items,
                    isShortcut: isShortcut
                ))
            }
        }
        return SpotifyNativeHomeSection.normalize(result)
    }

    /// Attaches a full-size (1280x800) transparent WKWebView behind the active UIWindow's content
    /// so Spotify's desktop React SPA renders normally and fires Pathfinder v2 / token requests
    /// without being throttled or switched to mobile-wall fallback.
    private static func attachHiddenWebView(_ wv: WKWebView) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? scenes.first?.windows.first
        if let host = window {
            wv.frame = CGRect(x: 0, y: 0, width: 1280, height: 800)
            host.insertSubview(wv, at: 0)
        }
    }

    private static func makeHTTPCookies(from header: String) -> [HTTPCookie] {
        var result: [HTTPCookie] = []
        let trimmed = header.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        if !trimmed.contains("=") {
            if let c = HTTPCookie(properties: [
                .domain: ".spotify.com",
                .path: "/",
                .name: "sp_dc",
                .value: trimmed,
                .secure: "TRUE",
            ]) {
                result.append(c)
            }
            return result
        }
        for part in trimmed.split(separator: ";") {
            let kv = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let eq = kv.firstIndex(of: "=") else { continue }
            let name = String(kv[..<eq]).trimmingCharacters(in: .whitespaces)
            let value = String(kv[kv.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, !value.isEmpty else { continue }
            if let c = HTTPCookie(properties: [
                .domain: ".spotify.com",
                .path: "/",
                .name: name,
                .value: value,
                .secure: "TRUE",
            ]) {
                result.append(c)
            }
        }
        return result
    }

    private static func injectCookies(_ cookies: [HTTPCookie], into store: WKHTTPCookieStore, completion: @escaping @Sendable () -> Void) {
        let group = DispatchGroup()
        for cookie in cookies {
            group.enter()
            store.setCookie(cookie) {
                group.leave()
            }
        }
        group.notify(queue: .main) {
            completion()
        }
    }
}

extension SpotifyWebTokenBridge: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let url = webView.url else { return }
        let host = (url.host ?? "").lowercased()
        let path = url.path.lowercased()
        if host.contains("accounts.spotify.com") && path.contains("login") {
            if webView === homeWebView {
                finishHome(with: WebHomeCapture(sections: [], token: nil, clientToken: nil))
            } else if webView === libraryWebView {
                finishLibrary(with: WebLibraryCapture(token: latestLibToken, clientToken: latestLibClientToken, playlists: []))
            }
        }
    }
}

@MainActor
private final class SpotifyMsgBridge: NSObject, WKScriptMessageHandler {
    let onMessage: @MainActor ([String: Any]) -> Void
    init(onMessage: @escaping @MainActor ([String: Any]) -> Void) {
        self.onMessage = onMessage
    }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        if let dict = message.body as? [String: Any] {
            onMessage(dict)
        }
    }
}

// MARK: - Liked Songs 双向同步（Spotify ⇄ GlassMusic 红心）
//
// 拉取：分页读取 /me/tracks 全部已点赞歌曲并并入本地红心，同时更新「已点赞的歌曲」同步歌单。
// 推送：本地新增红心 → 严格匹配（标题一致 + 歌手互含 + 时长≤4s）后 PUT /me/tracks。
//       匹配不确定的歌曲不写入，避免污染 Spotify 资料库。取消点赞默认不跨端传播。
extension SpotifyService {
    private static let pushedLikeKeysKey = "GlassMusic.spotify.pushedLikeKeys"
    private static let unmatchedLikeKeysKey = "GlassMusic.spotify.unmatchedLikeKeys.v2"
    private static let unmatchedRetryTTL: TimeInterval = 24 * 60 * 60

    private struct LikeSearchResponse: Decodable {
        struct Tracks: Decodable { let items: [Item]? }
        struct Item: Decodable {
            let id: String?
            let name: String?
            let duration_ms: Int?
            let artists: [Artist]?
        }
        struct Artist: Decodable { let name: String? }
        let tracks: Tracks?
    }

    private func likeKey(_ s: String) -> String {
        ArtistNormalizer.toSimplifiedChinese(s).lowercased().filter { $0.isLetter || $0.isNumber }
    }

    private func authorizedWrite(method: String, path: String, jsonBody: [String: Any]) async -> (ok: Bool, statusCode: Int) {
        if isWebAPIRateLimited { return (false, 429) }
        guard let token = await validAccessToken(),
              let url = URL(string: "https://api.spotify.com/v1\(path)") else { return (false, 401) }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 12
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let ct = clientToken, !ct.isEmpty {
            request.setValue("WebPlayer", forHTTPHeaderField: "app-platform")
            request.setValue("https://open.spotify.com", forHTTPHeaderField: "Origin")
            request.setValue("https://open.spotify.com/", forHTTPHeaderField: "Referer")
            request.setValue(BilibiliAudioResolver.desktopUA, forHTTPHeaderField: "User-Agent")
            request.setValue(ct, forHTTPHeaderField: "client-token")
        } else if (refreshToken ?? "").isEmpty {
            request.setValue("WebPlayer", forHTTPHeaderField: "app-platform")
            request.setValue("https://open.spotify.com", forHTTPHeaderField: "Origin")
            request.setValue("https://open.spotify.com/", forHTTPHeaderField: "Referer")
            request.setValue(BilibiliAudioResolver.desktopUA, forHTTPHeaderField: "User-Agent")
        }
        request.httpBody = try? JSONSerialization.data(withJSONObject: jsonBody)
        guard let (_, response) = try? await URLSession.shared.data(for: request),
              var http = response as? HTTPURLResponse else { return (false, -1) }
        if http.statusCode == 401 || http.statusCode == 403 {
            if await refreshTokenSingleFlight(), let retryToken = accessToken, !isWebAPIRateLimited {
                request.setValue("Bearer \(retryToken)", forHTTPHeaderField: "Authorization")
                if let ct = clientToken, !ct.isEmpty {
                    request.setValue(ct, forHTTPHeaderField: "client-token")
                }
                if let (_, retryResp) = try? await URLSession.shared.data(for: request),
                   let retryHTTP = retryResp as? HTTPURLResponse {
                    http = retryHTTP
                }
            }
        }
        if http.statusCode == 429 {
            await recordWebAPIRateLimit(response: http, path: path)
        }
        if (200..<300).contains(http.statusCode) {
            webAPIConsecutive429Count = 0
            return (true, http.statusCode)
        }
        await AppLogger.shared.log(.spotify, "\(method) \(path) failed: HTTP \(http.statusCode)")
        return (false, http.statusCode)
    }

    nonisolated static func extractSpotifyTrackID(from rawID: String) -> String? {
        var cleaned = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("sp:spotify:track:") {
            cleaned = String(cleaned.dropFirst("sp:spotify:track:".count))
        } else if cleaned.hasPrefix("sp:track:") {
            cleaned = String(cleaned.dropFirst("sp:track:".count))
        } else if cleaned.hasPrefix("spotify:track:") {
            cleaned = String(cleaned.dropFirst("spotify:track:".count))
        } else if cleaned.hasPrefix("sp:") {
            cleaned = String(cleaned.dropFirst(3))
        }
        guard cleaned.count >= 15, !cleaned.hasPrefix("embed_") else { return nil }
        let alnum = cleaned.allSatisfy { $0.isLetter || $0.isNumber }
        return alnum ? cleaned : nil
    }

    /// 严格匹配本地歌曲对应的 Spotify 曲目 ID；无法确定时返回 nil。
    /// 优先走 Spotube Pathfinder `searchTracks` 绕过 Web API 429，失败时再回退 `/search`。
    private func matchSpotifyTrackID(for track: Track) async -> String? {
        if let extracted = Self.extractSpotifyTrackID(from: track.id) {
            return extracted
        }
        let title = ArtistNormalizer.cleanTitleForSearch(track.displayTitle)
        let artist = ArtistNormalizer.primaryArtist(from: track.displayArtist)
        guard !title.isEmpty else { return nil }
        let wantTitle = likeKey(title)
        let wantArtist = likeKey(artist)
        let query = "\(title) \(artist)".trimmingCharacters(in: .whitespacesAndNewlines)

        // Tier 1: Direct Pathfinder `searchTracks` (immune to Web API 429)
        let pfVars: [String: Any] = [
            "searchTerm": query,
            "offset": 0,
            "limit": 8,
            "includePreReleases": false,
            "numberOfTopResults": 8,
            "includeAudiobooks": false,
            "includeAuthors": false,
        ]
        if let root = await pathfinderQuery(
            operationName: "searchTracks",
            variables: pfVars,
            defaultHash: SpotifyPathfinder.Hashes.searchTracks
        ) {
            let candidates = SpotifyPathfinder.parseSearchTracksJSON(root)
            for item in candidates {
                guard likeKey(item.name) == wantTitle else { continue }
                let artistOK = wantArtist.isEmpty || item.artists.contains { name in
                    let k = likeKey(name)
                    return !k.isEmpty && (k.contains(wantArtist) || wantArtist.contains(k))
                }
                guard artistOK else { continue }
                if let d = track.duration, d > 0, let ms = item.durationMs, abs(Double(ms) / 1000.0 - d) > 5 { continue }
                return item.id
            }
            if !candidates.isEmpty { return nil }
        }

        // Tier 2: Web API `/search` fallback when not rate-limited
        if isWebAPIRateLimited { return nil }
        guard let q = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else { return nil }
        let resp: LikeSearchResponse? = try? await authorizedGET("/search?q=\(q)&type=track&limit=6")
        for item in resp?.tracks?.items ?? [] {
            guard let id = item.id, let name = item.name, likeKey(name) == wantTitle else { continue }
            let artistOK = wantArtist.isEmpty || (item.artists ?? []).contains { a in
                let k = likeKey(a.name ?? "")
                return !k.isEmpty && (k.contains(wantArtist) || wantArtist.contains(k))
            }
            guard artistOK else { continue }
            if let d = track.duration, d > 0, let ms = item.duration_ms, abs(Double(ms) / 1000.0 - d) > 5 { continue }
            return id
        }
        return nil
    }

    /// 把一批本地红心写入 Spotify「已点赞」。返回 (成功推送数, 未能确认匹配而跳过数, 失败原因)。
    @discardableResult
    func pushLikedTracksToSpotify(_ tracks: [Track], maxCount: Int = 150) async -> (pushed: Int, skipped: Int, lastError: String?) {
        guard isLoggedIn || accessToken != nil || storedCookieHeader() != nil else { return (0, 0, "未登录 Spotify") }
        let now = Date().timeIntervalSince1970
        var pushedKeys = Set(UserDefaults.standard.stringArray(forKey: Self.pushedLikeKeysKey) ?? [])
        var unmatchedMap = (UserDefaults.standard.dictionary(forKey: Self.unmatchedLikeKeysKey) as? [String: TimeInterval] ?? [:])
            .filter { now - $0.value < Self.unmatchedRetryTTL }
        var ids: [String] = []
        var keys: [String] = []
        var skipped = 0
        for t in tracks where !pushedKeys.contains(t.id) && unmatchedMap[t.id] == nil {
            if ids.count >= maxCount { break }
            if let sid = await matchSpotifyTrackID(for: t) {
                ids.append(sid)
                keys.append(t.id)
            } else {
                // Use 24h TTL instead of permanent blacklist so transient search misses retry automatically.
                unmatchedMap[t.id] = now
                skipped += 1
            }
        }
        var pushed = 0
        var lastError: String?
        var offset = 0
        while offset < ids.count {
            let end = min(offset + 20, ids.count)
            let chunkIDs = Array(ids[offset..<end])
            let chunkKeys = Array(keys[offset..<end])
            // Tier 1 (Spotube-style): Direct Pathfinder `addToLibrary` (immune to Web API 429)
            let uris = chunkIDs.map { "spotify:track:\($0)" }
            if let pfResp = await pathfinderQuery(
                operationName: "addToLibrary",
                variables: ["uris": uris],
                defaultHash: SpotifyPathfinder.Hashes.addToLibrary
            ), (pfResp["errors"] as? [[String: Any]])?.isEmpty ?? true {
                pushed += chunkIDs.count
                pushedKeys.formUnion(chunkKeys)
                offset = end
                continue
            }
            // Tier 2: Web API fallback
            let res = await authorizedWrite(method: "PUT", path: "/me/tracks", jsonBody: ["ids": chunkIDs])
            if res.ok {
                pushed += chunkIDs.count
                pushedKeys.formUnion(chunkKeys)
            } else {
                lastError = res.statusCode == 429 ? "Spotify 接口限流 (HTTP 429)" : (res.statusCode == 403 ? "Spotify 拒绝写入 (HTTP 403)" : "写入失败 (HTTP \(res.statusCode))")
                if res.statusCode == 429 || res.statusCode == 403 || res.statusCode == 401 {
                    break
                }
            }
            offset = end
        }
        UserDefaults.standard.set(Array(pushedKeys), forKey: Self.pushedLikeKeysKey)
        if unmatchedMap.count > 2000 {
            let trimmed = unmatchedMap.sorted { $0.value > $1.value }.prefix(2000)
            unmatchedMap = Dictionary(uniqueKeysWithValues: trimmed.map { ($0.key, $0.value) })
        }
        UserDefaults.standard.set(unmatchedMap, forKey: Self.unmatchedLikeKeysKey)
        if pushed > 0 || skipped > 0 || lastError != nil {
            await AppLogger.shared.log(.spotify, "Liked push: +\(pushed) written, \(skipped) unmatched/skipped, err=\(lastError ?? "none")")
        }
        return (pushed, skipped, lastError)
    }

    /// 双向同步：先拉取 Spotify 已点赞并入本地红心，再把本地新增红心推送回 Spotify。
    @discardableResult
    func syncLikesBothWays(library: LibraryStore) async -> String {
        guard isLoggedIn || accessToken != nil || storedCookieHeader() != nil else { return "未登录 Spotify" }
        let remote = await fetchLikedTracks(forceRefresh: true)
        var added = 0
        if !remote.isEmpty {
            added = library.mergeLikedFromRemote(remote)
            _ = library.upsertSyncedPlaylist(id: "plugin:spotify:liked", name: "已点赞的歌曲", tracks: remote)
            var pushedKeys = Set(UserDefaults.standard.stringArray(forKey: Self.pushedLikeKeysKey) ?? [])
            pushedKeys.formUnion(remote.map(\.id))
            UserDefaults.standard.set(Array(pushedKeys), forKey: Self.pushedLikeKeysKey)
        }
        let result = await pushLikedTracksToSpotify(library.likedTracks)
        var msg = "Spotify 点赞同步：拉取 \(remote.count) 首（新增 \(added)），推送 \(result.pushed) 首，\(result.skipped) 首无法确认匹配已跳过"
        if let err = result.lastError {
            msg += "；\(err)"
        }
        await AppLogger.shared.log(.spotify, msg)
        return msg
    }

    /// 取消本地红心时同步取消 Spotify 远端喜欢（优先 Pathfinder `removeFromLibrary`，免疫 Web API 429）。
    @discardableResult
    func removeLikedTrackFromSpotify(_ track: Track) async -> Bool {
        guard isLoggedIn || accessToken != nil || refreshToken != nil || storedCookieHeader() != nil else { return false }
        guard let trackID = await matchSpotifyTrackID(for: track) else { return false }
        var removed = false
        if let pfResp = await pathfinderQuery(
            operationName: "removeFromLibrary",
            variables: ["uris": ["spotify:track:\(trackID)"]],
            defaultHash: SpotifyPathfinder.Hashes.removeFromLibrary
        ), (pfResp["errors"] as? [[String: Any]])?.isEmpty ?? true {
            removed = true
        }
        if !removed {
            let res = await authorizedWrite(method: "DELETE", path: "/me/tracks", jsonBody: ["ids": [trackID]])
            removed = res.ok
        }
        if removed {
            cachedLikedTracks.removeAll { $0.id == track.id || Self.extractSpotifyTrackID(from: $0.id) == trackID }
            var pushedKeys = Set(UserDefaults.standard.stringArray(forKey: Self.pushedLikeKeysKey) ?? [])
            pushedKeys.remove(track.id)
            UserDefaults.standard.set(Array(pushedKeys), forKey: Self.pushedLikeKeysKey)
            await AppLogger.shared.log(.spotify, "Liked remove synced: \(track.displayTitle) (\(trackID))")
        }
        return removed
    }
}
