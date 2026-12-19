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

        // Run NetEase collaborative-filtering similar songs and same-artist discovery concurrently.
        async let simiTask = fetchNetEaseSimilarSongs(for: seed)
        async let artistTask = fetchArtistDiscovery(for: seed)

        let simiTracks = await simiTask
        let artistTracks = await artistTask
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
            async let neHot = NetEaseSyncPlugin.fetchHotChartTracks(limit: 24)
            async let qqHot = QQMusicSyncPlugin.fetchHotChartTracks(limit: 20)
            let fallbackPool = (await neHot) + (await qqHot)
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
            let maxPerArtist = (seedArtist != nil && artistNorm == seedArtist?.lowercased()) ? 2 : 2
            let currentCount = artistCounts[artistNorm, default: 0]
            if currentCount >= maxPerArtist { continue }
            artistCounts[artistNorm] = currentCount + 1
            result.append(track)
        }
        return result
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

    private static func fetchArtistDiscovery(for seed: Track) async -> [Track] {
        let artist = seed.displayArtist.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !artist.isEmpty, artist != "未知艺人" else { return [] }
        return await PublicMetadataService.searchTracks(query: artist, limit: 12, country: "cn")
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
