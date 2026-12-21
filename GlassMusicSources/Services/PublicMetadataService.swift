import Foundation

// MARK: - Public Metadata (iTunes Search + Apple Music RSS Charts + Spotify Public Playlist)
//
// Gives GlassMusic real album artwork (600x600), trending charts, genre discovery,
// and Spotube-style recommendation mixes even WITHOUT a Spotify Developer Client ID.

private actor ITunesRateLimiter {
    static let shared = ITunesRateLimiter()

    private let maxConcurrent = 2
    private let minInterval: TimeInterval = 0.35
    private var activeCount = 0
    private var waiters: [CheckedContinuation<Bool, Never>] = []
    private var nextAllowedAt: Date = .distantPast
    private var cooldownUntil: Date = .distantPast

    func isCoolingDown() -> Bool {
        Date() < cooldownUntil
    }

    func acquire() async -> Bool {
        if Date() < cooldownUntil { return false }
        if activeCount >= maxConcurrent {
            let granted = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
                if Date() < cooldownUntil {
                    cont.resume(returning: false)
                } else {
                    waiters.append(cont)
                }
            }
            if !granted || Date() < cooldownUntil { return false }
        } else {
            activeCount += 1
        }

        let now = Date()
        let scheduled = max(now, nextAllowedAt)
        nextAllowedAt = scheduled.addingTimeInterval(minInterval)
        let delay = scheduled.timeIntervalSince(now)
        if delay > 0.01 {
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        }
        if Date() < cooldownUntil || Task.isCancelled {
            release()
            return false
        }
        return true
    }

    func release() {
        if Date() < cooldownUntil {
            activeCount = max(0, activeCount - 1)
            let pending = waiters
            waiters.removeAll()
            for cont in pending { cont.resume(returning: false) }
            return
        }
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.resume(returning: true)
        } else {
            activeCount = max(0, activeCount - 1)
        }
    }

    /// Marks iTunes API as rate-limited and returns true if this call initiated a new cooldown window.
    func triggerCooldown(seconds: TimeInterval = 35) -> Bool {
        let now = Date()
        let wasCooling = now < cooldownUntil
        let proposed = now.addingTimeInterval(seconds)
        if proposed > cooldownUntil {
            cooldownUntil = proposed
        }
        let pending = waiters
        waiters.removeAll()
        for cont in pending { cont.resume(returning: false) }
        return !wasCooling
    }
}

enum PublicMetadataService {
    // MARK: - iTunes Search API (tracks, albums, artists)

    /// Picks `"us"` directly when running over an overseas proxy (JP/US/SG/etc.) where iTunes `"cn"`
    /// almost always returns 0 tracks and doubles request volume into HTTP 429 rate limits.
    static func preferredITunesCountry(explicit: String? = nil) -> String {
        if let explicit, !explicit.isEmpty {
            return explicit
        }
        return NetworkRegionDetector.canUseOverseas ? "us" : "cn"
    }

