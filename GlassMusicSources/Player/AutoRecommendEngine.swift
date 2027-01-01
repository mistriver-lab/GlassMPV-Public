import Foundation

// MARK: - Infinite Autoplay / Similar-Song Radio Recommendation Engine

enum AutoRecommendEngine {
    /// Generates a fresh batch of similar/discovery tracks seeded from the currently playing track,
    /// strictly excluding tracks already in the queue or recently played, and spread by artist via `ShuffleEngine`.
    static func fetchRelatedTracks(
        seed: Track,
        excludingIDs: Set<String>,
        excludingTitleKeys: Set<String>,
        limit: Int = 8
    ) async -> [Track] {
        let targetLimit = max(1, limit)
        var pool: [Track] = []

        // Run Spotify Seed-to-Playlist Radio (authentic Spotify algorithm), NetEase collaborative-filtering
        // similar songs, and same-artist discovery concurrently.
        // 给 Spotify 电台请求加 4.5s 上限，避免网络抖动拖慢整批电台/相似推荐加载。
        async let spotifyTask: [Track]? = AudioService.withTimeout(seconds: 4.5) {
            await fetchSpotifyAlgorithmTracks(for: seed)
        }
        async let simiTask: [Track]? = AudioService.withTimeout(seconds: 4.5) {
            await fetchNetEaseSimilarSongs(for: seed)
        }
        async let artistTask: [Track]? = AudioService.withTimeout(seconds: 4.5) {
            await fetchArtistDiscovery(for: seed)
        }

        let spotifyTracks = (await spotifyTask) ?? []
        let simiTracks = (await simiTask) ?? []
        let artistTracks = (await artistTask) ?? []

        // Prioritize Spotify algorithmic radio tracks first when available, then NetEase collaborative filtering.
        pool.append(contentsOf: spotifyTracks)
        pool.append(contentsOf: simiTracks)
        // Cap same-artist songs to at most 2 so infinite radio feels exploratory rather than an artist loop.
        pool.append(contentsOf: artistTracks.shuffled().prefix(3))

        var filtered = deduplicate(
            candidates: pool,
            excludingIDs: excludingIDs,
            excludingTitleKeys: excludingTitleKeys,
            seedArtist: seed.displayArtist
        )

        // Fallback to multi-platform trending charts when seed-based pool is small.
        if filtered.count < targetLimit {
            async let neHot: [Track]? = AudioService.withTimeout(seconds: 4.5) {
                await NetEaseSyncPlugin.fetchHotChartTracks(limit: 24)
            }
            async let qqHot: [Track]? = AudioService.withTimeout(seconds: 4.5) {
                await QQMusicSyncPlugin.fetchHotChartTracks(limit: 20)
            }
            let fallbackPool = ((await neHot) ?? []) + ((await qqHot) ?? [])
            let extra = deduplicate(
                candidates: fallbackPool.shuffled(),
                excludingIDs: excludingIDs.union(filtered.map(\.id)),
                excludingTitleKeys: excludingTitleKeys.union(filtered.map(titleKey(for:))),
                seedArtist: nil
            )
            filtered.append(contentsOf: extra)
        }

        let spread = ShuffleEngine.spreadTracks(filtered)
        return Array(spread.prefix(targetLimit))
    }

    static func titleKey(for track: Track) -> String {
        let t = track.displayTitle
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: #"\s*[\(\[（【].*?[\)\]）】]"#, with: "", options: .regularExpression)
        let a = track.displayArtist
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return "\(t)||\(a)"
    }

    private static func deduplicate(
        candidates: [Track],
        excludingIDs: Set<String>,
        excludingTitleKeys: Set<String>,
        seedArtist: String?
    ) -> [Track] {
        var seenIDs = excludingIDs
        var seenKeys = excludingTitleKeys
        var artistCounts: [String: Int] = [:]
        var result: [Track] = []

        for track in candidates {
            let key = titleKey(for: track)
            guard !track.displayTitle.isEmpty,
                  seenIDs.insert(track.id).inserted,
                  seenKeys.insert(key).inserted else {
                continue
            }
            let artistNorm = track.displayArtist.lowercased()
            let maxPerArtist = (seedArtist != nil && artistNorm == seedArtist?.lowercased()) ? 2 : 3
            let currentCount = artistCounts[artistNorm, default: 0]
            if currentCount >= maxPerArtist { continue }
            artistCounts[artistNorm] = currentCount + 1
            result.append(track)
        }
        return result
    }

