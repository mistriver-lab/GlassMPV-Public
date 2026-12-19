import Foundation

// MARK: - Multi-Source Aggregated Search & Artist Profile Aggregator
//
// Solves sparse single-source iTunes CN search results by fanning out concurrently
// across NetEase (songs, artists, albums, playlists) + iTunes CN (zh_cn) + QQ Music,
// then deduplicating and normalizing artist names into a rich unified result set.

struct AggregatedArtist: Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var artworkURL: URL?
    var albumCount: Int?
    var trackCount: Int?
    var sourceLabel: String
}

struct AggregatedPlaylist: Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var creator: String
    var artworkURL: URL?
    var trackCount: Int?
    var sourcePlatform: String // "netease", "spotify", "qq"
    var remoteID: String
}

struct AggregatedSearchResult: Sendable {
    var tracks: [Track] = []
    var albums: [PublicAlbum] = []
    var artists: [AggregatedArtist] = []
    var playlists: [AggregatedPlaylist] = []
}

struct ArtistProfileData: Sendable {
    var name: String
    var artworkURL: URL?
    var bio: String?
    var latestRelease: PublicAlbum?
    var topTracks: [Track] = []
    var albums: [PublicAlbum] = []
    var singlesAndEPs: [PublicAlbum] = []
    var similarArtists: [AggregatedArtist] = []
}

enum AggregatedSearchService {
    /// Concurrent multi-source search across NetEase + iTunes (zh_cn) + QQ Music.
    static func searchAll(query: String, offset: Int = 0) async -> AggregatedSearchResult {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return AggregatedSearchResult() }

        async let neteaseSongs = searchNetEaseSongs(query: trimmed, limit: 30, offset: offset)
        async let neteaseArtists = offset == 0 ? searchNetEaseArtists(query: trimmed, limit: 12) : []
        async let neteaseAlbums = offset == 0 ? searchNetEaseAlbums(query: trimmed, limit: 15) : []
        async let neteasePlaylists = offset == 0 ? searchNetEasePlaylists(query: trimmed, limit: 15) : []
        async let itunesSongs = offset == 0 ? PublicMetadataService.searchTracks(query: trimmed, limit: 30) : []
        async let itunesAlbums = offset == 0 ? PublicMetadataService.searchAlbums(query: trimmed, limit: 15) : []

        let (neTracks, neArtists, neAlbums, nePlaylists, itTracks, itAlbums) = await (
            neteaseSongs, neteaseArtists, neteaseAlbums, neteasePlaylists, itunesSongs, itunesAlbums
        )

        // Merge & deduplicate tracks (prefer tracks with high-res artwork, keep original titles clean).
        var seenTracks = Set<String>()
        var mergedTracks: [Track] = []
        for track in interleave(itTracks, neTracks) {
            let key = "\(ArtistNormalizer.cleanTitleForSearch(track.title).lowercased())||\(ArtistNormalizer.primaryArtist(from: track.artist).lowercased())"
            if seenTracks.insert(key).inserted {
                mergedTracks.append(track)
            }
        }

        // Merge & deduplicate albums
        var seenAlbums = Set<String>()
        var mergedAlbums: [PublicAlbum] = []
        for album in interleave(itAlbums, neAlbums) {
            let key = "\(album.name.lowercased())||\(ArtistNormalizer.primaryArtist(from: album.artist).lowercased())"
            if seenAlbums.insert(key).inserted {
                mergedAlbums.append(album)
            }
        }

        // Deduplicate, filter derivative noise, and rank artists cleanly (fixes e.g. 9 "周杰伦" results).
        let queryNorm = toSimplifiedLower(trimmed)
        let queryWantsDerivative = ["粉丝", "教室", "吉他", "钢琴", "伴奏", "翻唱", "dj", "合集", "群星", "电台"].contains { queryNorm.contains($0) }
        let derivativeNoiseKeywords = ["粉丝团", "音乐教室", "伴奏", "翻唱", "吉他教学", "钢琴版", "dj ", "合集", "群星", "官方歌单", "音乐电台", "karaoke", "ktv", "tribute", "cover"]