    static func searchTracks(query: String, limit: Int = 25, country: String? = nil) async -> [Track] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let primaryCountry = preferredITunesCountry(explicit: country)
        let primary = await performSearchTracksRequest(trimmed: trimmed, limit: limit, country: primaryCountry)
        if primary.isEmpty && primaryCountry == "cn" {
            let cooling = await ITunesRateLimiter.shared.isCoolingDown()
            if !cooling {
                return await performSearchTracksRequest(trimmed: trimmed, limit: limit, country: "us")
            }
        }
        return primary
    }

    private static func performSearchTracksRequest(trimmed: String, limit: Int, country: String) async -> [Track] {
        guard await ITunesRateLimiter.shared.acquire() else { return [] }
        defer { Task { await ITunesRateLimiter.shared.release() } }

        var components = URLComponents(string: "https://itunes.apple.com/search")
        components?.queryItems = [
            URLQueryItem(name: "term", value: trimmed),
            URLQueryItem(name: "media", value: "music"),
            URLQueryItem(name: "entity", value: "song"),
            URLQueryItem(name: "limit", value: String(limit)),
            URLQueryItem(name: "country", value: country),
            URLQueryItem(name: "lang", value: "zh_cn"),
        ]
        guard let url = components?.url else { return [] }
        do {
            let (data, response) = try await URLSession.shared.data(for: AudioService.request(url: url, timeout: 10))
            if let http = response as? HTTPURLResponse, http.statusCode == 403 || http.statusCode == 429 || http.statusCode == 503 {
                if await ITunesRateLimiter.shared.triggerCooldown(seconds: 40) {
                    await AppLogger.shared.log(.metadata, "iTunes search rate-limited (HTTP \(http.statusCode)) — cooling down for 40s")
                }
                return []
            }
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                return []
            }
            let decoded = try JSONDecoder().decode(ITunesSearchResponse.self, from: data)
            let tracks = (decoded.results ?? []).compactMap { $0.asTrack() }
            await AppLogger.shared.log(.metadata, "iTunes search '\(trimmed)' (\(country)) -> \(tracks.count) tracks")
            return tracks
        } catch is DecodingError {
            if await ITunesRateLimiter.shared.triggerCooldown(seconds: 35) {
                await AppLogger.shared.log(.metadata, "iTunes search returned non-JSON (likely rate-limited) — cooling down for 35s")
            }
            return []
        } catch {
            let ns = error as NSError
            if ns.domain == NSCocoaErrorDomain && ns.code == 3840
                || ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCannotParseResponse {
                if await ITunesRateLimiter.shared.triggerCooldown(seconds: 35) {
                    await AppLogger.shared.log(.metadata, "iTunes search returned malformed body (likely rate-limited) — cooling down for 35s")
                }
                return []
            }
            if !(error is CancellationError) && (error as? URLError)?.code != .cancelled {
                await AppLogger.shared.log(.metadata, "iTunes search failed: \(error.localizedDescription)")
            }
            return []
        }
    }

    static func searchAlbums(query: String, limit: Int = 15, country: String? = nil) async -> [PublicAlbum] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let primaryCountry = preferredITunesCountry(explicit: country)
        var components = URLComponents(string: "https://itunes.apple.com/search")
        components?.queryItems = [
            URLQueryItem(name: "term", value: trimmed),
            URLQueryItem(name: "media", value: "music"),
            URLQueryItem(name: "entity", value: "album"),
            URLQueryItem(name: "limit", value: String(limit)),
            URLQueryItem(name: "country", value: primaryCountry),
            URLQueryItem(name: "lang", value: "zh_cn"),
        ]
        guard let url = components?.url else { return [] }
        do {
            let (data, _) = try await URLSession.shared.data(for: AudioService.request(url: url, timeout: 10))
            let decoded = try JSONDecoder().decode(ITunesSearchResponse.self, from: data)
            let albums = (decoded.results ?? []).compactMap { $0.asAlbum() }
            if albums.isEmpty && primaryCountry == "cn" {
                return await searchAlbums(query: query, limit: limit, country: "us")
            }
            return albums
        } catch {
            return []
        }
    }

    static func fetchAlbumTracks(collectionID: Int) async -> [Track] {
        if collectionID < 0 {
            return await AggregatedSearchService.fetchNetEaseAlbumTracks(albumID: collectionID)
        }
        let cleanID = String(abs(collectionID))
        for country in ["us", "cn", "hk"] {
            var components = URLComponents(string: "https://itunes.apple.com/lookup")
            components?.queryItems = [
                URLQueryItem(name: "id", value: cleanID),
                URLQueryItem(name: "entity", value: "song"),
                URLQueryItem(name: "limit", value: "100"),
                URLQueryItem(name: "country", value: country),
            ]
            guard let url = components?.url else { continue }
            do {
                let (data, _) = try await URLSession.shared.data(for: AudioService.request(url: url, timeout: 8))
                let decoded = try JSONDecoder().decode(ITunesSearchResponse.self, from: data)
                let tracks = (decoded.results ?? [])
                    .filter { ($0.wrapperType ?? "") == "track" }
                    .compactMap { $0.asTrack() }
                if !tracks.isEmpty {
                    return tracks
                }
            } catch {
                continue
            }
        }
        return []
    }

    /// Fallback album track search when lookup by collectionID returns empty (common for region-restricted singles/EPs).
    static func searchAlbumTracksFallback(albumName: String, artistName: String, artworkURL: URL?) async -> [Track] {
        let cleanAlbum = albumName
            .replacingOccurrences(of: " - Single", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: " - EP", with: "", options: .caseInsensitive)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let query = "\(cleanAlbum) \(artistName)".trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }

        for country in ["cn", "us"] {
            let candidates = await searchTracks(query: query, limit: 25, country: country)
            let albumLower = cleanAlbum.lowercased()
            let exact = candidates.filter {
                $0.album.lowercased().contains(albumLower) || albumLower.contains($0.album.lowercased())
            }
            if !exact.isEmpty {
                return exact.map { t in
                    var copy = t
                    if copy.artworkURL == nil { copy.artworkURL = artworkURL }
                    return copy
                }
            }
            let artistLower = artistName.lowercased()
            let byArtist = candidates.filter { $0.artist.lowercased().contains(artistLower) }
            if !byArtist.isEmpty {
                return Array(byArtist.prefix(10))
            }
        }
        return []
    }

    // MARK: - Apple Music RSS Top Charts

    static func fetchTopCharts(country: String = "cn", limit: Int = 25) async -> [Track] {
        let urlString = "https://rss.applemarketingtools.com/api/v2/\(country)/music/most-played/\(limit)/songs.json"
        if let url = URL(string: urlString) {
            do {
                let (data, response) = try await URLSession.shared.data(for: AudioService.request(url: url, timeout: 10))
                if let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
                    let feed = try JSONDecoder().decode(AppleRSSFeedWrapper.self, from: data)
                    let tracks = (feed.feed?.results ?? []).compactMap { $0.asTrack() }
                    if !tracks.isEmpty {
                        await AppLogger.shared.log(.metadata, "Apple RSS charts (\(country)) -> \(tracks.count) tracks")
                        return tracks
                    }
                }
            } catch {
                await AppLogger.shared.log(.metadata, "Apple RSS charts failed: \(error.localizedDescription)")
            }
        }
        // Fallback to iTunes popular query
        return await searchTracks(query: country == "cn" ? "周杰伦 林俊杰 邓紫棋" : "The Weeknd Taylor Swift", limit: limit, country: country)
    }

    // MARK: - Spotube-style Recommendation Engine (local history + iTunes / Spotify)

    static func buildRecommendations(
        recent: [Track],
        liked: [Track],
        spotifyRecommendations: [Track]
    ) async -> [Track] {
        var combined: [Track] = spotifyRecommendations
        var seen = Set(combined.map { "\($0.title.lowercased())|\($0.artist.lowercased())" })

        let seeds = Array((liked + recent).prefix(4))
        var seedArtists: [String] = []
        for s in seeds where !s.artist.isEmpty && s.artist != "SoundHelix" {
            if !seedArtists.contains(s.artist) {
                seedArtists.append(s.artist)
            }
        }
        if seedArtists.isEmpty {
            seedArtists = ["周杰伦", "Taylor Swift", "陈奕迅"]
        }

        for artist in seedArtists.prefix(3) {
            let found = await searchTracks(query: artist, limit: 8)
            for item in found {
                let key = "\(item.title.lowercased())|\(item.artist.lowercased())"
                if !seen.contains(key) {
                    seen.insert(key)
                    combined.append(item)
                }
            }
        }

        if combined.count < 12 {
            let charts = await fetchTopCharts(limit: 15)
            for item in charts {
                let key = "\(item.title.lowercased())|\(item.artist.lowercased())"
                if !seen.contains(key) {
                    seen.insert(key)
                    combined.append(item)
                }
            }
        }
        return Array(combined.prefix(25))
    }

    // MARK: - Public Spotify Playlist Link Importer (no login required!)

    static func extractSpotifyPlaylistID(from input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("spotify:playlist:") {
            return String(trimmed.dropFirst("spotify:playlist:".count))
        }
        if let url = URL(string: trimmed),
           let host = url.host, host.contains("spotify.com") {
            let parts = url.pathComponents
            if let idx = parts.firstIndex(of: "playlist"), idx + 1 < parts.count {
                return parts[idx + 1]
            }
        }
        if trimmed.range(of: #"^[A-Za-z0-9]{22}$"#, options: .regularExpression) != nil {
            return trimmed
        }
        return nil
    }

    static func fetchPublicSpotifyPlaylist(id: String) async -> (name: String, tracks: [Track])? {
        guard let url = URL(string: "https://open.spotify.com/embed/playlist/\(id)") else { return nil }
        var req = AudioService.request(url: url, timeout: 12)
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        do {
            let (data, _) = try await URLSession.shared.data(for: req)
            guard let html = String(data: data, encoding: .utf8) else { return nil }
            guard let startRange = html.range(of: "<script id=\"__NEXT_DATA__\" type=\"application/json\">"),
                  let endRange = html.range(of: "</script>", range: startRange.upperBound..<html.endIndex)
            else {
                await AppLogger.shared.log(.spotify, "Embed __NEXT_DATA__ not found for playlist \(id)")
                return nil
            }
            let jsonText = String(html[startRange.upperBound..<endRange.lowerBound])
            guard let jsonData = jsonText.data(using: .utf8) else { return nil }
            let root = try JSONSerialization.jsonObject(with: jsonData) as? [String: Any]
            let props = root?["props"] as? [String: Any]
            let pageProps = props?["pageProps"] as? [String: Any]
            let state = pageProps?["state"] as? [String: Any]
            let dataObj = state?["data"] as? [String: Any]
            let entity = dataObj?["entity"] as? [String: Any]
            let name = (entity?["name"] as? String) ?? "Spotify 导入歌单"
            let trackList = (entity?["trackList"] as? [[String: Any]]) ?? []
            var tracks: [Track] = []
            for item in trackList {
                let title = (item["title"] as? String) ?? ""
                let subtitle = (item["subtitle"] as? String) ?? ""
                let durationMs = (item["duration"] as? Double) ?? 0
                let uri = (item["uri"] as? String) ?? UUID().uuidString
                guard !title.isEmpty else { continue }
                tracks.append(Track(
                    id: "sp:\(uri)",
                    title: title,
                    artist: subtitle,
                    album: name,
                    duration: durationMs > 0 ? durationMs / 1000.0 : nil
                ))
            }
            await AppLogger.shared.log(.spotify, "Public playlist '\(name)' imported: \(tracks.count) tracks")
            return tracks.isEmpty ? nil : (name, tracks)
        } catch {
            await AppLogger.shared.log(.spotify, "Public playlist import error: \(error.localizedDescription)")
            return nil
        }
    }
}