    // MARK: - Spotify Seed-to-Playlist Radio Algorithm

    /// Fetches Spotify's own algorithmic Track Radio (`inspiredby-mix/v2/seed_to_playlist`)
    /// when a Spotify Bearer token is available, then loads its tracks via Spotify Embed.
    static func fetchSpotifyAlgorithmTracks(for seed: Track) async -> [Track] {
        guard let token = KeychainStore.readOrMigrate(
            keychainKey: "GlassMusic.spotify.accessToken",
            legacyDefaultsKey: "GlassMusic.spotify.accessToken"
        )?.trimmingCharacters(in: .whitespacesAndNewlines),
              !token.isEmpty else {
            return []
        }

        var spTrackID: String?
        if seed.id.hasPrefix("sp:") {
            let raw = String(seed.id.dropFirst(3))
            if !raw.isEmpty, !raw.hasPrefix("embed_") {
                spTrackID = raw
            }
        }
        if spTrackID == nil {
            spTrackID = await lookupSpotifyTrackID(title: seed.displayTitle, artist: seed.displayArtist, token: token)
        }
        guard let spTrackID else { return [] }

        guard let radioPlaylistID = await resolveSpotifyRadioPlaylistID(trackID: spTrackID, token: token) else {
            return []
        }

        let rawCookie = KeychainStore.read(forKey: LoginPlatform.spotify.keychainKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let cookieHeader: String? = (rawCookie?.isEmpty == false)
            ? (rawCookie!.contains("sp_dc=") ? rawCookie! : "sp_dc=\(rawCookie!)")
            : nil

        return await SpotifyService.fetchEmbedPlaylistTracks(playlistID: radioPlaylistID, cookieHeader: cookieHeader)
    }

    private static func lookupSpotifyTrackID(title: String, artist: String, token: String) async -> String? {
        let query = "\(title) \(artist)".trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty,
              let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://api.spotify.com/v1/search?q=\(encoded)&type=track&limit=1") else {
            return nil
        }
        var req = URLRequest(url: url, timeoutInterval: 3.5)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tracks = root["tracks"] as? [String: Any],
                  let items = tracks["items"] as? [[String: Any]],
                  let firstID = items.first?["id"] as? String, !firstID.isEmpty else {
                return nil
            }
            return firstID
        } catch {
            return nil
        }
    }

    /// Calls Spotify's `spclient` Seed-to-Playlist Radio endpoint to get the authentic
    /// Spotify algorithmic Track Radio playlist ID (`37i9dQZF1E8...`) for a given track.
    static func resolveSpotifyRadioPlaylistID(trackID: String, token: String) async -> String? {
        guard let encodedID = trackID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              !encodedID.isEmpty,
              let url = URL(string: "https://spclient.wg.spotify.com/inspiredby-mix/v2/seed_to_playlist/spotify:track:\(encodedID)?response-format=json") else {
            return nil
        }
        var req = URLRequest(url: url, timeoutInterval: 3.5)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return nil
            }
            return parseSpotifyRadioPlaylistID(from: data)
        } catch {
            return nil
        }
    }

    /// Pure deterministic parser for Spotify `seed_to_playlist` JSON response.
    static func parseSpotifyRadioPlaylistID(from data: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let mediaItems = root["mediaItems"] as? [[String: Any]],
              let uri = mediaItems.first?["uri"] as? String,
              uri.hasPrefix("spotify:playlist:") else {
            return nil
        }
        let pid = String(uri.dropFirst("spotify:playlist:".count))
        return pid.isEmpty ? nil : pid
    }

    private static func fetchNetEaseSimilarSongs(for seed: Track) async -> [Track] {
        var songID: String?
        if seed.id.hasPrefix("ne:") {
            let raw = String(seed.id.dropFirst(3))
            if raw.allSatisfy(\.isNumber), !raw.isEmpty {
                songID = raw
            }
        }
        if songID == nil {
            songID = await lookupNetEaseSongID(title: seed.displayTitle, artist: seed.displayArtist)
        }
        guard let songID,
              let url = URL(string: "https://music.163.com/api/discovery/simiSong?id=\(songID)") else {
            return []
        }
        var req = AudioService.request(url: url, timeout: 8)
        req.setValue("https://music.163.com", forHTTPHeaderField: "Referer")
        if let cookie = AudioService.neteaseCookieHeader() {
            req.setValue(cookie, forHTTPHeaderField: "Cookie")
        }
        do {
            let (data, _) = try await URLSession.shared.data(for: req)
            let decoded = try JSONDecoder().decode(NESimiSongResponse.self, from: data)
            return (decoded.songs ?? []).compactMap { item -> Track? in
                guard let id = item.id, let name = item.name, !name.isEmpty else { return nil }
                let artists = (item.artists ?? []).compactMap(\.name).joined(separator: " / ")
                let albumName = item.album?.name ?? ""
                let artURL = item.album?.picUrl.flatMap { URL(string: $0) }.flatMap { ArtworkURLUpgrader.upgrade($0) }
                let dur = item.duration.map { $0 / 1000.0 }
                return Track(
                    id: "ne:\(id)",
                    title: name,
                    artist: artists.isEmpty ? "未知艺人" : artists,
                    album: albumName,
                    duration: dur,
                    artworkURL: artURL
                )
            }
        } catch {
            return []
        }
    }

    private static func lookupNetEaseSongID(title: String, artist: String) async -> String? {
        let query = "\(title) \(artist)".trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty,
              let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://music.163.com/api/search/get/web?s=\(encoded)&type=1&limit=3") else {
            return nil
        }
        var req = AudioService.request(url: url, timeout: 6)
        req.setValue("https://music.163.com", forHTTPHeaderField: "Referer")
        do {
            let (data, _) = try await URLSession.shared.data(for: req)
            let decoded = try JSONDecoder().decode(NESearchBriefResponse.self, from: data)
            if let firstID = decoded.result?.songs?.first?.id {
                return String(firstID)
            }
        } catch {}
        return nil
    }

    private actor ArtistDiscoveryCache {
        static let shared = ArtistDiscoveryCache()
        private var cache: [String: (tracks: [Track], fetchedAt: Date)] = [:]
        private let ttl: TimeInterval = 600

        func get(_ key: String) -> [Track]? {
            guard let entry = cache[key], Date().timeIntervalSince(entry.fetchedAt) < ttl else { return nil }
            return entry.tracks
        }

        func set(_ key: String, tracks: [Track]) {
            cache[key] = (tracks, Date())
        }
    }

    /// Extracts primary artist for discovery search (e.g. `"Max李玄 / PanT"` -> `"Max李玄"`).
    static func primaryArtistQuery(from rawArtist: String) -> String {
        let separators = [" / ", "/", "、", " & ", ",", "，", " feat.", " ft."]
        var candidate = rawArtist.trimmingCharacters(in: .whitespacesAndNewlines)
        for sep in separators {
            if let range = candidate.range(of: sep, options: .caseInsensitive) {
                candidate = String(candidate[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return candidate
    }

    private static func fetchArtistDiscovery(for seed: Track) async -> [Track] {
        let artist = primaryArtistQuery(from: seed.displayArtist)
        guard !artist.isEmpty, artist != "未知艺人" else { return [] }
        let cacheKey = artist.lowercased()
        if let cached = await ArtistDiscoveryCache.shared.get(cacheKey) {
            return cached
        }
        let fetched = await PublicMetadataService.searchTracks(query: artist, limit: 12, country: "cn")
        await ArtistDiscoveryCache.shared.set(cacheKey, tracks: fetched)
        return fetched
    }
}

private struct NESimiSongResponse: Decodable {
    struct Artist: Decodable { var name: String? }
    struct Album: Decodable { var name: String?; var picUrl: String? }
    struct Song: Decodable {
        var id: Int?
        var name: String?
        var duration: Double?
        var artists: [Artist]?
        var album: Album?
    }
    var songs: [Song]?
}

private struct NESearchBriefResponse: Decodable {
    struct Song: Decodable { var id: Int? }
    struct Result: Decodable { var songs: [Song]? }
    var result: Result?
}
