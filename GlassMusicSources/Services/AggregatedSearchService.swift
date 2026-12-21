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

        let preferredITunesCountry = NetworkRegionDetector.canUseOverseas ? "us" : "cn"
        async let neteaseSongs = searchNetEaseSongs(query: trimmed, limit: 30, offset: offset)
        async let neteaseArtists = offset == 0 ? searchNetEaseArtists(query: trimmed, limit: 12) : []
        async let neteaseAlbums = offset == 0 ? searchNetEaseAlbums(query: trimmed, limit: 15) : []
        async let neteasePlaylists = offset == 0 ? searchNetEasePlaylists(query: trimmed, limit: 15) : []
        async let itunesSongs = offset == 0 ? PublicMetadataService.searchTracks(query: trimmed, limit: 30, country: preferredITunesCountry) : []
        async let itunesAlbums = offset == 0 ? PublicMetadataService.searchAlbums(query: trimmed, limit: 15, country: preferredITunesCountry) : []

        let (neTracks, neArtists, neAlbums, nePlaylists, itTracks, itAlbums) = await (
            neteaseSongs, neteaseArtists, neteaseAlbums, neteasePlaylists, itunesSongs, itunesAlbums
        )

        let queryNorm = toSimplifiedLower(trimmed)
        let queryWantsDerivative = ["粉丝", "教室", "吉他", "钢琴", "伴奏", "翻唱", "dj", "合集", "群星", "电台", "live", "现场", "演唱会", "remix"].contains { queryNorm.contains($0) }
        let derivativeNoiseKeywords = ["粉丝团", "音乐教室", "伴奏", "翻唱", "吉他教学", "钢琴版", "dj ", "合集", "群星", "官方歌单", "音乐电台", "karaoke", "ktv", "tribute", "cover", "纯音乐", "铃声", "instrumental"]

        // Merge & deduplicate tracks using Traditional/Simplified-insensitive keys, then rank by relevance.
        var seenTracks = Set<String>()
        var mergedTracks: [Track] = []
        for track in interleave(itTracks, neTracks) {
            let key = "\(toSimplifiedLower(ArtistNormalizer.cleanTitleForSearch(track.title)))||\(toSimplifiedLower(ArtistNormalizer.primaryArtist(from: track.artist)))"
            if seenTracks.insert(key).inserted {
                mergedTracks.append(track)
            }
        }
        if offset == 0 {
            mergedTracks.sort { lhs, rhs in
                let ls = scoreSearchTrack(lhs, queryNorm: queryNorm, allowDerivative: queryWantsDerivative, noiseKeywords: derivativeNoiseKeywords)
                let rs = scoreSearchTrack(rhs, queryNorm: queryNorm, allowDerivative: queryWantsDerivative, noiseKeywords: derivativeNoiseKeywords)
                if ls != rs { return ls > rs }
                return (lhs.artworkURL != nil ? 1 : 0) > (rhs.artworkURL != nil ? 1 : 0)
            }
        }

        // Merge & deduplicate albums using Traditional/Simplified-insensitive keys, then rank by relevance.
        var seenAlbums = Set<String>()
        var mergedAlbums: [PublicAlbum] = []
        for album in interleave(itAlbums, neAlbums) {
            let key = "\(toSimplifiedLower(album.name))||\(toSimplifiedLower(ArtistNormalizer.primaryArtist(from: album.artist)))"
            if seenAlbums.insert(key).inserted {
                mergedAlbums.append(album)
            }
        }
        mergedAlbums.sort { lhs, rhs in
            let ls = scoreSearchAlbum(lhs, queryNorm: queryNorm, allowDerivative: queryWantsDerivative, noiseKeywords: derivativeNoiseKeywords)
            let rs = scoreSearchAlbum(rhs, queryNorm: queryNorm, allowDerivative: queryWantsDerivative, noiseKeywords: derivativeNoiseKeywords)
            if ls != rs { return ls > rs }
            return lhs.trackCount > rhs.trackCount
        }

        // Deduplicate, filter derivative noise & unrelated artist bleed, and rank artists cleanly.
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

        // Filter out unrelated "related artists" when at least one real name match exists.
        let allArtistCandidates = Array(artistsByKey.values)
        let matchedArtists = allArtistCandidates.filter { artist in
            let k = toSimplifiedLower(artist.name)
            return k == queryNorm || k.hasPrefix(queryNorm) || k.contains(queryNorm) || queryNorm.contains(k)
        }
        let artistPool = matchedArtists.isEmpty ? allArtistCandidates : matchedArtists

        let mergedArtists = artistPool.sorted { lhs, rhs in
            let lKey = toSimplifiedLower(lhs.name)
            let rKey = toSimplifiedLower(rhs.name)
            let lExact = lKey == queryNorm
            let rExact = rKey == queryNorm
            if lExact != rExact { return lExact }
            let lPrefix = lKey.hasPrefix(queryNorm)
            let rPrefix = rKey.hasPrefix(queryNorm)
            if lPrefix != rPrefix { return lPrefix }
            let lContains = lKey.contains(queryNorm)
            let rContains = rKey.contains(queryNorm)
            if lContains != rContains { return lContains }
            return (lhs.trackCount ?? 0) > (rhs.trackCount ?? 0)
        }.prefix(8)

        // Deduplicate and rank playlists by relevance.
        var seenPlaylists = Set<String>()
        var mergedPlaylists: [AggregatedPlaylist] = []
        for pl in nePlaylists {
            let key = "\(toSimplifiedLower(pl.name))||\(toSimplifiedLower(pl.creator))"
            if seenPlaylists.insert(key).inserted {
                mergedPlaylists.append(pl)
            }
        }
        mergedPlaylists.sort { lhs, rhs in
            let lName = toSimplifiedLower(lhs.name)
            let rName = toSimplifiedLower(rhs.name)
            let lScore = (lName == queryNorm ? 100 : (lName.hasPrefix(queryNorm) ? 60 : (lName.contains(queryNorm) ? 30 : 0)))
            let rScore = (rName == queryNorm ? 100 : (rName.hasPrefix(queryNorm) ? 60 : (rName.contains(queryNorm) ? 30 : 0)))
            if lScore != rScore { return lScore > rScore }
            return (lhs.trackCount ?? 0) > (rhs.trackCount ?? 0)
        }

        return AggregatedSearchResult(
            tracks: mergedTracks,
            albums: mergedAlbums,
            artists: Array(mergedArtists),
            playlists: mergedPlaylists
        )
    }

    /// Builds a complete Apple Music-style Artist Profile (hero image, latest release, top songs,
    /// albums, singles & EPs, similar artists, bio) for any artist name.
    /// Bridges official iTunes Artist ID lookup (TW/CN catalogs) with NetEase Artist ID endpoints
    /// (`/api/artist/top/song` & `/api/artist/albums/<id>`) and cross-script alias matching so
    /// Mandopop artists whose names differ between romanized iTunes metadata (e.g. "A Qiao") and
    /// Chinese NetEase metadata (e.g. "阿悄") load their full discography accurately.
    static func fetchArtistProfile(name: String) async -> ArtistProfileData {
        let normalizedName = ArtistNormalizer.normalizeSingle(name)
        let targetSimplified = toSimplifiedLower(normalizedName)

        async let neArtistsTask = searchNetEaseArtistItems(query: normalizedName, limit: 8)
        async let officialITunesTask = fetchOfficialITunesArtistCatalog(name: normalizedName)
        async let neTracksTask = searchNetEaseSongs(query: normalizedName, limit: 50, offset: 0)
        async let neAlbumsTask = searchNetEaseAlbums(query: normalizedName, limit: 40)

        let (neArtistItems, officialITunes, neKeywordTracks, neKeywordAlbums) = await (
            neArtistsTask, officialITunesTask, neTracksTask, neAlbumsTask
        )

        // Build accepted cross-source identity keys (handles "A Qiao" <-> "阿悄", "周杰倫" <-> "周杰伦", etc.)
        var acceptedKeys: Set<String> = [targetSimplified]
        if let officialName = officialITunes.canonicalName {
            acceptedKeys.insert(toSimplifiedLower(ArtistNormalizer.normalizeSingle(officialName)))
        }

        let matchedNEArtist = neArtistItems.first { item in
            let names = ([item.name] + (item.alias ?? []) + [item.trans]).compactMap { $0 }
            return names.contains { acceptedKeys.contains(toSimplifiedLower(ArtistNormalizer.normalizeSingle($0))) }
        } ?? (isASCIIOnly(normalizedName) ? neArtistItems.first(where: { item in
            guard let n = item.name, !n.isEmpty else { return false }
            let joined = (item.alias ?? []).joined(separator: " ").lowercased()
            return joined.contains(targetSimplified) || (item.trans?.lowercased().contains(targetSimplified) ?? false)
        }) : nil)

        if let neItem = matchedNEArtist {
            if let n = neItem.name, !n.isEmpty {
                acceptedKeys.insert(toSimplifiedLower(ArtistNormalizer.normalizeSingle(n)))
            }
            for alias in neItem.alias ?? [] where !alias.isEmpty {
                acceptedKeys.insert(toSimplifiedLower(ArtistNormalizer.normalizeSingle(alias)))
            }
            if let trans = neItem.trans, !trans.isEmpty {
                acceptedKeys.insert(toSimplifiedLower(ArtistNormalizer.normalizeSingle(trans)))
            }
        }

        // Fetch authoritative NetEase artist catalog directly by Artist ID when available.
        var neIDTracks: [Track] = []
        var neIDAlbums: [PublicAlbum] = []
        if let neID = matchedNEArtist?.id {
            let direct = await fetchNetEaseArtistCatalog(artistID: neID)
            neIDTracks = direct.tracks
            neIDAlbums = direct.albums
        }

        var itIDTracks = officialITunes.tracks
        var itIDAlbums = officialITunes.albums
        var itFallbackTracks: [Track] = []
        var itFallbackAlbums: [PublicAlbum] = []
        if itIDTracks.isEmpty {
            itFallbackTracks = await PublicMetadataService.searchTracks(query: normalizedName, limit: 35)
        }
        if itIDAlbums.isEmpty {
            itFallbackAlbums = await PublicMetadataService.searchAlbums(query: normalizedName, limit: 25)
        }

        let exactArtistMatch: (String) -> Bool = { rawArtist in
            let parts = ArtistNormalizer.splitArtists(rawArtist)
            return parts.contains { acceptedKeys.contains(toSimplifiedLower($0)) }
        }
        let isPrimaryArtistMatch: (String) -> Bool = { rawArtist in
            let parts = ArtistNormalizer.splitArtists(rawArtist)
            guard let first = parts.first else { return false }
            return acceptedKeys.contains(toSimplifiedLower(first))
        }
        let junk = ["伴奏", "instrumental", "karaoke", "ktv", "live", "现场", "演唱會", "演唱会", "中国新歌声", "中国好声音", "声生不息", "翻唱", "铃声", "纯音乐", "對唱冠軍", "对唱冠军"]
        let isCleanTrack: (Track) -> Bool = { track in
            let lowerTitle = track.title.lowercased()
            let lowerAlbum = track.album.lowercased()
            return !junk.contains { lowerTitle.contains($0) || lowerAlbum.contains($0) }
        }

        // Authoritative artist-ID tracks (iTunes lookup + NetEase /artist/top/song) need NO strict name filter.
        var seenTracks = Set<String>()
        var topTracks: [Track] = []
        let authoritativeTracks = itIDTracks + neIDTracks
        let keywordTracks = (itFallbackTracks + neKeywordTracks).filter { exactArtistMatch($0.artist) }
        let orderedCandidates =
            authoritativeTracks.filter { isCleanTrack($0) && isPrimaryArtistMatch($0.artist) } +
            authoritativeTracks.filter(isCleanTrack) +
            keywordTracks.filter { isCleanTrack($0) && isPrimaryArtistMatch($0.artist) } +
            keywordTracks.filter(isCleanTrack)
        for t in orderedCandidates {
            let key = toSimplifiedLower(ArtistNormalizer.cleanTitleForSearch(t.title))
            if seenTracks.insert(key).inserted {
                topTracks.append(t)
            }
        }
        if topTracks.count < 8 {
            for t in (authoritativeTracks + keywordTracks) {
                let key = toSimplifiedLower(ArtistNormalizer.cleanTitleForSearch(t.title))
                if seenTracks.insert(key).inserted {
                    topTracks.append(t)
                }
            }
        }
        if topTracks.isEmpty {
            topTracks = Array((itFallbackTracks + neKeywordTracks).prefix(20))
        }

        // Authoritative artist-ID albums (iTunes /lookup?entity=album + NetEase /artist/albums/<id>)
        // already belong to this artist — never drop them on a romanization/Chinese name mismatch!
        // Normalize titles (strip `- Single`/`- EP` suffixes, convert Hant->Hans, ignore punctuation/space)
        // and prefer the cleanest / most complete entry when two sources carry the same release.
        var albumIndexByKey: [String: Int] = [:]
        var allAlbums: [PublicAlbum] = []
        let albumJunk = ["伴奏", "instrumental", "中国新歌声", "中国好声音", "声生不息", "对唱冠军", "對唱冠軍", "新歌 + 精選", "新歌+精选"]
        let authoritativeAlbums = itIDAlbums + neIDAlbums
        let keywordAlbums = (itFallbackAlbums + neKeywordAlbums).filter { exactArtistMatch($0.artist) }
        for a in (authoritativeAlbums + keywordAlbums) {
            let lowerTitle = a.name.lowercased()
            if albumJunk.contains(where: { lowerTitle.contains($0) }) { continue }
            let key = albumDeduplicationKey(a.name)
            guard !key.isEmpty else { continue }
            if let existingIdx = albumIndexByKey[key] {
                if shouldPreferAlbum(a, over: allAlbums[existingIdx]) {
                    allAlbums[existingIdx] = a
                }
            } else {
                albumIndexByKey[key] = allAlbums.count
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

        // Prefer authoritative NetEase portrait -> official iTunes album -> top track cover.
        let nePortraitURL: URL? = matchedNEArtist.flatMap { item in
            (item.img1v1Url ?? item.picUrl)?
                .replacingOccurrences(of: "http://", with: "https://")
                .appending("?param=600y600")
        }.flatMap { URL(string: $0) }
        let heroArtwork = nePortraitURL ?? latest?.artworkURL ?? topTracks.first?.artworkURL

        // Prefer Chinese canonical display name when caller passed an ASCII/pinyin name (e.g. "A Qiao" -> "阿悄").
        let displayName: String = {
            if isASCIIOnly(normalizedName), let neName = matchedNEArtist?.name, !neName.isEmpty, !isASCIIOnly(neName) {
                return ArtistNormalizer.normalizeSingle(neName)
            }
            return normalizedName
        }()

        // Similar artists derived cleanly from real collaborators on studio tracks (never self or compilation labels).
        var simSeen: Set<String> = acceptedKeys.union(["群星", "various artists", "未知艺人"])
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
            name: displayName,
            artworkURL: heroArtwork,
            bio: nil,
            latestRelease: latest,
            topTracks: Array(topTracks.prefix(120)),
            albums: Array(fullAlbums.prefix(50)),
            singlesAndEPs: Array(singles.prefix(40)),
            similarArtists: Array(similar.prefix(12))
        )
    }

    private static func isASCIIOnly(_ text: String) -> Bool {
        !text.isEmpty && text.unicodeScalars.allSatisfy { $0.isASCII }
    }

    private static func scoreSearchTrack(_ track: Track, queryNorm: String, allowDerivative: Bool, noiseKeywords: [String]) -> Int {
        let title = toSimplifiedLower(ArtistNormalizer.cleanTitleForSearch(track.title))
        let artist = toSimplifiedLower(track.artist)
        let primary = toSimplifiedLower(ArtistNormalizer.primaryArtist(from: track.artist))
        var score = 0
        if title == queryNorm || primary == queryNorm { score += 100 }
        else if title.hasPrefix(queryNorm) || primary.hasPrefix(queryNorm) { score += 65 }
        else if title.contains(queryNorm) || artist.contains(queryNorm) { score += 35 }
        if !allowDerivative {
            let lowerTitle = track.title.lowercased()
            let lowerAlbum = track.album.lowercased()
            if noiseKeywords.contains(where: { lowerTitle.contains($0) || lowerAlbum.contains($0) }) {
                score -= 55
            }
        }
        return score
    }

    private static func scoreSearchAlbum(_ album: PublicAlbum, queryNorm: String, allowDerivative: Bool, noiseKeywords: [String]) -> Int {
        let name = toSimplifiedLower(album.name)
        let artist = toSimplifiedLower(album.artist)
        var score = 0
        if name == queryNorm || artist == queryNorm { score += 100 }
        else if name.hasPrefix(queryNorm) || artist.hasPrefix(queryNorm) { score += 65 }
        else if name.contains(queryNorm) || artist.contains(queryNorm) { score += 35 }
        if !allowDerivative {
            let lowerName = album.name.lowercased()
            if noiseKeywords.contains(where: { lowerName.contains($0) }) {
                score -= 55
            }
        }
        return score
    }

    private static func toSimplifiedLower(_ text: String) -> String {
        let converted = text.applyingTransform(.init("Hant-Hans"), reverse: false) ?? text
        return converted.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Canonical deduplication key for albums/singles/EPs across iTunes, NetEase, and Spotify.
    /// Strips Apple Music release-type suffixes (`- Single`, `- EP`, `(Single)`, `(EP)`) and normalizes
    /// Traditional/Simplified Chinese, full-width punctuation, and whitespace so
    /// `"敬你 (许飞版) - Single"` and `"敬你 (许飞版)"` collapse into the same release.
    static func albumDeduplicationKey(_ rawTitle: String) -> String {
        var s = toSimplifiedLower(rawTitle)
            .replacingOccurrences(of: "（", with: "(")
            .replacingOccurrences(of: "）", with: ")")
            .replacingOccurrences(of: "【", with: "[")
            .replacingOccurrences(of: "】", with: "]")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let suffixes = [
            " - single", "- single", "-single",
            " - ep", "- ep", "-ep",
            " (single)", "(single)", " [single]", "[single]",
            " (ep)", "(ep)", " [ep]", "[ep]",
        ]
        var changed = true
        while changed {
            changed = false
            for suffix in suffixes where s.hasSuffix(suffix) {
                s = String(s.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                changed = true
            }
        }
        let alnum = s.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
        let normalized = String(String.UnicodeScalarView(alnum))
        return normalized.isEmpty ? s : normalized
    }

    static func shouldPreferAlbum(_ candidate: PublicAlbum, over existing: PublicAlbum) -> Bool {
        let candHasSuffix = hasReleaseTypeSuffix(candidate.name)
        let existHasSuffix = hasReleaseTypeSuffix(existing.name)
        let candHasCJK = ArtistNormalizer.containsChinese(candidate.name)
        let existHasCJK = ArtistNormalizer.containsChinese(existing.name)
        // Prefer Chinese title over romanized/English title when merging cross-source duplicates.
        if candHasCJK != existHasCJK {
            return candHasCJK
        }
        // Prefer fuller tracklist when counts differ meaningfully (e.g. full album vs partial single).
        if candidate.trackCount != existing.trackCount {
            if candidate.trackCount > existing.trackCount { return true }
            if existing.trackCount > candidate.trackCount { return false }
        }
        // Prefer cleaner title without redundant `- Single` / `- EP` suffix.
        if candHasSuffix != existHasSuffix {
            return !candHasSuffix
        }
        // Prefer entry with artwork.
        if (candidate.artworkURL != nil) != (existing.artworkURL != nil) {
            return candidate.artworkURL != nil
        }
        return false
    }

    private static func hasReleaseTypeSuffix(_ title: String) -> Bool {
        let lower = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower.hasSuffix("- single") || lower.hasSuffix("- ep")
            || lower.hasSuffix("(single)") || lower.hasSuffix("(ep)")
            || lower.hasSuffix("（single）") || lower.hasSuffix("（ep）")
    }

    /// Chinese-region Apple Music fallback artist catalog (no US storefront).
    static func fetchAppleMusicUSArtistProfile(name: String) async -> ArtistProfileData {
        let normalizedName = ArtistNormalizer.normalizeSingle(name)
        let targetSimplified = toSimplifiedLower(normalizedName)
        let official = await fetchOfficialITunesArtistCatalog(name: normalizedName, preferredCountries: ["tw", "hk", "cn"])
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

        var albumIndexByKey: [String: Int] = [:]
        var allAlbums: [PublicAlbum] = []
        for a in itA {
            let key = albumDeduplicationKey(a.name)
            guard !key.isEmpty else { continue }
            if let existingIdx = albumIndexByKey[key] {
                if shouldPreferAlbum(a, over: allAlbums[existingIdx]) {
                    allAlbums[existingIdx] = a
                }
            } else {
                albumIndexByKey[key] = allAlbums.count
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
    ) async -> (canonicalName: String?, tracks: [Track], albums: [PublicAlbum]) {
        guard let encoded = name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else {
            return (nil, [], [])
        }
        let targetSimplified = toSimplifiedLower(name)
        var resolvedArtistID: Int?
        var resolvedCanonicalName: String?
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
                    resolvedCanonicalName = exact.artistName
                    resolvedCountry = country
                    break
                }
            }
        }

        guard let artistID = resolvedArtistID else { return (nil, [], []) }
        let countryCode = resolvedCountry

        async let songsTask: [Track] = {
            guard let url = URL(string: "https://itunes.apple.com/lookup?id=\(artistID)&entity=song&country=\(countryCode)&lang=zh_cn&limit=50") else { return [] }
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
            guard let url = URL(string: "https://itunes.apple.com/lookup?id=\(artistID)&entity=album&country=\(countryCode)&lang=zh_cn&limit=40") else { return [] }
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

        let (songs, albums) = await (songsTask, albumsTask)
        return (resolvedCanonicalName, songs, albums)
    }

    /// Authoritative NetEase Artist ID catalog lookup (`/api/artist/top/song` & `/api/artist/albums/<id>`).
    private static func fetchNetEaseArtistCatalog(artistID: Int) async -> (tracks: [Track], albums: [PublicAlbum]) {
        async let songsTask: [Track] = {
            guard let url = URL(string: "https://music.163.com/api/artist/top/song?id=\(artistID)") else { return [] }
            var req = AudioService.request(url: url, timeout: 8)
            req.setValue("https://music.163.com", forHTTPHeaderField: "Referer")
            req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
            guard let (data, _) = try? await URLSession.shared.data(for: req),
                  let resp = try? JSONDecoder().decode(NEArtistTopSongsResp.self, from: data) else { return [] }
            return (resp.songs ?? []).compactMap { s -> Track? in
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
        }()

        async let albumsTask: [PublicAlbum] = {
            guard let url = URL(string: "https://music.163.com/api/artist/albums/\(artistID)?limit=60&offset=0") else { return [] }
            var req = AudioService.request(url: url, timeout: 8)
            req.setValue("https://music.163.com", forHTTPHeaderField: "Referer")
            req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
            guard let (data, _) = try? await URLSession.shared.data(for: req),
                  let resp = try? JSONDecoder().decode(NEArtistAlbumsResp.self, from: data) else { return [] }
            return (resp.hotAlbums ?? []).compactMap { a -> PublicAlbum? in
                guard let id = a.id, let name = a.name, !name.isEmpty else { return nil }
                let art = a.picUrl.flatMap { URL(string: $0.replacingOccurrences(of: "http://", with: "https://") + "?param=600y600") }
                let year: String? = a.publishTime.map { ms in
                    let date = Date(timeIntervalSince1970: TimeInterval(ms) / 1000.0)
                    let cal = Calendar(identifier: .gregorian)
                    return String(cal.component(.year, from: date))
                }
                return PublicAlbum(
                    id: -id,
                    title: name,
                    artist: ArtistNormalizer.normalize(a.artist?.name ?? ""),
                    artworkURL: art,
                    trackCount: a.size ?? 0,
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

    private static func searchNetEaseArtistItems(query: String, limit: Int) async -> [NECloudArtistSearchResp.ArtistItem] {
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
        return resp.result?.artists ?? []
    }

    private static func searchNetEaseArtists(query: String, limit: Int) async -> [AggregatedArtist] {
        let items = await searchNetEaseArtistItems(query: query, limit: limit)
        return items.compactMap { a in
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
        var alias: [String]?
        var trans: String?
    }
    struct ResultObj: Decodable { var artists: [ArtistItem]? }
    var result: ResultObj?
}
private struct NEArtistTopSongsResp: Decodable {
    var songs: [NESongItem]?
}
private struct NEArtistAlbumsResp: Decodable {
    struct AlbumItem: Decodable {
        var id: Int?
        var name: String?
        var picUrl: String?
        var size: Int?
        var publishTime: Int64?
        var artist: NEArtistStub?
    }
    var hotAlbums: [AlbumItem]?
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