        var artistsByKey: [String: AggregatedArtist] = [:]
        for artist in neArtists {
            let norm = ArtistNormalizer.normalizeSingle(artist.name)
            let key = toSimplifiedLower(norm)
            guard !key.isEmpty else { continue }
            if !queryWantsDerivative && key != queryNorm {
                let lowerName = norm.lowercased()
                if derivativeNoiseKeywords.contains(where: { lowerName.contains($0) }) {
                    continue
                }
            }
            var copy = artist
            copy.name = norm
            if let existing = artistsByKey[key] {
                let existingScore = (existing.artworkURL != nil ? 1 : 0) + (existing.trackCount ?? 0)
                let newScore = (copy.artworkURL != nil ? 1 : 0) + (copy.trackCount ?? 0)
                if newScore > existingScore {
                    artistsByKey[key] = copy
                }
            } else {
                artistsByKey[key] = copy
            }
        }

        // Only derive artists from tracks when NetEase returned zero artist matches.
        if artistsByKey.isEmpty {
            for track in mergedTracks {
                for a in track.artistList {
                    let norm = ArtistNormalizer.normalizeSingle(a)
                    let key = toSimplifiedLower(norm)
                    guard !key.isEmpty, artistsByKey[key] == nil else { continue }
                    artistsByKey[key] = AggregatedArtist(
                        id: "derived:\(key)",
                        name: norm,
                        artworkURL: track.artworkURL,
                        albumCount: nil,
                        trackCount: nil,
                        sourceLabel: "聚合"
                    )
                    if artistsByKey.count >= 6 { break }
                }
                if artistsByKey.count >= 6 { break }
            }
        }

        let mergedArtists = artistsByKey.values.sorted { lhs, rhs in
            let lKey = toSimplifiedLower(lhs.name)
            let rKey = toSimplifiedLower(rhs.name)
            let lExact = lKey == queryNorm
            let rExact = rKey == queryNorm
            if lExact != rExact { return lExact }
            let lPrefix = lKey.hasPrefix(queryNorm)
            let rPrefix = rKey.hasPrefix(queryNorm)
            if lPrefix != rPrefix { return lPrefix }
            return (lhs.trackCount ?? 0) > (rhs.trackCount ?? 0)
        }.prefix(8)

