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
    static let redirectURI = "glassmusic://spotify-callback"
    static let scopes = "user-library-read playlist-read-private user-read-private"

    static var clientID: String {
        let saved = UserDefaults.standard.string(forKey: clientIDStorageKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return saved
    }

    static var isConfigured: Bool {
        !clientID.isEmpty && clientID != "YOUR_SPOTIFY_CLIENT_ID"
    }
}

struct SpotifyTokenResponse: Decodable {
    var accessToken: String?
    var refreshToken: String?
    var expiresIn: Int?
    var tokenType: String?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        accessToken = try c.decodeIfPresent(String.self, forKey: .accessToken)
        refreshToken = try c.decodeIfPresent(String.self, forKey: .refreshToken)
        expiresIn = try c.decodeIfPresent(Int.self, forKey: .expiresIn)
        tokenType = try c.decodeIfPresent(String.self, forKey: .tokenType)
    }

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case expiresIn = "expires_in"
        case tokenType = "token_type"
    }
}

@MainActor
final class SpotifyService: ObservableObject {
    @Published private(set) var isLoggedIn = false
    @Published private(set) var userProfile: SpotifyUserProfile?

    private var accessToken: String?
    private var refreshToken: String?
    private var tokenExpiry: Date?
    private var codeVerifier: String?

    private let tokenKey = "GlassMusic.spotify.accessToken"
    private let refreshKey = "GlassMusic.spotify.refreshToken"
    private let expiryKey = "GlassMusic.spotify.tokenExpiry"