// MARK: - Models for PublicMetadataService

struct PublicAlbum: Identifiable, Hashable, Sendable {
    let id: Int
    let title: String
    let artist: String
    let artworkURL: URL?
    let trackCount: Int
    let releaseYear: String?
    var spotifyAlbumID: String? = nil

    var name: String { title }
}

private struct ITunesSearchResponse: Decodable {
    var results: [ITunesItem]?
}

private struct ITunesItem: Decodable {
    var wrapperType: String?
    var trackId: Int?
    var collectionId: Int?
    var trackName: String?
    var collectionName: String?
    var artistName: String?
    var artworkUrl100: String?
    var trackTimeMillis: Double?
    var previewUrl: String?
    var trackCount: Int?
    var releaseDate: String?

    private static func highResArtwork(_ raw: String?) -> URL? {
        guard let raw, !raw.isEmpty, let url = URL(string: raw) else { return nil }
        return ArtworkURLUpgrader.upgrade(url)
    }

    func asTrack() -> Track? {
        guard let title = trackName, !title.isEmpty else { return nil }
        let id = trackId.map { "itunes:\($0)" } ?? "itunes:\(title):\(artistName ?? "")"
        return Track(
            id: id,
            title: title,
            artist: artistName ?? "未知艺人",
            album: collectionName ?? "",
            duration: trackTimeMillis.map { $0 / 1000.0 },
            artworkURL: Self.highResArtwork(artworkUrl100),
            directAudioURL: nil
        )
    }

    func asAlbum() -> PublicAlbum? {
        guard let cid = collectionId, let name = collectionName, !name.isEmpty else { return nil }
        let year = releaseDate.map { String($0.prefix(4)) }
        return PublicAlbum(
            id: cid,
            title: name,
            artist: artistName ?? "未知艺人",
            artworkURL: Self.highResArtwork(artworkUrl100),
            trackCount: trackCount ?? 0,
            releaseYear: year
        )
    }
}

private struct AppleRSSFeedWrapper: Decodable {
    var feed: AppleRSSFeed?
}

private struct AppleRSSFeed: Decodable {
    var results: [AppleRSSItem]?
}

private struct AppleRSSItem: Decodable {
    var id: String?
    var name: String?
    var artistName: String?
    var artworkUrl100: String?

    func asTrack() -> Track? {
        guard let name, !name.isEmpty else { return nil }
        let art = artworkUrl100.flatMap { URL(string: $0) }
        return Track(
            id: "rss:\(id ?? name)",
            title: name,
            artist: artistName ?? "未知艺人",
            album: "热门排行榜",
            duration: nil,
            artworkURL: ArtworkURLUpgrader.upgrade(art)
        )
    }
}