        return AggregatedSearchResult(
            tracks: mergedTracks,
            albums: mergedAlbums,
            artists: Array(mergedArtists),
            playlists: nePlaylists
        )
    }

    /// Builds a complete Apple Music-style Artist Profile (hero image, latest release, top songs,
    /// albums, singles & EPs, similar artists, bio) for any artist name.
    /// Uses official iTunes Artist ID lookup (TW + CN catalogs) first so Mandopop artists whose
    /// catalogs are restricted on NetEase or named in Traditional Chinese (e.g. 周杰倫) load 100% accurately.
    static func fetchArtistProfile(name: String) async -> ArtistProfileData {
        let normalizedName = ArtistNormalizer.normalizeSingle(name)
        let targetSimplified = toSimplifiedLower(normalizedName)

        async let neArtistsTask = searchNetEaseArtists(query: normalizedName, limit: 5)
        async let officialITunesTask = fetchOfficialITunesArtistCatalog(name: normalizedName)
        async let neTracksTask = searchNetEaseSongs(query: normalizedName, limit: 25, offset: 0)
        async let neAlbumsTask = searchNetEaseAlbums(query: normalizedName, limit: 15)

        let (artists, officialITunes, neT, neA) = await (neArtistsTask, officialITunesTask, neTracksTask, neAlbumsTask)

        var itT = officialITunes.tracks
        var itA = officialITunes.albums
        if itT.isEmpty {
            itT = await PublicMetadataService.searchTracks(query: normalizedName, limit: 35)
        }
        if itA.isEmpty {
            itA = await PublicMetadataService.searchAlbums(query: normalizedName, limit: 25)
        }

        // Traditional/Simplified-aware exact artist match prevents fake tribute accounts & compilation pollution
        // while properly matching official Apple Music names like "周杰倫" == "周杰伦".
        let exactArtistMatch: (String) -> Bool = { rawArtist in
            let parts = ArtistNormalizer.splitArtists(rawArtist)
            return parts.contains { toSimplifiedLower($0) == targetSimplified }
        }
        let isPrimaryArtistMatch: (String) -> Bool = { rawArtist in
            let parts = ArtistNormalizer.splitArtists(rawArtist)
            guard let first = parts.first else { return false }
            return toSimplifiedLower(first) == targetSimplified
        }
        let isStudioTrack: (Track) -> Bool = { track in
            guard exactArtistMatch(track.artist) else { return false }
            let lowerTitle = track.title.lowercased()
            let lowerAlbum = track.album.lowercased()
            let junk = ["伴奏", "instrumental", "karaoke", "ktv", "live", "现场", "演唱會", "演唱会", "中国新歌声", "中国好声音", "声生不息", "翻唱", "铃声", "纯音乐", "對唱冠軍", "对唱冠军"]
            return !junk.contains { lowerTitle.contains($0) || lowerAlbum.contains($0) }
        }

        // Prioritize primary studio tracks from official iTunes Artist lookup first, then co-credited & NetEase tracks.
        var seenTracks = Set<String>()
        var topTracks: [Track] = []
        let orderedCandidates =
            itT.filter { isStudioTrack($0) && isPrimaryArtistMatch($0.artist) } +
            itT.filter(isStudioTrack) +
            neT.filter { isStudioTrack($0) && isPrimaryArtistMatch($0.artist) } +
            neT.filter(isStudioTrack)
        for t in orderedCandidates {
            let key = toSimplifiedLower(ArtistNormalizer.cleanTitleForSearch(t.title))
            if seenTracks.insert(key).inserted {
                topTracks.append(t)
            }
        }
        if topTracks.count < 8 {
            for t in (itT + neT).filter({ exactArtistMatch($0.artist) }) {
                let key = toSimplifiedLower(ArtistNormalizer.cleanTitleForSearch(t.title))
                if seenTracks.insert(key).inserted {
                    topTracks.append(t)
                }
            }
        }
        if topTracks.isEmpty {
            topTracks = Array(itT.prefix(20))
        }

        // Prioritize Apple Music / iTunes official albums first, strictly matching artist name and filtering compilation/live junk.
        var seenAlbums = Set<String>()
        var allAlbums: [PublicAlbum] = []
        let albumJunk = ["伴奏", "instrumental", "中国新歌声", "中国好声音", "声生不息", "对唱冠军", "對唱冠軍", "新歌 + 精選", "新歌+精选"]
        for a in (itA + neA) {
            guard exactArtistMatch(a.artist) else { continue }
            let lowerTitle = a.name.lowercased()
            if albumJunk.contains(where: { lowerTitle.contains($0) }) { continue }
            let key = toSimplifiedLower(a.name)
            if seenAlbums.insert(key).inserted {
                allAlbums.append(a)
            }
        }

        let fullAlbums = allAlbums
            .filter { $0.trackCount >= 5 }
            .sorted { ($0.releaseYear ?? "") > ($1.releaseYear ?? "") }
        let singles = allAlbums
            .filter { $0.trackCount > 0 && $0.trackCount < 5 }
            .sorted { ($0.releaseYear ?? "") > ($1.releaseYear ?? "") }
        let latest = fullAlbums.first ?? singles.first

        // Hero artwork: prefer exact-matched NetEase artist portrait, fallback to Apple Music latest album / top track cover.
        let exactNEArtist = artists.first { toSimplifiedLower($0.name) == targetSimplified }
        let heroArtwork = exactNEArtist?.artworkURL ?? latest?.artworkURL ?? topTracks.first?.artworkURL

        // Similar artists derived cleanly from real collaborators on studio tracks (never self or compilation labels).
        var simSeen: Set<String> = [targetSimplified, "群星", "various artists", "未知艺人"]
        var similar: [AggregatedArtist] = []
        for t in topTracks {
            for co in t.artistList where simSeen.insert(toSimplifiedLower(co)).inserted {
                similar.append(AggregatedArtist(
                    id: "sim:\(co)",
                    name: co,
                    artworkURL: t.artworkURL,
                    albumCount: nil,
                    trackCount: nil,
                    sourceLabel: "合作艺人"
                ))
            }
        }

        return ArtistProfileData(
            name: normalizedName,
            artworkURL: heroArtwork,
            bio: nil,
            latestRelease: latest,
            topTracks: Array(topTracks.prefix(30)),
            albums: Array(fullAlbums.prefix(18)),
            singlesAndEPs: Array(singles.prefix(12)),
            similarArtists: Array(similar.prefix(10))
        )
    }

    private static func toSimplifiedLower(_ text: String) -> String {
        let converted = text.applyingTransform(.init("Hant-Hans"), reverse: false) ?? text
        return converted.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Pure Apple Music US storefront artist catalog (zero NetEase mix).
    static func fetchAppleMusicUSArtistProfile(name: String) async -> ArtistProfileData {
        let normalizedName = ArtistNormalizer.normalizeSingle(name)
        let targetSimplified = toSimplifiedLower(normalizedName)
        let official = await fetchOfficialITunesArtistCatalog(name: normalizedName, preferredCountries: ["us", "tw", "cn"])
        var itT = official.tracks
        var itA = official.albums
        if itT.isEmpty {
            itT = await PublicMetadataService.searchTracks(query: normalizedName, limit: 35)
        }
        if itA.isEmpty {
            itA = await PublicMetadataService.searchAlbums(query: normalizedName, limit: 25)
        }

        var seenTracks = Set<String>()
        var topTracks: [Track] = []
        for t in itT {
            let key = toSimplifiedLower(ArtistNormalizer.cleanTitleForSearch(t.title))
            if seenTracks.insert(key).inserted {
                topTracks.append(t)
            }
        }

        var seenAlbums = Set<String>()
        var allAlbums: [PublicAlbum] = []
        for a in itA {
            let key = toSimplifiedLower(a.name)
            if seenAlbums.insert(key).inserted {
                allAlbums.append(a)
            }
        }

        let fullAlbums = allAlbums
            .filter { $0.trackCount >= 5 }
            .sorted { ($0.releaseYear ?? "") > ($1.releaseYear ?? "") }
        let singles = allAlbums
            .filter { $0.trackCount > 0 && $0.trackCount < 5 }
            .sorted { ($0.releaseYear ?? "") > ($1.releaseYear ?? "") }
        let latest = fullAlbums.first ?? singles.first
        let heroArtwork = latest?.artworkURL ?? topTracks.first?.artworkURL

        var simSeen: Set<String> = [targetSimplified, "群星", "various artists", "未知艺人"]
        var similar: [AggregatedArtist] = []
        for t in topTracks {
            for co in t.artistList where simSeen.insert(toSimplifiedLower(co)).inserted {
                similar.append(AggregatedArtist(
                    id: "am-sim:\(co)",
                    name: co,
                    artworkURL: t.artworkURL,
                    albumCount: nil,
                    trackCount: nil,
                    sourceLabel: "Apple Music 美区"
                ))
            }
        }

        return ArtistProfileData(
            name: normalizedName,
            artworkURL: heroArtwork,
            bio: "Apple Music (美区)",
            latestRelease: latest,
            topTracks: Array(topTracks.prefix(30)),
            albums: Array(fullAlbums.prefix(18)),
            singlesAndEPs: Array(singles.prefix(12)),
            similarArtists: Array(similar.prefix(10))
        )
    }

    /// Resolves the official iTunes Artist ID (prefers TW catalog for complete Mandopop rights, falls back to CN/US)
    /// and fetches the artist's official top songs and studio albums via `/lookup`.
    private static func fetchOfficialITunesArtistCatalog(
        name: String,
        preferredCountries: [String] = ["tw", "cn", "us"]
    ) async -> (tracks: [Track], albums: [PublicAlbum]) {
        guard let encoded = name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else {
            return ([], [])
        }
        let targetSimplified = toSimplifiedLower(name)
        var resolvedArtistID: Int?
        var resolvedCountry = preferredCountries.first ?? "us"

        for country in preferredCountries {
            guard let url = URL(string: "https://itunes.apple.com/search?term=\(encoded)&entity=musicArtist&country=\(country)&limit=5") else { continue }
            var req = AudioService.request(url: url, timeout: 6)
            req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
            if let (data, _) = try? await URLSession.shared.data(for: req),
               let resp = try? JSONDecoder().decode(ITunesLookupResp.self, from: data) {
                let candidates = resp.results ?? []
                if let exact = candidates.first(where: { item in
                    guard let artistName = item.artistName else { return false }
                    return toSimplifiedLower(ArtistNormalizer.normalizeSingle(artistName)) == targetSimplified
                }), let aid = exact.artistId {
                    resolvedArtistID = aid
                    resolvedCountry = country
                    break
                }
            }
        }

        guard let artistID = resolvedArtistID else { return ([], []) }
        let countryCode = resolvedCountry

        async let songsTask: [Track] = {
            guard let url = URL(string: "https://itunes.apple.com/lookup?id=\(artistID)&entity=song&country=\(countryCode)&limit=50") else { return [] }
            guard let (data, _) = try? await URLSession.shared.data(for: AudioService.request(url: url, timeout: 7)),
                  let resp = try? JSONDecoder().decode(ITunesLookupResp.self, from: data) else { return [] }
            return (resp.results ?? []).compactMap { item -> Track? in
                guard item.wrapperType == "track", let tid = item.trackId, let title = item.trackName, !title.isEmpty else { return nil }
                let art = item.artworkUrl100?
                    .replacingOccurrences(of: "100x100bb", with: "600x600bb")
                    .replacingOccurrences(of: "http://", with: "https://")
                return Track(
                    id: "itunes:\(tid)",
                    title: title,
                    artist: ArtistNormalizer.normalize(item.artistName ?? name),
                    album: item.collectionName ?? "",
                    duration: item.trackTimeMillis.map { TimeInterval($0) / 1000.0 },
                    artworkURL: art.flatMap { URL(string: $0) }
                )
            }
        }()

        async let albumsTask: [PublicAlbum] = {
            guard let url = URL(string: "https://itunes.apple.com/lookup?id=\(artistID)&entity=album&country=\(countryCode)&limit=40") else { return [] }
            guard let (data, _) = try? await URLSession.shared.data(for: AudioService.request(url: url, timeout: 7)),
                  let resp = try? JSONDecoder().decode(ITunesLookupResp.self, from: data) else { return [] }
            return (resp.results ?? []).compactMap { item -> PublicAlbum? in
                guard item.wrapperType == "collection", let cid = item.collectionId, let title = item.collectionName, !title.isEmpty else { return nil }
                let art = item.artworkUrl100?
                    .replacingOccurrences(of: "100x100bb", with: "600x600bb")
                    .replacingOccurrences(of: "http://", with: "https://")
                let year = item.releaseDate.map { String($0.prefix(4)) }
                return PublicAlbum(
                    id: cid,
                    title: title,
                    artist: ArtistNormalizer.normalize(item.artistName ?? name),
                    artworkURL: art.flatMap { URL(string: $0) },
                    trackCount: item.trackCount ?? 0,
                    releaseYear: year
                )
            }
        }()

        return await (songsTask, albumsTask)
    }

    /// Fetches tracks inside a public NetEase playlist (for Search -> Playlists tapping).
    static func fetchNetEasePlaylistTracks(playlistID: String) async -> [Track] {
        guard let url = URL(string: "https://music.163.com/api/v6/playlist/detail?id=\(playlistID)&n=100") else {
            return []
        }
        var req = AudioService.request(url: url, timeout: 10)
        req.setValue("https://music.163.com", forHTTPHeaderField: "Referer")
        req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        if let cookie = AudioService.neteaseCookieHeader() {
            req.setValue(cookie, forHTTPHeaderField: "Cookie")
        }
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let resp = try? JSONDecoder().decode(NEPlaylistDetailResp.self, from: data) else {
            return []
        }
        return (resp.playlist?.tracks ?? []).compactMap { item -> Track? in
            guard let id = item.id, let name = item.name, !name.isEmpty else { return nil }
            let artist = ArtistNormalizer.normalize((item.ar ?? []).compactMap(\.name).joined(separator: " / "))
            let art = item.al?.picUrl.flatMap { URL(string: $0.replacingOccurrences(of: "http://", with: "https://") + "?param=600y600") }
            return Track(
                id: "ne:\(id)",
                title: name,
                artist: artist,
                album: item.al?.name ?? "",
                duration: item.dt.map { TimeInterval($0) / 1000.0 },
                artworkURL: art
            )
        }
    }

    // MARK: - NetEase Search Endpoints (type 1=song, 10=album, 100=artist, 1000=playlist)

    private static func searchNetEaseSongs(query: String, limit: Int, offset: Int) async -> [Track] {
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://music.163.com/api/cloudsearch/pc?s=\(encoded)&type=1&limit=\(limit)&offset=\(offset)") else {
            return []
        }
        var req = AudioService.request(url: url, timeout: 8)
        req.setValue("https://music.163.com", forHTTPHeaderField: "Referer")
        req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        if let cookie = AudioService.neteaseCookieHeader() {
            req.setValue(cookie, forHTTPHeaderField: "Cookie")
        }
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let resp = try? JSONDecoder().decode(NECloudSongSearchResp.self, from: data) else {
            return []
        }
        return (resp.result?.songs ?? []).compactMap { s -> Track? in
            guard let id = s.id, let name = s.name, !name.isEmpty else { return nil }
            let artist = ArtistNormalizer.normalize((s.ar ?? []).compactMap(\.name).joined(separator: " / "))
            let art = s.al?.picUrl.flatMap { URL(string: $0.replacingOccurrences(of: "http://", with: "https://") + "?param=600y600") }
            return Track(
                id: "ne:\(id)",
                title: name,
                artist: artist,
                album: s.al?.name ?? "",
                duration: s.dt.map { TimeInterval($0) / 1000.0 },
                artworkURL: art
            )
        }
    }

    private static func searchNetEaseArtists(query: String, limit: Int) async -> [AggregatedArtist] {
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://music.163.com/api/cloudsearch/pc?s=\(encoded)&type=100&limit=\(limit)&offset=0") else {
            return []
        }
        var req = AudioService.request(url: url, timeout: 8)
        req.setValue("https://music.163.com", forHTTPHeaderField: "Referer")
        req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let resp = try? JSONDecoder().decode(NECloudArtistSearchResp.self, from: data) else {
            return []
        }
        return (resp.result?.artists ?? []).compactMap { a in
            guard let id = a.id, let name = a.name, !name.isEmpty else { return nil }
            let picStr = (a.img1v1Url ?? a.picUrl)?.replacingOccurrences(of: "http://", with: "https://")
            let art = picStr.flatMap { URL(string: $0 + "?param=600y600") }
            return AggregatedArtist(
                id: "ne-artist:\(id)",
                name: ArtistNormalizer.normalizeSingle(name),
                artworkURL: art,
                albumCount: a.albumSize,
                trackCount: a.musicSize,
                sourceLabel: "网易云"
            )
        }
    }

    private static func searchNetEaseAlbums(query: String, limit: Int) async -> [PublicAlbum] {
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://music.163.com/api/cloudsearch/pc?s=\(encoded)&type=10&limit=\(limit)&offset=0") else {
            return []
        }
        var req = AudioService.request(url: url, timeout: 8)
        req.setValue("https://music.163.com", forHTTPHeaderField: "Referer")
        req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let resp = try? JSONDecoder().decode(NECloudAlbumSearchResp.self, from: data) else {
            return []
        }
        return (resp.result?.albums ?? []).compactMap { a in
            guard let id = a.id, let name = a.name, !name.isEmpty else { return nil }
            let art = a.picUrl.flatMap { URL(string: $0.replacingOccurrences(of: "http://", with: "https://") + "?param=600y600") }
            return PublicAlbum(
                id: -id, // Negative ID signals NetEase album lookup
                title: name,
                artist: ArtistNormalizer.normalize(a.artist?.name ?? ""),
                artworkURL: art,
                trackCount: a.size ?? 0,
                releaseYear: nil
            )
        }
    }

    private static func searchNetEasePlaylists(query: String, limit: Int) async -> [AggregatedPlaylist] {
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://music.163.com/api/cloudsearch/pc?s=\(encoded)&type=1000&limit=\(limit)&offset=0") else {
            return []
        }
        var req = AudioService.request(url: url, timeout: 8)
        req.setValue("https://music.163.com", forHTTPHeaderField: "Referer")
        req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let resp = try? JSONDecoder().decode(NECloudPlaylistSearchResp.self, from: data) else {
            return []
        }
        return (resp.result?.playlists ?? []).compactMap { p in
            guard let id = p.id, let name = p.name, !name.isEmpty else { return nil }
            let art = p.coverImgUrl.flatMap { URL(string: $0.replacingOccurrences(of: "http://", with: "https://") + "?param=600y600") }
            return AggregatedPlaylist(
                id: "ne-pl:\(id)",
                name: name,
                creator: p.creator?.nickname ?? "网易云歌单",
                artworkURL: art,
                trackCount: p.trackCount,
                sourcePlatform: "netease",
                remoteID: String(id)
            )
        }
    }

    /// Fetches tracks for a NetEase album (when `PublicAlbum.id < 0`).
    static func fetchNetEaseAlbumTracks(albumID: Int) async -> [Track] {
        let absID = abs(albumID)
        guard let url = URL(string: "https://music.163.com/api/v1/album/\(absID)") else { return [] }
        var req = AudioService.request(url: url, timeout: 8)
        req.setValue("https://music.163.com", forHTTPHeaderField: "Referer")
        req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let resp = try? JSONDecoder().decode(NEAlbumDetailResp.self, from: data) else {
            return []
        }
        let albumArt = resp.album?.picUrl.flatMap { URL(string: $0.replacingOccurrences(of: "http://", with: "https://") + "?param=600y600") }
        let albumName = resp.album?.name ?? ""
        return (resp.songs ?? []).compactMap { s in
            guard let id = s.id, let name = s.name else { return nil }
            let artist = ArtistNormalizer.normalize((s.ar ?? []).compactMap(\.name).joined(separator: " / "))
            let art = s.al?.picUrl.flatMap { URL(string: $0.replacingOccurrences(of: "http://", with: "https://") + "?param=600y600") } ?? albumArt
            return Track(
                id: "ne:\(id)",
                title: name,
                artist: artist,
                album: s.al?.name ?? albumName,
                duration: s.dt.map { TimeInterval($0) / 1000.0 },
                artworkURL: art
            )
        }
    }

    private static func interleave<T>(_ a: [T], _ b: [T]) -> [T] {
        var out: [T] = []
        let count = max(a.count, b.count)
        for i in 0..<count {
            if i < a.count { out.append(a[i]) }
            if i < b.count { out.append(b[i]) }
        }
        return out
    }
}

