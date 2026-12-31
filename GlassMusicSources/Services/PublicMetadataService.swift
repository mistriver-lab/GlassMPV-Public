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
            if !granted { return false }
            if Date() < cooldownUntil {
                // Slot ownership was transferred by release() without decrementing activeCount;
                // release it before exiting so activeCount never leaks permanently.
                release()
                return false
            }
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

private actor ITunesQueryCache {
    static let shared = ITunesQueryCache()
    private struct TrackEntry {
        let tracks: [Track]
        let savedAt: Date
    }
    private var searchCache: [String: TrackEntry] = [:]
    private var albumCache: [String: TrackEntry] = [:]
    private let ttl: TimeInterval = 300

    func cachedSearch(key: String) -> [Track]? {
        guard let entry = searchCache[key], Date().timeIntervalSince(entry.savedAt) < ttl else { return nil }
        return entry.tracks
    }

    func storeSearch(key: String, tracks: [Track]) {
        if searchCache.count > 120 { searchCache.removeAll() }
        searchCache[key] = TrackEntry(tracks: tracks, savedAt: Date())
    }

    func cachedAlbum(key: String) -> [Track]? {
        guard let entry = albumCache[key], Date().timeIntervalSince(entry.savedAt) < ttl else { return nil }
        return entry.tracks
    }

    func storeAlbum(key: String, tracks: [Track]) {
        if albumCache.count > 80 { albumCache.removeAll() }
        albumCache[key] = TrackEntry(tracks: tracks, savedAt: Date())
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
        let hasCJK = trimmed.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
        let primaryCountry = explicitCountryOrBest(explicit: country, preferCJK: hasCJK)
        let primary = await performSearchTracksRequest(trimmed: trimmed, limit: limit, country: primaryCountry)
        if primary.isEmpty && primaryCountry != "us" {
            let cooling = await ITunesRateLimiter.shared.isCoolingDown()
            if !cooling {
                return await performSearchTracksRequest(trimmed: trimmed, limit: limit, country: "us")
            }
        }
        return primary
    }

    /// Apple Music 搜索（默认优先 `country=cn&lang=zh_cn`；当海外代理等网络环境下国区返回 0 结果时，
    /// 自动无缝回退尝试 `hk` / `us` 并保持中文展示，避免“周杰伦”等华语热门检索出现 0 结果）。
    static func searchAppleMusicCN(
        query: String,
        limit: Int = 25,
        offset: Int = 0
    ) async -> (tracks: [Track], albums: [PublicAlbum], artists: [AggregatedArtist]) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ([], [], []) }

        let primaryCountry = "cn"
        let primaryResult = await performAppleMusicRegionSearch(trimmed: trimmed, limit: limit, offset: offset, country: primaryCountry)
        if !primaryResult.tracks.isEmpty || !primaryResult.albums.isEmpty || !primaryResult.artists.isEmpty {
            return primaryResult
        }

        // Fallback to HK -> US when CN returns empty (common under JP/SG/US overseas proxies).
        let cooling = await ITunesRateLimiter.shared.isCoolingDown()
        guard !cooling else { return primaryResult }
        for fallbackCountry in ["hk", "us"] {
            let fallback = await performAppleMusicRegionSearch(trimmed: trimmed, limit: limit, offset: offset, country: fallbackCountry)
            if !fallback.tracks.isEmpty || !fallback.albums.isEmpty || !fallback.artists.isEmpty {
                await AppLogger.shared.log(.metadata, "iTunes search '\(trimmed)' fallback (\(fallbackCountry)) -> \(fallback.tracks.count) tracks")
                return fallback
            }
        }
        return primaryResult
    }

    private static func performAppleMusicRegionSearch(
        trimmed: String,
        limit: Int,
        offset: Int,
        country: String
    ) async -> (tracks: [Track], albums: [PublicAlbum], artists: [AggregatedArtist]) {
        let regionLabel = country == "cn" ? "Apple Music 国区" : "Apple Music"
        async let tracksTask = performSearchTracksRequest(trimmed: trimmed, limit: limit, country: country, offset: offset)
        async let albumsTask: [PublicAlbum] = offset == 0
            ? performStrictCountryAlbumSearch(trimmed: trimmed, limit: 20, country: country)
            : []
        async let artistsTask: [ITunesItem] = offset == 0
            ? performStrictCountryArtistSearch(trimmed: trimmed, limit: 15, country: country)
            : []

        let (tracks, albums, rawArtists) = await (tracksTask, albumsTask, artistsTask)
        guard offset == 0 else { return (tracks, [], []) }

        // 建立艺人名 -> 高清封面的快速索引，补全 iTunes musicArtist 接口默认无头像的短板
        var artworkByArtist: [String: URL] = [:]
        for track in tracks {
            guard let art = track.artworkURL else { continue }
            for part in track.artistList {
                let key = ArtistNormalizer.toSimplifiedChinese(ArtistNormalizer.normalizeSingle(part)).lowercased()
                if !key.isEmpty, artworkByArtist[key] == nil {
                    artworkByArtist[key] = art
                }
            }
        }
        for album in albums {
            guard let art = album.artworkURL else { continue }
            let key = ArtistNormalizer.toSimplifiedChinese(ArtistNormalizer.normalizeSingle(album.artist)).lowercased()
            if !key.isEmpty, artworkByArtist[key] == nil {
                artworkByArtist[key] = art
            }
        }

        var artists: [AggregatedArtist] = []
        var seen = Set<String>()
        for item in rawArtists {
            guard let rawName = item.artistName, !rawName.isEmpty else { continue }
            let norm = ArtistNormalizer.normalizeSingle(rawName)
            let key = ArtistNormalizer.toSimplifiedChinese(norm).lowercased()
            guard !key.isEmpty, seen.insert(key).inserted else { continue }
            let aid = item.artistId.map { "itunes:\(country):artist:\($0)" } ?? "itunes:\(country):artist:\(key)"
            artists.append(
                AggregatedArtist(
                    id: aid,
                    name: TextDisplayConverter.display(norm),
                    artworkURL: artworkByArtist[key],
                    albumCount: nil,
                    trackCount: nil,
                    sourceLabel: regionLabel
                )
            )
            if artists.count >= 12 { break }
        }

        // 若 musicArtist 接口返回较少，用歌曲里的主艺人补齐
        if artists.count < 4 {
            for track in tracks {
                for artistName in track.artistList {
                    let norm = ArtistNormalizer.normalizeSingle(artistName)
                    let key = ArtistNormalizer.toSimplifiedChinese(norm).lowercased()
                    guard !key.isEmpty, seen.insert(key).inserted else { continue }
                    artists.append(
                        AggregatedArtist(
                            id: "itunes:\(country):artist:\(key)",
                            name: TextDisplayConverter.display(norm),
                            artworkURL: track.artworkURL,
                            albumCount: nil,
                            trackCount: nil,
                            sourceLabel: regionLabel
                        )
                    )
                    if artists.count >= 12 { break }
                }
                if artists.count >= 12 { break }
            }
        }

        return (tracks, albums, artists)
    }

    private static func performStrictCountryAlbumSearch(trimmed: String, limit: Int, country: String) async -> [PublicAlbum] {
        guard await ITunesRateLimiter.shared.acquire() else { return [] }
        defer { Task { await ITunesRateLimiter.shared.release() } }
        var components = URLComponents(string: "https://itunes.apple.com/search")
        components?.queryItems = [
            URLQueryItem(name: "term", value: trimmed),
            URLQueryItem(name: "media", value: "music"),
            URLQueryItem(name: "entity", value: "album"),
            URLQueryItem(name: "limit", value: String(limit)),
            URLQueryItem(name: "country", value: country),
            URLQueryItem(name: "lang", value: "zh_cn"),
        ]
        guard let url = components?.url else { return [] }
        do {
            let (data, response) = try await URLSession.shared.data(for: AudioService.request(url: url, timeout: 10))
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { return [] }
            let decoded = try JSONDecoder().decode(ITunesSearchResponse.self, from: data)
            return (decoded.results ?? []).compactMap { $0.asAlbum() }
        } catch {
            return []
        }
    }

    private static func performStrictCountryArtistSearch(trimmed: String, limit: Int, country: String) async -> [ITunesItem] {
        guard await ITunesRateLimiter.shared.acquire() else { return [] }
        defer { Task { await ITunesRateLimiter.shared.release() } }
        var components = URLComponents(string: "https://itunes.apple.com/search")
        components?.queryItems = [
            URLQueryItem(name: "term", value: trimmed),
            URLQueryItem(name: "media", value: "music"),
            URLQueryItem(name: "entity", value: "musicArtist"),
            URLQueryItem(name: "limit", value: String(limit)),
            URLQueryItem(name: "country", value: country),
            URLQueryItem(name: "lang", value: "zh_cn"),
        ]
        guard let url = components?.url else { return [] }
        do {
            let (data, response) = try await URLSession.shared.data(for: AudioService.request(url: url, timeout: 10))
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { return [] }
            let decoded = try JSONDecoder().decode(ITunesSearchResponse.self, from: data)
            return decoded.results ?? []
        } catch {
            return []
        }
    }

    private static func explicitCountryOrBest(explicit: String?, preferCJK: Bool) -> String {
        if let explicit, !explicit.isEmpty { return explicit }
        // For Chinese queries, prefer "hk"/"cn" first so Apple/iTunes returns Chinese album & artist names
        // instead of romanized/English US catalog titles (e.g. "Re Gone - Single" / "Wang Enxin Est").
        if preferCJK {
            return NetworkRegionDetector.canUseOverseas ? "hk" : "cn"
        }
        return preferredITunesCountry(explicit: nil)
    }

    /// Searches iTunes for the exact album of a track with strict title + artist verification and real collectionId.
    static func searchExactAlbumForTrack(title: String, artist: String, fallbackArtwork: URL?) async -> PublicAlbum? {
        let cleanTitle = ArtistNormalizer.cleanTitleForSearch(title)
        let primaryArtist = ArtistNormalizer.primaryArtist(from: artist)
        let query = "\(cleanTitle) \(primaryArtist)".trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return nil }
        let hasCJK = query.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
        let hasKana = query.unicodeScalars.contains { (0x3040...0x30FF).contains($0.value) }
        // 移除美区 (us) 商店依赖，优先使用华语区/港台区元数据，避免中文歌被匹配到英文 OST/合辑
        let countries: [String]
        if NetworkRegionDetector.canUseOverseas {
            countries = hasKana ? ["jp", "tw", "hk"] : ["tw", "hk", "cn"]
        } else {
            countries = ["cn", "hk", "tw"]
        }

        let normTitle = ArtistNormalizer.toSimplifiedChinese(cleanTitle).lowercased().filter { $0.isLetter || $0.isNumber }
        let normArtist = ArtistNormalizer.toSimplifiedChinese(primaryArtist).lowercased().filter { $0.isLetter || $0.isNumber }
        let titleMentionsOST = SpotifyService.isSoundtrackOrCompilationName(cleanTitle)

        var seenCountries = Set<String>()
        for country in countries where seenCountries.insert(country).inserted {
            guard await ITunesRateLimiter.shared.acquire() else { break }
            defer { Task { await ITunesRateLimiter.shared.release() } }
            var components = URLComponents(string: "https://itunes.apple.com/search")
            components?.queryItems = [
                URLQueryItem(name: "term", value: query),
                URLQueryItem(name: "media", value: "music"),
                URLQueryItem(name: "entity", value: "song"),
                URLQueryItem(name: "limit", value: "12"),
                URLQueryItem(name: "country", value: country),
                URLQueryItem(name: "lang", value: "zh_cn"),
            ]
            guard let url = components?.url else { continue }
            do {
                let (data, response) = try await URLSession.shared.data(for: AudioService.request(url: url, timeout: 8))
                if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { continue }
                let decoded = try JSONDecoder().decode(ITunesSearchResponse.self, from: data)
                let items = decoded.results ?? []
                let scored: [(item: ITunesItem, score: Int)] = items.compactMap { item in
                    guard let colName = item.collectionName, !colName.isEmpty,
                          let tName = item.trackName, !tName.isEmpty else { return nil }
                    let ct = ArtistNormalizer.toSimplifiedChinese(ArtistNormalizer.cleanTitleForSearch(tName)).lowercased().filter { $0.isLetter || $0.isNumber }
                    let ca = ArtistNormalizer.toSimplifiedChinese(item.artistName ?? "").lowercased().filter { $0.isLetter || $0.isNumber }
                    let titleExact = !normTitle.isEmpty && ct == normTitle
                    let titleOK = titleExact || (!normTitle.isEmpty && (ct.contains(normTitle) || normTitle.contains(ct)))
                    let artistOK = normArtist.isEmpty || ca.contains(normArtist) || normArtist.contains(ca)
                    guard titleOK && artistOK else { return nil }

                    var score = titleExact ? 40 : 20
                    if !titleMentionsOST && SpotifyService.isSoundtrackOrCompilationName(colName) {
                        score -= 50
                    }
                    if hasCJK && ArtistNormalizer.containsChinese(colName) {
                        score += 15
                    }
                    if (item.trackCount ?? 0) >= 5 {
                        score += 8
                    }
                    return (item, score)
                }
                if let matched = scored.max(by: { $0.score < $1.score })?.item {
                    let artURL = matched.artworkUrl100.flatMap { URL(string: $0) }.flatMap { ArtworkURLUpgrader.upgrade($0) }
                    return PublicAlbum(
                        id: matched.collectionId ?? 0,
                        title: TextDisplayConverter.display(matched.collectionName ?? ""),
                        artist: TextDisplayConverter.display(matched.artistName ?? artist),
                        artworkURL: artURL ?? fallbackArtwork,
                        trackCount: matched.trackCount ?? 0,
                        releaseYear: matched.releaseDate.map { String($0.prefix(4)) },
                        spotifyAlbumID: nil
                    )
                }
            } catch {
                continue
            }
        }
        return nil
    }

    private static func performSearchTracksRequest(trimmed: String, limit: Int, country: String, offset: Int = 0) async -> [Track] {
        let cacheKey = "\(country)|\(limit)|\(offset)|\(trimmed.lowercased())"
        if let cached = await ITunesQueryCache.shared.cachedSearch(key: cacheKey) {
            return cached
        }
        guard await ITunesRateLimiter.shared.acquire() else { return [] }
        defer { Task { await ITunesRateLimiter.shared.release() } }

        var components = URLComponents(string: "https://itunes.apple.com/search")
        var queryItems = [
            URLQueryItem(name: "term", value: trimmed),
            URLQueryItem(name: "media", value: "music"),
            URLQueryItem(name: "entity", value: "song"),
            URLQueryItem(name: "limit", value: String(limit)),
            URLQueryItem(name: "country", value: country),
            URLQueryItem(name: "lang", value: "zh_cn"),
        ]
        if offset > 0 {
            queryItems.append(URLQueryItem(name: "offset", value: String(offset)))
        }
        components?.queryItems = queryItems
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
            if !tracks.isEmpty {
                await ITunesQueryCache.shared.storeSearch(key: cacheKey, tracks: tracks)
            }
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
        let hasCJK = trimmed.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
        let primaryCountry = explicitCountryOrBest(explicit: country, preferCJK: hasCJK)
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
            if albums.isEmpty && primaryCountry != "us" {
                return await searchAlbums(query: query, limit: limit, country: "us")
            }
            return albums
        } catch {
            return []
        }
    }

    static func fetchAlbumTracks(collectionID: Int, preferCJK: Bool = false) async -> [Track] {
        if collectionID == 0 { return [] }
        if collectionID < 0 {
            return await AggregatedSearchService.fetchNetEaseAlbumTracks(albumID: collectionID)
        }
        let cleanID = String(abs(collectionID))
        let cacheKey = "id:\(cleanID):\(preferCJK ? "cjk" : "std")"
        if let cached = await ITunesQueryCache.shared.cachedAlbum(key: cacheKey) {
            return cached
        }
        let countries: [String]
        if preferCJK {
            countries = NetworkRegionDetector.canUseOverseas ? ["tw", "hk", "cn"] : ["cn", "hk", "tw"]
        } else {
            countries = NetworkRegionDetector.canUseOverseas ? ["tw", "hk", "jp"] : ["cn", "hk", "tw"]
        }
        var fallbackTracks: [Track] = []
        for country in countries {
            var components = URLComponents(string: "https://itunes.apple.com/lookup")
            var queryItems = [
                URLQueryItem(name: "id", value: cleanID),
                URLQueryItem(name: "entity", value: "song"),
                URLQueryItem(name: "limit", value: "100"),
                URLQueryItem(name: "country", value: country),
            ]
            if preferCJK || country == "cn" || country == "hk" || country == "tw" {
                queryItems.append(URLQueryItem(name: "lang", value: "zh_cn"))
            }
            components?.queryItems = queryItems
            guard let url = components?.url else { continue }
            do {
                let (data, _) = try await URLSession.shared.data(for: AudioService.request(url: url, timeout: 8))
                let decoded = try JSONDecoder().decode(ITunesSearchResponse.self, from: data)
                let tracks = (decoded.results ?? [])
                    .filter { ($0.wrapperType ?? "") == "track" }
                    .compactMap { $0.asTrack() }
                if !tracks.isEmpty {
                    if preferCJK {
                        let hasChineseTrack = tracks.contains { ArtistNormalizer.containsChinese($0.title) }
                        if hasChineseTrack {
                            await ITunesQueryCache.shared.storeAlbum(key: cacheKey, tracks: tracks)
                            return tracks
                        }
                        if fallbackTracks.isEmpty {
                            fallbackTracks = tracks
                        }
                        continue
                    }
                    await ITunesQueryCache.shared.storeAlbum(key: cacheKey, tracks: tracks)
                    return tracks
                }
            } catch {
                continue
            }
        }
        if !fallbackTracks.isEmpty {
            await ITunesQueryCache.shared.storeAlbum(key: cacheKey, tracks: fallbackTracks)
            return fallbackTracks
        }
        return []
    }

    /// Fallback album track search when lookup by collectionID returns empty (common for region-restricted
    /// or cross-language Japanese/Chinese/English albums such as anime OSTs).
    static func searchAlbumTracksFallback(albumName: String, artistName: String, artworkURL: URL?) async -> [Track] {
        let cleanAlbum = albumName
            .replacingOccurrences(of: " - Single", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: " - EP", with: "", options: .caseInsensitive)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let query = "\(cleanAlbum) \(artistName)".trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }

        let fallbackCacheKey = "fb:\(query.lowercased())"
        if let cached = await ITunesQueryCache.shared.cachedAlbum(key: fallbackCacheKey) {
            return cached
        }

        let hasKana = query.unicodeScalars.contains { (0x3040...0x30FF).contains($0.value) }
        let hasCJK = query.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
        let countries: [String]
        if NetworkRegionDetector.canUseOverseas {
            countries = hasKana ? ["jp", "hk", "us"] : (hasCJK ? ["hk", "us", "jp"] : ["us", "hk"])
        } else {
            countries = hasKana ? ["jp", "cn", "hk", "us"] : ["cn", "hk", "us"]
        }

        let normAlbum = ArtistNormalizer.toSimplifiedChinese(cleanAlbum).lowercased().filter { $0.isLetter || $0.isNumber }
        let normArtist = ArtistNormalizer.toSimplifiedChinese(artistName).lowercased().filter { $0.isLetter || $0.isNumber }

        // 1. Prefer real iTunes album search -> lookup by collectionID so cross-language OSTs
        //    (e.g. Japanese query matching English US/HK album title) still return the complete tracklist.
        for country in countries {
            let albumHits = await searchAlbums(query: query, limit: 5, country: country)
            let fallbackHits: [PublicAlbum]
            if albumHits.isEmpty && !cleanAlbum.isEmpty && cleanAlbum != query {
                fallbackHits = await searchAlbums(query: cleanAlbum, limit: 5, country: country)
            } else {
                fallbackHits = albumHits
            }
            if let bestAlbum = fallbackHits.first(where: { $0.id > 0 }) {
                let fullTracks = await fetchAlbumTracks(collectionID: bestAlbum.id, preferCJK: hasCJK)
                if !fullTracks.isEmpty {
                    let result = fullTracks.map { t in
                        var copy = t
                        if copy.artworkURL == nil { copy.artworkURL = artworkURL }
                        return copy
                    }
                    await ITunesQueryCache.shared.storeAlbum(key: fallbackCacheKey, tracks: result)
                    return result
                }
            }
        }

        // 2. Fallback to song search with strict -> relaxed -> dominant-album grouping
        var bestRelaxed: [Track] = []
        for country in countries {
            let candidates = await searchTracks(query: query, limit: 25, country: country)
            guard !candidates.isEmpty else { continue }

            let exact = candidates.filter { cand in
                let ca = ArtistNormalizer.toSimplifiedChinese(cand.album).lowercased().filter { $0.isLetter || $0.isNumber }
                let cart = ArtistNormalizer.toSimplifiedChinese(cand.artist).lowercased().filter { $0.isLetter || $0.isNumber }
                let albumMatch = !normAlbum.isEmpty && (ca.contains(normAlbum) || normAlbum.contains(ca))
                let artistMatch = normArtist.isEmpty || cart.contains(normArtist) || normArtist.contains(cart)
                return albumMatch && artistMatch
            }
            if !exact.isEmpty {
                let result = exact.map { t in
                    var copy = t
                    if copy.artworkURL == nil { copy.artworkURL = artworkURL }
                    return copy
                }
                await ITunesQueryCache.shared.storeAlbum(key: fallbackCacheKey, tracks: result)
                return result
            }

            if bestRelaxed.isEmpty {
                let loose = candidates.filter { cand in
                    let ca = ArtistNormalizer.toSimplifiedChinese(cand.album).lowercased().filter { $0.isLetter || $0.isNumber }
                    let cart = ArtistNormalizer.toSimplifiedChinese(cand.artist).lowercased().filter { $0.isLetter || $0.isNumber }
                    let albumMatch = !normAlbum.isEmpty && (ca.contains(normAlbum) || normAlbum.contains(ca))
                    let artistMatch = !normArtist.isEmpty && (cart.contains(normArtist) || normArtist.contains(cart))
                    return albumMatch || artistMatch
                }
                if !loose.isEmpty {
                    bestRelaxed = loose
                } else {
                    // Cross-language fallback: pick the dominant album returned by iTunes for this exact album query
                    let grouped = Dictionary(grouping: candidates.filter { !$0.album.isEmpty }) {
                        $0.album.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    }
                    if let topGroup = grouped.values.max(by: { $0.count < $1.count }), !topGroup.isEmpty {
                        bestRelaxed = topGroup
                    }
                }
            }
        }

        if !bestRelaxed.isEmpty {
            let result = bestRelaxed.map { t in
                var copy = t
                if copy.artworkURL == nil { copy.artworkURL = artworkURL }
                return copy
            }
            await ITunesQueryCache.shared.storeAlbum(key: fallbackCacheKey, tracks: result)
            return result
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
    var artistId: Int?
    var collectionId: Int?
    var trackName: String?
    var collectionName: String?
    var artistName: String?
    var primaryGenreName: String?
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
            album: "",
            duration: nil,
            artworkURL: ArtworkURLUpgrader.upgrade(art)
        )
    }
}