    init() {
        // TODO: move tokens to Keychain before any public release.
        accessToken = UserDefaults.standard.string(forKey: tokenKey)
        refreshToken = UserDefaults.standard.string(forKey: refreshKey)
        if let ts = UserDefaults.standard.object(forKey: expiryKey) as? Date {
            tokenExpiry = ts
        }
        let hasCookie = !(KeychainStore.read(forKey: LoginPlatform.spotify.keychainKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty
        isLoggedIn = (accessToken != nil && !(accessToken ?? "").isEmpty) || hasCookie
    }

    // MARK: - PKCE auth

    func authorizationURL() -> URL? {
        guard SpotifyConfig.isConfigured else { return nil }
        let verifier = Self.randomVerifier()
        codeVerifier = verifier
        let challenge = Self.codeChallenge(for: verifier)
        var components = URLComponents(string: "https://accounts.spotify.com/authorize")
        components?.queryItems = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: SpotifyConfig.clientID),
            URLQueryItem(name: "scope", value: SpotifyConfig.scopes),
            URLQueryItem(name: "redirect_uri", value: SpotifyConfig.redirectURI),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "code_challenge", value: challenge),
        ]
        return components?.url
    }

    /// Call from the App's onOpenURL when a `glassmusic://spotify-callback?code=...` URL arrives.
    func handleCallback(url: URL) async -> Bool {
        guard
            url.scheme == "glassmusic",
            let code = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "code" })?.value,
            let verifier = codeVerifier
        else { return false }
        return await exchangeCode(code, verifier: verifier)
    }

    private func exchangeCode(_ code: String, verifier: String) async -> Bool {
        guard let tokenURL = URL(string: "https://accounts.spotify.com/api/token") else { return false }
        var request = URLRequest(url: tokenURL)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let body: [String: String] = [
            "grant_type": "authorization_code",
            "code": code,
            "redirect_uri": SpotifyConfig.redirectURI,
            "client_id": SpotifyConfig.clientID,
            "code_verifier": verifier,
        ]
        request.httpBody = Self.formEncoded(body)
        do {
            let (data, _) = try await URLSession.shared.data(for: request)
            let token = try JSONDecoder().decode(SpotifyTokenResponse.self, from: data)
            guard let access = token.accessToken, !access.isEmpty else { return false }
            store(token: token)
            await fetchProfile()
            return true
        } catch {
            return false
        }
    }

    func signOut() {
        accessToken = nil
        refreshToken = nil
        tokenExpiry = nil
        userProfile = nil
        isLoggedIn = false
        UserDefaults.standard.removeObject(forKey: tokenKey)
        UserDefaults.standard.removeObject(forKey: refreshKey)
        UserDefaults.standard.removeObject(forKey: expiryKey)
    }

    // MARK: - Token plumbing

    private func store(token: SpotifyTokenResponse) {
        accessToken = token.accessToken
        if let refresh = token.refreshToken { refreshToken = refresh }
        if let seconds = token.expiresIn {
            tokenExpiry = Date().addingTimeInterval(TimeInterval(seconds - 60))
        }
        UserDefaults.standard.set(accessToken, forKey: tokenKey)
        UserDefaults.standard.set(refreshToken, forKey: refreshKey)
        if let expiry = tokenExpiry { UserDefaults.standard.set(expiry, forKey: expiryKey) }
        isLoggedIn = accessToken != nil
    }

    private func validAccessToken() async -> String? {
        if let token = accessToken, let expiry = tokenExpiry, Date() < expiry {
            return token
        }
        if let refresh = refreshToken, await refreshAccessToken() {
            return accessToken
        }
        if await refreshFromWebCookieIfAvailable() {
            return accessToken
        }
        return accessToken
    }

    /// Applies a session captured directly from `WebLoginSheet` (real Bearer token + `sp_dc` cookie).
    func applyWebSession(accessToken capturedToken: String?, expiresAtMs: Int64?, spDcCookie: String) async -> Bool {
        let trimmedCookie = spDcCookie.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedCookie.isEmpty {
            KeychainStore.save(trimmedCookie, forKey: LoginPlatform.spotify.keychainKey)
        }
        if let token = capturedToken, !token.isEmpty {
            self.accessToken = token
            if let expMs = expiresAtMs, expMs > 0 {
                self.tokenExpiry = Date(timeIntervalSince1970: TimeInterval(expMs) / 1000.0 - 60)
            } else {
                self.tokenExpiry = Date().addingTimeInterval(3000)
            }
            UserDefaults.standard.set(self.accessToken, forKey: tokenKey)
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
    /// Uses silent WKWebView bridge when Spotify's direct endpoint enforces TOTP.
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
                    UserDefaults.standard.set(self.accessToken, forKey: tokenKey)
                    if let expiry = self.tokenExpiry { UserDefaults.standard.set(expiry, forKey: expiryKey) }
                    self.isLoggedIn = true
                    return true
                }
            }
        }
        // Reliable path: silent WKWebView loads open.spotify.com with sp_dc so Spotify's own JS computes TOTP & Bearer token.
        if let refreshed = await SpotifyWebTokenBridge.shared.refreshAccessToken(usingCookieHeader: cookieHeader) {
            self.accessToken = refreshed.token
            if let expMs = refreshed.expiresAtMs, expMs > 0 {
                self.tokenExpiry = Date(timeIntervalSince1970: TimeInterval(expMs) / 1000.0 - 60)
            } else {
                self.tokenExpiry = Date().addingTimeInterval(3000)
            }
            UserDefaults.standard.set(self.accessToken, forKey: tokenKey)
            if let expiry = self.tokenExpiry { UserDefaults.standard.set(expiry, forKey: expiryKey) }
            self.isLoggedIn = true
            return true
        }
        return false
    }

    private func refreshAccessToken() async -> Bool {
        guard let refresh = refreshToken else { return false }
        guard let tokenURL = URL(string: "https://accounts.spotify.com/api/token") else { return false }
        var request = URLRequest(url: tokenURL)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let body: [String: String] = [
            "grant_type": "refresh_token",
            "refresh_token": refresh,
            "client_id": SpotifyConfig.clientID,
        ]
        request.httpBody = Self.formEncoded(body)
        do {
            let (data, _) = try await URLSession.shared.data(for: request)
            let token = try JSONDecoder().decode(SpotifyTokenResponse.self, from: data)
            guard token.accessToken != nil else { return false }
            store(token: token)
            return true
        } catch {
            return false
        }
    }

    private var isRefreshingWebToken = false

    private func authorizedGET<T: Decodable>(_ path: String) async throws -> T {
        guard let token = await validAccessToken() else {
            await AppLogger.shared.log(.spotify, "GET \(path) skipped: no valid access token")
            throw URLError(.userAuthenticationRequired)
        }
        guard let url = URL(string: "https://api.spotify.com/v1\(path)") else {
            throw URLError(.badURL)
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode == 401 {
            await AppLogger.shared.log(.spotify, "GET \(path) returned 401, refreshing token")
            var refreshed = await refreshAccessToken()
            if !refreshed && !isRefreshingWebToken {
                isRefreshingWebToken = true
                refreshed = await refreshFromWebCookieIfAvailable()
                isRefreshingWebToken = false
            }
            guard refreshed, let retryToken = accessToken else { throw URLError(.userAuthenticationRequired) }
            request.setValue("Bearer \(retryToken)", forHTTPHeaderField: "Authorization")
            let (retryData, retryResp) = try await URLSession.shared.data(for: request)
            if let retryHTTP = retryResp as? HTTPURLResponse, !(200..<300).contains(retryHTTP.statusCode) {
                await AppLogger.shared.log(.spotify, "GET \(path) retry failed HTTP \(retryHTTP.statusCode)")
                throw URLError(.badServerResponse)
            }
            return try JSONDecoder().decode(T.self, from: retryData)
        }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            await AppLogger.shared.log(.spotify, "GET \(path) failed HTTP \(http.statusCode)")
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    // MARK: - API

    func fetchProfile() async {
        do {
            let profile: SpotifyUserProfile = try await authorizedGET("/me")
            userProfile = profile
        } catch {
            userProfile = nil
        }
    }

    func fetchPlaylists() async -> [SpotifyPlaylist] {
        do {
            let page: SpotifyPaging<SpotifyPlaylist> = try await authorizedGET("/me/playlists?limit=50")
            return page.items ?? []
        } catch {
            return []
        }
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

    func fetchPlaylistTracks(_ playlistID: String) async -> [Track] {
        do {
            let page: SpotifyPaging<SpotifyPlaylistTrackItem> = try await authorizedGET("/playlists/\(playlistID)/tracks?limit=50")
            return (page.items ?? []).compactMap { $0.track?.asTrack() }
        } catch {
            return []
        }
    }

    func fetchLikedTracks() async -> [Track] {
        do {
            let page: SpotifyPaging<SpotifyPlaylistTrackItem> = try await authorizedGET("/me/tracks?limit=50")
            return (page.items ?? []).compactMap { $0.track?.asTrack() }
        } catch {
            return []
        }
    }

    func fetchRecentlyPlayed() async -> [Track] {
        do {
            let resp: SpotifyRecentlyPlayedResponse = try await authorizedGET("/me/player/recently-played?limit=20")
            var seen = Set<String>()
            var result: [Track] = []
            for item in (resp.items ?? []) {
                if let track = item.track?.asTrack(), seen.insert(track.id).inserted {
                    result.append(track)
                }
            }
            return result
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

    /// Fetches authentic Spotify native Home feed (Spotube-style Pathfinder home sections + real Spotify Web API),
    /// without mixing Apple RSS / iTunes fallback data.
    func fetchNativeHomeFeed() async -> SpotifyNativeHomeFeed {
        let rawCookie = KeychainStore.read(forKey: LoginPlatform.spotify.keychainKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let cookieHeader: String? = (rawCookie?.isEmpty == false)
            ? (rawCookie!.contains("sp_dc=") ? rawCookie! : "sp_dc=\(rawCookie!)")
            : nil

        // Ensure we have a fresh Bearer token once before fanning out Web API calls.
        if (accessToken ?? "").isEmpty || (tokenExpiry ?? .distantPast) < Date() {
            if cookieHeader != nil {
                _ = await refreshFromWebCookieIfAvailable()
            }
        }

        // Run Pathfinder native home fetch and Web API shelves concurrently so UI never stalls serially.
        async let pathfinderTask = SpotifyWebTokenBridge.shared.fetchNativeHomeSections(
            usingCookieHeader: cookieHeader,
            timeoutSeconds: 10.0
        )

        var allPlaylists: [SpotifyPlaylist] = []
        var likedTracks: [Track] = []
        var recentTracks: [Track] = []
        var topArtists: [SpotifyArtist] = []
        var topTracks: [Track] = []
        var savedAlbums: [SpotifyAlbum] = []
        var newReleases: [SpotifyAlbum] = []

        if isLoggedIn, let token = accessToken, !token.isEmpty {
            async let playlistsTask = fetchPlaylists()
            async let likedTask = fetchLikedTracks()
            async let recentTask = fetchRecentlyPlayed()
            async let topArtistsTask = fetchTopArtists()
            async let topTracksTask = fetchTopTracks()
            async let savedAlbumsTask = fetchSavedAlbums()
            async let newReleasesTask = fetchNewReleases()

            allPlaylists = await playlistsTask
            likedTracks = await likedTask
            recentTracks = await recentTask
            topArtists = await topArtistsTask
            topTracks = await topTracksTask
            savedAlbums = await savedAlbumsTask
            newReleases = await newReleasesTask
        }

        let pathfinderSections = await pathfinderTask
        await AppLogger.shared.log(.spotify, "Native Home feed: pathfinder=\(pathfinderSections.count) sections, playlists=\(allPlaylists.count), liked=\(likedTracks.count), recent=\(recentTracks.count)")

        let mfyKeywords = ["Discover Weekly", "Daily Mix", "Release Radar", "Your Daily Mix", "On Repeat", "Repeat Rewind", "Daylist", "每日混音", "每周发现", "新歌雷达"]
        let madeForYou = allPlaylists.filter { pl in
            mfyKeywords.contains { pl.name.localizedCaseInsensitiveContains($0) }
        }

        return SpotifyNativeHomeFeed(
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
    }

    /// Syncs the signed-in user's Spotify playlists and Liked Songs directly into LibraryStore.
    func syncPersonalPlaylists(into library: LibraryStore) async -> String {
        if (accessToken ?? "").isEmpty || (tokenExpiry ?? .distantPast) < Date() {
            _ = await refreshFromWebCookieIfAvailable()
        }
        guard isLoggedIn, let token = accessToken, !token.isEmpty else {
            await AppLogger.shared.log(.spotify, "syncPersonalPlaylists failed: no valid Bearer token")
            return "Spotify 令牌获取失败，请检查代理网络或重新登录 Spotify"
        }
        await fetchProfile()
        var syncedCount = 0
        var totalTracks = 0

        let liked = await fetchLikedTracks()
        if !liked.isEmpty {
            library.upsertSyncedPlaylist(id: "plugin:spotify:liked", name: "Spotify · 已点赞的歌曲", tracks: liked)
            syncedCount += 1
            totalTracks += liked.count
        }
        let playlists = await fetchPlaylists()
        await AppLogger.shared.log(.spotify, "syncPersonalPlaylists found \(playlists.count) playlists, \(liked.count) liked tracks")
        for pl in playlists.prefix(15) {
            var tracks = await fetchPlaylistTracks(pl.id)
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
            return "已同步 \(syncedCount) 个 Spotify 歌单（共 \(totalTracks) 首）"
        }
        return "未获取到 Spotify 歌单（请确认代理可访问 api.spotify.com，或粘贴歌单链接导入）"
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

    /// 一次搜全四类（搜索页的 歌曲 / 专辑 / 艺人 / 歌单 四个筛选项）。
    func searchAll(_ query: String) async -> (tracks: [Track], albums: [SpotifyAlbum], artists: [SpotifyArtist], playlists: [SpotifyPlaylist]) {
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else { return ([], [], [], []) }
        do {
            let result: SpotifySearchAllResponse = try await authorizedGET("/search?q=\(encoded)&type=track,album,artist,playlist&limit=10")
            return (
                (result.tracks?.items ?? []).map { $0.asTrack() },
                result.albums?.items ?? [],
                result.artists?.items ?? [],
                result.playlists?.items ?? []
            )
        } catch {
            return ([], [], [], [])
        }
    }

    /// 专辑里的歌（专辑页点开后播）。
    func fetchAlbumTracks(_ albumID: String) async -> [Track] {
        do {
            let page: SpotifyPaging<SpotifyTrack> = try await authorizedGET("/albums/\(albumID)/tracks?limit=50")
            return (page.items ?? []).map { $0.asTrack() }
        } catch {
            return []
        }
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
            let searchRes: SpotifySearchAllResponse = try await authorizedGET("/search?q=\(encoded)&type=artist&limit=5")
            guard let artists = searchRes.artists?.items, !artists.isEmpty else { return nil }
            let lowerTarget = trimmed.lowercased()
            let matched = artists.first { $0.name.lowercased() == lowerTarget } ?? artists[0]
            guard !matched.id.isEmpty else { return nil }

            let topResp: SpotifyTopTracksResp? = try? await authorizedGET("/artists/\(matched.id)/top-tracks?market=US")
            let albumsPage: SpotifyPaging<SpotifyArtistAlbumItem>? = try? await authorizedGET("/artists/\(matched.id)/albums?include_groups=album,single&market=US&limit=30")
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

    private static func randomVerifier() -> String {        var bytes = [UInt8](repeating: 0, count: 48)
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

// MARK: - Native Spotify Home Models (Spotube-style Pathfinder + Web API)

struct SpotifyNativeHomeItem: Identifiable, Sendable {
    enum Kind: String, Sendable {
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

struct SpotifyNativeHomeSection: Identifiable, Sendable {
    let id: String
    let title: String
    let items: [SpotifyNativeHomeItem]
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
}

// MARK: - Silent WKWebView Bridge for Spotify Web Player Bearer Token (Zero-TOTP Maintenance)

@MainActor
final class SpotifyWebTokenBridge: NSObject {
    static let shared = SpotifyWebTokenBridge()

    static let tokenHookScript = """
    (function() {
      if (window.__gmSpotifyHooked) return;
      window.__gmSpotifyHooked = true;
      var sent = false;
      function emit(token, expiresAtMs) {
        if (sent || !token || typeof token !== 'string' || token.length < 40) return;
        sent = true;
        try {
          window.webkit.messageHandlers.spAuth.postMessage({
            accessToken: token,
            expiresAtMs: expiresAtMs || (Date.now() + 3300000)
          });
        } catch (e) {}
      }

      var origFetch = window.fetch;
      if (typeof origFetch === 'function') {
        window.fetch = function(input, init) {
          try {
            var reqUrl = (typeof input === 'string') ? input : (input && input.url ? input.url : '');
            var headers = (init && init.headers) || (input && input.headers);
            if (headers && (reqUrl.indexOf('api.spotify.com') !== -1 || reqUrl.indexOf('api-partner.spotify.com') !== -1)) {
              var auth = null;
              if (typeof headers.get === 'function') {
                auth = headers.get('Authorization') || headers.get('authorization');
              } else {
                auth = headers['Authorization'] || headers['authorization'];
              }
              if (auth && auth.indexOf('Bearer ') === 0) {
                emit(auth.slice(7).trim(), Date.now() + 3000000);
              }
            }
          } catch (e) {}
          var p = origFetch.apply(this, arguments);
          try {
            var u = (typeof input === 'string') ? input : (input && input.url ? input.url : '');
            if (u.indexOf('get_access_token') !== -1 || u.indexOf('/api/token') !== -1) {
              p.then(function(res) {
                res.clone().json().then(function(data) {
                  if (data && data.accessToken && data.isAnonymous !== true) {
                    emit(data.accessToken, data.accessTokenExpirationTimestampMs);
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
          if (name && name.toLowerCase() === 'authorization' && typeof value === 'string' && value.indexOf('Bearer ') === 0) {
            emit(value.slice(7).trim(), Date.now() + 3000000);
          }
        } catch (e) {}
        return origSetHeader.apply(this, arguments);
      };
    })();
    """

    private var webView: WKWebView?
    private var bridge: SpotifyMsgBridge?
    private var continuation: CheckedContinuation<(token: String, expiresAtMs: Int64?)?, Never>?
    private var timeoutTask: Task<Void, Never>?

    func refreshAccessToken(usingCookieHeader cookieHeader: String, timeoutSeconds: TimeInterval = 10.0) async -> (token: String, expiresAtMs: Int64?)? {
        finish(with: nil)

        let spDcValue = Self.extractSpDc(from: cookieHeader)
        guard !spDcValue.isEmpty else { return nil }

        return await withCheckedContinuation { cont in
            self.continuation = cont
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            let prefs = WKWebpagePreferences()
            prefs.preferredContentMode = .mobile
            config.defaultWebpagePreferences = prefs

            let msgBridge = SpotifyMsgBridge { [weak self] dict in
                guard let self, let token = dict["accessToken"] as? String, token.count > 40 else { return }
                let expMs = (dict["expiresAtMs"] as? NSNumber)?.int64Value
                self.finish(with: (token, expMs))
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

            let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 600), configuration: config)
            wv.alpha = 0.01
            wv.isUserInteractionEnabled = false
            wv.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_3 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.3 Mobile/15E148 Safari/604.1"
            Self.attachHiddenWebView(wv)
            self.webView = wv

            if let cookie = HTTPCookie(properties: [
                .domain: ".spotify.com",
                .path: "/",
                .name: "sp_dc",
                .value: spDcValue,
                .secure: "TRUE",
            ]) {
                config.websiteDataStore.httpCookieStore.setCookie(cookie) {
                    Task { @MainActor [weak wv] in
                        if let url = URL(string: "https://open.spotify.com/") {
                            wv?.load(URLRequest(url: url))
                        }
                    }
                }
            } else {
                finish(with: nil)
                return
            }

            timeoutTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                await MainActor.run {
                    self?.finish(with: nil)
                }
            }
        }
    }

    private func finish(with result: (token: String, expiresAtMs: Int64?)?) {
        timeoutTask?.cancel()
        timeoutTask = nil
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
    private var homeContinuation: CheckedContinuation<[SpotifyNativeHomeSection], Never>?
    private var homeTimeoutTask: Task<Void, Never>?

    private static let homeHookScript = """
    (function() {
      if (window.__gmSpotifyHomeHooked) return;
      window.__gmSpotifyHomeHooked = true;
      var sent = false;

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
            var rawItems = (sec.sectionItems && sec.sectionItems.items) || [];
            if (!Array.isArray(rawItems) || rawItems.length === 0) continue;
            var items = [];
            for (var j = 0; j < rawItems.length; j++) {
              var entry = rawItems[j];
              var content = entry && entry.content && entry.content.data;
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
              out.push({ id: sec.uri || ('sec_' + i), title: secTitle || 'Spotify 推荐', items: items });
            }
          }
          return out.length > 0 ? out : null;
        } catch (e) { return null; }
      }

      var origFetch = window.fetch;
      if (typeof origFetch === 'function') {
        window.fetch = function(input, init) {
          var p = origFetch.apply(this, arguments);
          try {
            var u = (typeof input === 'string') ? input : (input && input.url ? input.url : '');
            if (!sent && u.indexOf('api-partner.spotify.com/pathfinder') !== -1 && (u.indexOf('operationName=home') !== -1 || u.indexOf('home') !== -1)) {
              p.then(function(res) {
                res.clone().json().then(function(data) {
                  if (sent) return;
                  var sections = extractSections(data);
                  if (sections && sections.length > 0) {
                    sent = true;
                    window.webkit.messageHandlers.spHome.postMessage({ sections: sections });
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

    func fetchNativeHomeSections(usingCookieHeader cookieHeader: String?, timeoutSeconds: TimeInterval = 9.0) async -> [SpotifyNativeHomeSection] {
        finishHome(with: [])

        return await withCheckedContinuation { cont in
            self.homeContinuation = cont
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            let prefs = WKWebpagePreferences()
            prefs.preferredContentMode = .desktop
            config.defaultWebpagePreferences = prefs

            let msgBridge = SpotifyMsgBridge { [weak self] dict in
                guard let self, let rawSections = dict["sections"] as? [[String: Any]] else { return }
                let parsed = Self.parseHomeSections(rawSections)
                if !parsed.isEmpty {
                    self.finishHome(with: parsed)
                }
            }
            self.homeBridge = msgBridge

            let ucc = WKUserContentController()
            ucc.add(msgBridge, name: "spHome")
            ucc.addUserScript(WKUserScript(
                source: Self.homeHookScript,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false
            ))
            config.userContentController = ucc

            let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 1280, height: 800), configuration: config)
            wv.alpha = 0.01
            wv.isUserInteractionEnabled = false
            wv.customUserAgent = BilibiliAudioResolver.desktopUA
            Self.attachHiddenWebView(wv)
            self.homeWebView = wv

            let loadHome: @MainActor () -> Void = { [weak wv] in
                if let url = URL(string: "https://open.spotify.com/") {
                    wv?.load(URLRequest(url: url))
                }
            }

            if let header = cookieHeader, !header.isEmpty {
                let spDcValue = Self.extractSpDc(from: header)
                if !spDcValue.isEmpty,
                   let cookie = HTTPCookie(properties: [
                       .domain: ".spotify.com",
                       .path: "/",
                       .name: "sp_dc",
                       .value: spDcValue,
                       .secure: "TRUE",
                   ]) {
                    config.websiteDataStore.httpCookieStore.setCookie(cookie) {
                        Task { @MainActor in loadHome() }
                    }
                } else {
                    loadHome()
                }
            } else {
                loadHome()
            }

            homeTimeoutTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                await MainActor.run {
                    self?.finishHome(with: [])
                }
            }
        }
    }

    private func finishHome(with result: [SpotifyNativeHomeSection]) {
        homeTimeoutTask?.cancel()
        homeTimeoutTask = nil
        if let wv = homeWebView {
            wv.stopLoading()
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
                result.append(SpotifyNativeHomeSection(
                    id: secID,
                    title: title.isEmpty ? "为你推荐" : title,
                    items: items
                ))
            }
        }
        return result
    }

    /// Attaches a hidden 1x1 WKWebView to the active UIWindow so iOS WebKit actively executes
    /// Spotify's SPA JavaScript instead of throttling/suspending an orphaned off-screen webview.
    private static func attachHiddenWebView(_ wv: WKWebView) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? scenes.first?.windows.first
        if let host = window {
            wv.frame = CGRect(x: -10, y: -10, width: 1, height: 1)
            host.addSubview(wv)
        }
    }

    private static func extractSpDc(from header: String) -> String {
        for part in header.split(separator: ";") {
            let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("sp_dc=") {
                return String(trimmed.dropFirst("sp_dc=".count))
            }
        }
        return header.trimmingCharacters(in: .whitespacesAndNewlines)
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