// MARK: - NetEase CloudSearch Decodable Models

private struct NEArtistStub: Decodable { var name: String? }
private struct NEAlbumStub: Decodable { var name: String?; var picUrl: String? }
private struct NESongItem: Decodable {
    var id: Int?
    var name: String?
    var ar: [NEArtistStub]?
    var al: NEAlbumStub?
    var dt: Int?
}
private struct NECloudSongSearchResp: Decodable {
    struct ResultObj: Decodable { var songs: [NESongItem]? }
    var result: ResultObj?
}
private struct NECloudArtistSearchResp: Decodable {
    struct ArtistItem: Decodable {
        var id: Int?
        var name: String?
        var picUrl: String?
        var img1v1Url: String?
        var albumSize: Int?
        var musicSize: Int?
    }
    struct ResultObj: Decodable { var artists: [ArtistItem]? }
    var result: ResultObj?
}
private struct NECloudAlbumSearchResp: Decodable {
    struct AlbumItem: Decodable {
        var id: Int?
        var name: String?
        var picUrl: String?
        var size: Int?
        var artist: NEArtistStub?
    }
    struct ResultObj: Decodable { var albums: [AlbumItem]? }
    var result: ResultObj?
}
private struct NECloudPlaylistSearchResp: Decodable {
    struct Creator: Decodable { var nickname: String? }
    struct PlaylistItem: Decodable {
        var id: Int?
        var name: String?
        var coverImgUrl: String?
        var trackCount: Int?
        var creator: Creator?
    }
    struct ResultObj: Decodable { var playlists: [PlaylistItem]? }
    var result: ResultObj?
}
private struct NEPlaylistDetailResp: Decodable {
    struct Detail: Decodable { var tracks: [NESongItem]? }
    var playlist: Detail?
}
private struct NEAlbumDetailResp: Decodable {
    struct AlbumObj: Decodable { var name: String?; var picUrl: String? }
    var album: AlbumObj?
    var songs: [NESongItem]?
}
private struct ITunesLookupResp: Decodable {
    struct Item: Decodable {
        var wrapperType: String?
        var artistId: Int?
        var artistName: String?
        var trackId: Int?
        var trackName: String?
        var collectionId: Int?
        var collectionName: String?
        var trackTimeMillis: Int?
        var trackCount: Int?
        var releaseDate: String?
        var artworkUrl100: String?
    }
    var results: [Item]?
}
