import Foundation
import CryptoKit
import SwiftUI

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
        isLoggedIn = accessToken != nil && !(accessToken ?? "").isEmpty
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

    /// Bridges WebLogin `sp_dc` cookie from Keychain into a Spotify Web Player Bearer token
    /// so users who sign in via WebLoginSheet immediately unlock personalized Made For You & Liked Songs on Home.
    @discardableResult
    func refreshFromWebCookieIfAvailable() async -> Bool {
        guard let rawCookie = KeychainStore.read(forKey: LoginPlatform.spotify.keychainKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !rawCookie.isEmpty else {
            return false
        }
        let cookieHeader = rawCookie.contains("sp_dc=") ? rawCookie : "sp_dc=\(rawCookie)"
        guard let url = URL(string: "https://open.spotify.com/get_access_token?reason=transport&productType=web_player") else {
            return false
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        req.setValue(BilibiliAudioResolver.desktopUA, forHTTPHeaderField: "User-Agent")
        req.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        req.setValue("https://open.spotify.com/", forHTTPHeaderField: "Referer")
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                return false
            }
            struct WebTokenResp: Decodable {
                var accessToken: String?
                var accessTokenExpirationTimestampMs: Int64?
                var isAnonymous: Bool?
            }
            let decoded = try JSONDecoder().decode(WebTokenResp.self, from: data)
            guard let token = decoded.accessToken, !token.isEmpty, decoded.isAnonymous != true else {
                return false
            }
            accessToken = token
            if let expMs = decoded.accessTokenExpirationTimestampMs {
                tokenExpiry = Date(timeIntervalSince1970: TimeInterval(expMs) / 1000.0 - 60)
            } else {
                tokenExpiry = Date().addingTimeInterval(3000)
            }
            isLoggedIn = true
            return true
        } catch {
            return false
        }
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

    private func authorizedGET<T: Decodable>(_ path: String) async throws -> T {
        guard let token = await validAccessToken() else {
            throw URLError(.userAuthenticationRequired)
        }
        guard let url = URL(string: "https://api.spotify.com/v1\(path)") else {
            throw URLError(.badURL)
        }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode == 401 {
            _ = await refreshAccessToken()
            guard let retryToken = accessToken else { throw URLError(.userAuthenticationRequired) }
            request.setValue("Bearer \(retryToken)", forHTTPHeaderField: "Authorization")
            let (retryData, _) = try await URLSession.shared.data(for: request)
            return try JSONDecoder().decode(T.self, from: retryData)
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

            async let topTask: SpotifyTopTracksResp? = try? authorizedGET("/artists/\(matched.id)/top-tracks?market=US")
            async let albumsTask: SpotifyPaging<SpotifyArtistAlbumItem>? = try? authorizedGET("/artists/\(matched.id)/albums?include_groups=album,single&market=US&limit=30")
            async let relatedTask: SpotifyRelatedArtistsResp? = try? authorizedGET("/artists/\(matched.id)/related-artists")

            let (topResp, albumsPage, relatedResp) = await (topTask, albumsTask, relatedTask)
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
