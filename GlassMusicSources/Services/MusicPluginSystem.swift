import Foundation
import SwiftUI

// MARK: - Spotube-inspired Modular Plugin Architecture
//
// Decouples catalog metadata, account/playlist synchronization, audio resolution,
// and lyrics providers into modular, user-configurable plugins.

enum PluginCapability: String, CaseIterable, Codable, Sendable {
    case metadata = "元数据"
    case playlistSync = "歌单同步"
    case audioSource = "音频源"
    case lyrics = "歌词"
}

struct MusicPluginInfo: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let subtitle: String
    let version: String
    let systemIcon: String
    let capabilities: [PluginCapability]
}

// MARK: - Deterministic Cross-Launch String Hash (FNV-1a 64-bit)

enum StableHash {
    static func hex(_ input: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in input.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x100000001b3
        }
        return String(format: "%016llx", hash)
    }
}

// MARK: - Unified Native Platform Home Feed Models (NetEase / QQ Music / Qishui / Apple / YouTube)

struct NativeHomePlaylistCard: Identifiable, Sendable, Codable {
    let id: String
    let title: String
    let subtitle: String
    let artworkURL: URL?
    let tracks: [Track]
    let remoteSource: String?
    let remoteID: String?

    init(
        id: String,
        title: String,
        subtitle: String,
        artworkURL: URL?,
        tracks: [Track],
        remoteSource: String? = nil,
        remoteID: String? = nil
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.artworkURL = artworkURL
        self.tracks = tracks
        self.remoteSource = remoteSource
        self.remoteID = remoteID
    }
}

struct NativeHomeShelf: Identifiable, Sendable, Codable {
    let id: String
    let title: String
    let cards: [NativeHomePlaylistCard]
}

struct PlatformNativeHomeFeed: Sendable, Codable {
    var shortcuts: [NativeHomePlaylistCard] = []
    var shelves: [NativeHomeShelf] = []
    var dailyTracks: [Track] = []
    var secondaryTracks: [Track] = []
    var topArtists: [String] = []

    var isEmpty: Bool {
        shortcuts.isEmpty && shelves.isEmpty && dailyTracks.isEmpty
    }

    var contentSignature: String {
        let shelfHead = shelves.prefix(2).map { "\($0.id):\($0.cards.first?.id ?? "-")" }.joined(separator: ",")
        let trackHead = dailyTracks.prefix(3).map(\.id).joined(separator: ",")
        return "s=\(shelves.count)[\(shelfHead)]|t=\(dailyTracks.count)[\(trackHead)]"
    }

    /// Returns a freshly rotated view of daily/secondary recommendations, shortcuts, non-ranking shelves,
    /// and top artists when the user explicitly pulls to refresh, while preserving official chart track rankings.
    func refreshedForPull() -> PlatformNativeHomeFeed {
        var copy = self
        if copy.shortcuts.count > 1 {
            // Rotate shortcuts while keeping an account-pinned first card in front when present.
            if copy.shortcuts.first?.id.contains(":account") == true, copy.shortcuts.count > 2 {
                let head = copy.shortcuts[0]
                let rest = Array(copy.shortcuts.dropFirst()).shuffled()
                copy.shortcuts = [head] + rest
            } else {
                copy.shortcuts = copy.shortcuts.shuffled()
            }
        }
        copy.shelves = copy.shelves.map { shelf in
            // Keep official chart order intact; rotate curated/genre/region/scene/account card ordering on pull.
            let isOfficialChartShelf = shelf.id.hasSuffix(":charts")
            guard !isOfficialChartShelf, shelf.cards.count > 1 else { return shelf }
            return NativeHomeShelf(id: shelf.id, title: shelf.title, cards: shelf.cards.shuffled())
        }
        var pool: [Track] = []
        var seenIDs = Set<String>()
        for t in dailyTracks + secondaryTracks {
            if seenIDs.insert(t.id).inserted { pool.append(t) }
        }
        for shelf in shelves {
            for card in shelf.cards {
                for t in card.tracks {
                    if seenIDs.insert(t.id).inserted { pool.append(t) }
                }
            }
        }
        if pool.count > 1 {
            let shuffled = pool.shuffled()
            let primaryCount = max(dailyTracks.count, min(24, shuffled.count))
            copy.dailyTracks = Array(shuffled.prefix(primaryCount))
            let rest = Array(shuffled.dropFirst(primaryCount))
            if !rest.isEmpty {
                copy.secondaryTracks = Array(rest.prefix(max(secondaryTracks.count, 20)))
            } else {
                copy.secondaryTracks = Array(shuffled.shuffled().prefix(max(secondaryTracks.count, 20)))
            }
            var artists: [String] = []
            var seenArtists = Set<String>()
            for t in copy.dailyTracks + copy.secondaryTracks {
                let p = ArtistNormalizer.primaryArtist(from: t.displayArtist)
                if !p.isEmpty, p != "未知艺人", p != "YouTube", seenArtists.insert(p).inserted {
                    artists.append(p)
                    if artists.count >= 12 { break }
                }
            }
            if !artists.isEmpty {
                copy.topArtists = artists
            }
        }
        return copy
    }
}

// MARK: - NetEase Cloud Music Playlist & Account Sync Plugin

enum NetEaseSyncPlugin {
    struct SyncedPlaylistSummary: Identifiable, Sendable {
        let id: String
        let name: String
        let trackCount: Int
        let coverURL: URL?
        let creatorName: String?
    }

    static func extractUserID(from input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.allSatisfy(\.isNumber) {
            return trimmed
        }
        if let range = trimmed.range(of: #"(?:id=)(\d+)"#, options: .regularExpression) {
            return String(trimmed[range]).replacingOccurrences(of: "id=", with: "")
        }
        return nil
    }

    static func extractPlaylistID(from input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.allSatisfy(\.isNumber) {
            return trimmed
        }
        if let range = trimmed.range(of: #"(?:id=|playlist/)(\d+)"#, options: .regularExpression) {
            let token = String(trimmed[range])
            return token.filter(\.isNumber)
        }
        return nil
    }

    static func fetchUserPlaylists(uid: String, cookie: String = "") async -> [SyncedPlaylistSummary] {
        guard let url = URL(string: "https://music.163.com/api/user/playlist/?offset=0&limit=50&uid=\(uid)") else {
            return []
        }
        var req = AudioService.request(url: url, timeout: 12)
        req.setValue("https://music.163.com", forHTTPHeaderField: "Referer")
        if !cookie.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            req.setValue(cookie.trimmingCharacters(in: .whitespacesAndNewlines), forHTTPHeaderField: "Cookie")
        }
        do {
            let (data, _) = try await URLSession.shared.data(for: req)
            let decoded = try JSONDecoder().decode(NEUserPlaylistResp.self, from: data)
            let items = (decoded.playlist ?? []).compactMap { p -> SyncedPlaylistSummary? in
                guard let pid = p.id, let name = p.name, !name.isEmpty else { return nil }
                let cover = p.coverImgUrl.flatMap { URL(string: $0) }.flatMap { ArtworkURLUpgrader.upgrade($0) }
                return SyncedPlaylistSummary(
                    id: String(pid),
                    name: name,
                    trackCount: p.trackCount ?? 0,
                    coverURL: cover,
                    creatorName: p.creator?.nickname
                )
            }
            await AppLogger.shared.log(.metadata, "NetEase plugin fetched \(items.count) playlists for uid=\(uid)")
            return items
        } catch {
            await AppLogger.shared.log(.metadata, "NetEase user playlist fetch failed: \(error.localizedDescription)")
            return []
        }
    }

    /// Follows QQ Music short links (e.g. c6.y.qq.com) to obtain the final URL containing `id=` / `disstid=`.
    static func resolveShortLink(_ input: String) async -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let range = trimmed.range(of: #"https?://[^\s]+"#, options: .regularExpression),
              let url = URL(string: String(trimmed[range])) else {
            return trimmed
        }
        if extractPlaylistID(from: url.absoluteString) != nil {
            return url.absoluteString
        }
        var req = AudioService.request(url: url, timeout: 8)
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        if let (_, resp) = try? await URLSession.shared.data(for: req),
           let finalURL = resp.url?.absoluteString {
            return finalURL
        }
        return trimmed
    }

    /// Fetches a QQ Music user's created/collected playlist IDs via uin + optional cookie.
    /// Supports both logged-in cookie sessions and zero-login public QQ UIN sync (LX-Music / MusicFree style).
    static func fetchUserPlaylists(uin: String, cookie: String) async -> [(id: String, name: String)] {
        var results: [(String, String)] = []
        var seen = Set<String>()

        func appendIfValid(id: String, title: String) {
            let trimmedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedID.isEmpty, trimmedID != "0", !trimmedTitle.isEmpty, seen.insert(trimmedID).inserted else { return }
            results.append((trimmedID, trimmedTitle))
        }

        // Endpoint 1: profile homepage (favorite + created playlists)
        if let url = URL(string: "https://c.y.qq.com/rsc/fcgi-bin/fcg_get_profile_homepage.fcg?cid=205360838&userid=\(uin)&reqfrom=1&format=json") {
            var req = AudioService.request(url: url, timeout: 10)
            req.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
            if !cookie.isEmpty { req.setValue(cookie, forHTTPHeaderField: "Cookie") }
            if let (data, _) = try? await URLSession.shared.data(for: req),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let dataObj = json["data"] as? [String: Any] {
                if let mymusic = dataObj["mymusic"] as? [[String: Any]] {
                    for item in mymusic {
                        if let idVal = item["id"], let title = item["title"] as? String {
                            appendIfValid(id: "\(idVal)", title: title)
                        }
                    }
                }
                if let mydiss = dataObj["mydiss"] as? [String: Any],
                   let list = mydiss["list"] as? [[String: Any]] {
                    for item in list {
                        if let idVal = item["dissid"], let title = item["title"] as? String {
                            appendIfValid(id: "\(idVal)", title: title)
                        }
                    }
                }
            }
        }

        // Endpoint 2: user created playlists (works with public QQ UIN even without full cookie)
        if let url = URL(string: "https://c.y.qq.com/rsc/fcgi-bin/fcg_user_created_diss?hostuin=\(uin)&sin=0&size=40&r=\(Int(Date().timeIntervalSince1970))&g_tk=5381&format=json&inCharset=utf8&outCharset=utf-8") {
            var req = AudioService.request(url: url, timeout: 10)
            req.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
            if !cookie.isEmpty { req.setValue(cookie, forHTTPHeaderField: "Cookie") }
            if let (data, _) = try? await URLSession.shared.data(for: req),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let dataObj = json["data"] as? [String: Any],
               let disslist = dataObj["disslist"] as? [[String: Any]] {
                for item in disslist {
                    let tid = item["tid"].map { "\($0)" } ?? ""
                    let name = (item["diss_name"] as? String) ?? ""
                    appendIfValid(id: tid, title: name)
                }
            }
        }

        // Endpoint 3: user collected/fav playlists
        if let url = URL(string: "https://c.y.qq.com/fav/fcgi-bin/fcg_get_profile_order_asset.fcg?g_tk=5381&loginUin=\(uin)&hostUin=\(uin)&format=json&inCharset=utf8&outCharset=utf-8&cid=205360956&userid=\(uin)&reqtype=3&sin=0&ein=30") {
            var req = AudioService.request(url: url, timeout: 10)
            req.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
            if !cookie.isEmpty { req.setValue(cookie, forHTTPHeaderField: "Cookie") }
            if let (data, _) = try? await URLSession.shared.data(for: req),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let dataObj = json["data"] as? [String: Any],
               let cdlist = dataObj["cdlist"] as? [[String: Any]] {
                for item in cdlist {
                    let dissid = item["dissid"].map { "\($0)" } ?? ""
                    let name = QQMusicSyncPlugin.decodeHTMLEntities((item["dissname"] as? String) ?? "")
                    appendIfValid(id: dissid, title: name)
                }
            }
        }

        await AppLogger.shared.log(.metadata, "QQMusic fetched \(results.count) playlists for uin=\(QQMusicSyncPlugin.maskedUIN(uin))")
        return results
    }

    static func fetchPlaylistTracks(playlistID: String, cookie: String = "", maxTracks: Int? = nil) async -> (name: String, tracks: [Track])? {
        let trimmedCookie = cookie.trimmingCharacters(in: .whitespacesAndNewlines)
        let limitParam = maxTracks.map { min(max($0, 20), 1000) } ?? 1000
        let endpoints = [
            "https://music.163.com/api/v6/playlist/detail?id=\(playlistID)&n=\(limitParam)",
            "https://music.163.com/api/playlist/detail?id=\(playlistID)",
        ]
        for endpoint in endpoints {
            guard let url = URL(string: endpoint) else { continue }
            var req = AudioService.request(url: url, timeout: 14)
            req.cachePolicy = .reloadIgnoringLocalCacheData
            req.setValue("https://music.163.com", forHTTPHeaderField: "Referer")
            if !trimmedCookie.isEmpty {
                req.setValue(trimmedCookie, forHTTPHeaderField: "Cookie")
            }
            do {
                let (data, _) = try await URLSession.shared.data(for: req)
                let decoded = try JSONDecoder().decode(NEPlaylistDetailResp.self, from: data)
                let playlistObj = decoded.playlist ?? decoded.result
                guard let playlistObj else { continue }

                var trackByID: [Int: Track] = [:]
                var fallbackOrdered: [Track] = []
                for item in (playlistObj.tracks ?? []) {
                    if let track = makeTrack(from: item) {
                        fallbackOrdered.append(track)
                        if let tid = item.id {
                            trackByID[tid] = track
                        }
                    }
                }

                // NetEase server frequently truncates `playlist.tracks` (e.g. 10/20/200 songs) while
                // `playlist.trackIds` always holds the complete ordered song ID list.
                // When `maxTracks` is supplied (e.g. home shelf cards), cap hydration to avoid fetching
                // 1,300+ tracks on every home load.
                let allOrderedIDs = (playlistObj.trackIds ?? []).compactMap(\.id)
                let orderedIDs: [Int] = {
                    if let maxTracks, allOrderedIDs.count > maxTracks {
                        return Array(allOrderedIDs.prefix(maxTracks))
                    }
                    return allOrderedIDs
                }()
                let finalTracks: [Track]
                if !orderedIDs.isEmpty {
                    let missingIDs = orderedIDs.filter { trackByID[$0] == nil }
                    if !missingIDs.isEmpty {
                        let fetchedByID = await fetchSongsByIDs(missingIDs, cookie: trimmedCookie)
                        finalTracks = mergeOrderedTracks(
                            orderedIDs: orderedIDs,
                            initialByID: trackByID,
                            fetchedByID: fetchedByID
                        )
                    } else {
                        finalTracks = mergeOrderedTracks(
                            orderedIDs: orderedIDs,
                            initialByID: trackByID,
                            fetchedByID: [:]
                        )
                    }
                } else {
                    if let maxTracks, fallbackOrdered.count > maxTracks {
                        finalTracks = Array(fallbackOrdered.prefix(maxTracks))
                    } else {
                        finalTracks = fallbackOrdered
                    }
                }

                guard !finalTracks.isEmpty else { continue }
                let name = playlistObj.name ?? "网易云歌单"
                await AppLogger.shared.log(
                    .metadata,
                    "NetEase plugin synced '\(name)' (\(finalTracks.count)/\(max(orderedIDs.count, playlistObj.trackCount ?? finalTracks.count)) tracks)"
                )
                return (name, finalTracks)
            } catch {
                continue
            }
        }
        return nil
    }

    private static func makeTrack(from item: NETrackItem) -> Track? {
        guard let title = item.name, !title.isEmpty else { return nil }
        let artistList = (item.ar ?? item.artists ?? []).compactMap(\.name).joined(separator: " / ")
        let albumName = item.al?.name ?? item.album?.name ?? ""
        let pic = item.al?.picUrl ?? item.album?.picUrl
        let artURL = pic.flatMap { URL(string: $0) }.flatMap { ArtworkURLUpgrader.upgrade($0) }
        let durMs = item.dt ?? item.duration
        return Track(
            id: "ne:\(item.id ?? Int.random(in: 1...9999999))",
            title: title,
            artist: artistList.isEmpty ? "未知艺人" : artistList,
            album: albumName,
            duration: durMs.map { $0 / 1000.0 },
            artworkURL: artURL
        )
    }

    /// Splits a list of track IDs into fixed-size chunks for `/api/v3/song/detail` batch requests.
    static func chunkIDs(_ ids: [Int], size: Int = 200) -> [[Int]] {
        let step = max(1, size)
        var chunks: [[Int]] = []
        var idx = 0
        while idx < ids.count {
            let end = min(idx + step, ids.count)
            chunks.append(Array(ids[idx..<end]))
            idx = end
        }
        return chunks
    }

    /// Reconstructs the complete ordered playlist tracks from `trackIds` + initial & batch-fetched maps.
    static func mergeOrderedTracks(
        orderedIDs: [Int],
        initialByID: [Int: Track],
        fetchedByID: [Int: Track]
    ) -> [Track] {
        var seen = Set<Int>()
        var result: [Track] = []
        result.reserveCapacity(orderedIDs.count)
        for id in orderedIDs {
            guard seen.insert(id).inserted else { continue }
            if let t = initialByID[id] ?? fetchedByID[id] {
                result.append(t)
            }
        }
        return result
    }

    /// Batch-fetches full NetEase song metadata for missing `trackIds` via `/api/v3/song/detail`.
    private static func fetchSongsByIDs(_ ids: [Int], cookie: String) async -> [Int: Track] {
        guard !ids.isEmpty, let url = URL(string: "https://music.163.com/api/v3/song/detail") else {
            return [:]
        }
        var result: [Int: Track] = [:]
        let chunks = chunkIDs(ids, size: 200)
        for chunk in chunks {
            let cPayload = "[" + chunk.map { "{\"id\":\($0)}" }.joined(separator: ",") + "]"
            var comps = URLComponents()
            comps.queryItems = [URLQueryItem(name: "c", value: cPayload)]
            guard let bodyStr = comps.percentEncodedQuery, let bodyData = bodyStr.data(using: .utf8) else { continue }

            var req = AudioService.request(url: url, timeout: 14)
            req.httpMethod = "POST"
            req.httpBody = bodyData
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            req.setValue("https://music.163.com", forHTTPHeaderField: "Referer")
            if !cookie.isEmpty {
                req.setValue(cookie, forHTTPHeaderField: "Cookie")
            }
            do {
                let (data, _) = try await URLSession.shared.data(for: req)
                let decoded = try JSONDecoder().decode(NESongDetailResp.self, from: data)
                for item in (decoded.songs ?? []) {
                    if let tid = item.id, let track = makeTrack(from: item) {
                        result[tid] = track
                    }
                }
            } catch {
                continue
            }
        }
        return result
    }
    private actor HotChartCache {
        static let shared = HotChartCache()
        private var tracks: [Track] = []
        private var fetchedAt: Date = .distantPast
        private let ttl: TimeInterval = 900

        func cached() -> [Track]? {
            guard !tracks.isEmpty, Date().timeIntervalSince(fetchedAt) < ttl else { return nil }
            return tracks
        }

        func store(_ items: [Track]) {
            guard !items.isEmpty else { return }
            tracks = items
            fetchedAt = Date()
        }
    }

    /// Fetches NetEase Hot Songs chart (playlist 3778678) for multi-platform Home discovery (cached 15 min).
    static func fetchHotChartTracks(limit: Int = 20) async -> [Track] {
        if let cached = await HotChartCache.shared.cached() {
            return Array(cached.prefix(limit))
        }
        guard let detail = await fetchPlaylistTracks(playlistID: "3778678", maxTracks: max(limit, 60)) else { return [] }
        await HotChartCache.shared.store(detail.tracks)
        return Array(detail.tracks.prefix(limit))
    }

    /// Fetches NetEase account-personalized daily recommended songs when logged in.
    private static func fetchDailyRecommendSongs(cookie: String) async -> [Track] {
        guard !cookie.isEmpty,
              let url = URL(string: "https://music.163.com/api/v3/discovery/recommend/songs") else { return [] }
        var req = AudioService.request(url: url, timeout: 10)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("https://music.163.com", forHTTPHeaderField: "Referer")
        req.setValue(cookie, forHTTPHeaderField: "Cookie")
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
            guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                await AppLogger.shared.log(.account, "NetEase daily recommend parse failed (HTTP \(code))")
                return []
            }
            let apiCode = root["code"] as? Int ?? -1
            let dailyRaw = (root["data"] as? [String: Any])?["dailySongs"] as? [[String: Any]]
                ?? (root["recommend"] as? [[String: Any]])
                ?? []
            var tracks: [Track] = []
            for item in dailyRaw {
                guard let name = item["name"] as? String, !name.isEmpty else { continue }
                let arList = (item["ar"] as? [[String: Any]]) ?? (item["artists"] as? [[String: Any]]) ?? []
                let artistName = arList.compactMap { $0["name"] as? String }.joined(separator: " / ")
                let alObj = (item["al"] as? [String: Any]) ?? (item["album"] as? [String: Any])
                let albumName = (alObj?["name"] as? String) ?? ""
                let picStr = (alObj?["picUrl"] as? String)?.replacingOccurrences(of: "http://", with: "https://")
                let durMs = (item["dt"] as? Double) ?? (item["duration"] as? Double) ?? 0
                let tid = item["id"].map { "\($0)" } ?? UUID().uuidString
                tracks.append(Track(
                    id: "ne:\(tid)",
                    title: name,
                    artist: artistName.isEmpty ? "未知艺人" : artistName,
                    album: albumName,
                    duration: durMs > 0 ? durMs / 1000.0 : nil,
                    artworkURL: picStr.flatMap(URL.init(string:))
                ))
            }
            await AppLogger.shared.log(.account, "NetEase daily recommend: HTTP \(code) apiCode=\(apiCode) tracks=\(tracks.count)")
            return tracks
        } catch {
            await AppLogger.shared.log(.account, "NetEase daily recommend error: \(error.localizedDescription)")
            return []
        }
    }

    /// Fetches NetEase account-personalized playlists split into radar recommendations (`/api/v1/discovery/recommend/resource`)
    /// and user's own playlists (`/api/user/playlist`).
    private static func fetchAccountHomeCards(cookie: String) async -> (radar: [NativeHomePlaylistCard], owned: [NativeHomePlaylistCard]) {
        guard !cookie.isEmpty else { return ([], []) }
        var radarSummaries: [(id: String, name: String, subtitle: String, cover: URL?)] = []
        var ownedSummaries: [(id: String, name: String, subtitle: String, cover: URL?)] = []
        var seenIDs = Set<String>()

        let enrichedCookie = cookie.contains("os=") ? cookie : "\(cookie); os=pc; appver=2.9.7"
        if let recURL = URL(string: "https://music.163.com/api/v1/discovery/recommend/resource") {
            var req = AudioService.request(url: recURL, timeout: 10)
            req.cachePolicy = .reloadIgnoringLocalCacheData
            req.setValue("https://music.163.com", forHTTPHeaderField: "Referer")
            req.setValue(BilibiliAudioResolver.desktopUA, forHTTPHeaderField: "User-Agent")
            req.setValue(enrichedCookie, forHTTPHeaderField: "Cookie")
            if let (data, resp) = try? await URLSession.shared.data(for: req),
               let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
                let apiCode = root["code"] as? Int ?? -1
                let recs = root["recommend"] as? [[String: Any]] ?? []
                await AppLogger.shared.log(.account, "NetEase recommend/resource: HTTP \(code) apiCode=\(apiCode) count=\(recs.count)")
                for r in recs.prefix(6) {
                    guard let pid = r["id"].map({ "\($0)" }),
                          let name = r["name"] as? String, !name.isEmpty,
                          seenIDs.insert(pid).inserted else { continue }
                    let desc = (r["copywriter"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "云村雷达推荐"
                    let cover = (r["picUrl"] as? String)?.replacingOccurrences(of: "http://", with: "https://")
                    radarSummaries.append((pid, name, desc, cover.flatMap(URL.init(string:))))
                }
            }
        }

        if let accURL = URL(string: "https://music.163.com/api/nuser/account/get") {
            var accReq = AudioService.request(url: accURL, timeout: 8)
            accReq.cachePolicy = .reloadIgnoringLocalCacheData
            accReq.setValue("https://music.163.com", forHTTPHeaderField: "Referer")
            accReq.setValue(BilibiliAudioResolver.desktopUA, forHTTPHeaderField: "User-Agent")
            accReq.setValue(enrichedCookie, forHTTPHeaderField: "Cookie")
            if let (accData, accResp) = try? await URLSession.shared.data(for: accReq),
               let root = try? JSONSerialization.jsonObject(with: accData) as? [String: Any] {
                let httpCode = (accResp as? HTTPURLResponse)?.statusCode ?? -1
                let apiCode = root["code"] as? Int ?? -1
                let profile = root["profile"] as? [String: Any]
                let account = root["account"] as? [String: Any]
                let uidVal = profile?["userId"] ?? account?["id"]
                if let uidVal {
                    let uid = "\(uidVal)"
                    let userLists = await fetchUserPlaylists(uid: uid, cookie: enrichedCookie)
                    await AppLogger.shared.log(.account, "NetEase user/playlist uid=\(uid.prefix(4))*** count=\(userLists.count)")
                    for pl in userLists.prefix(6) {
                        guard seenIDs.insert(pl.id).inserted else { continue }
                        ownedSummaries.append((pl.id, pl.name, "我的网易云歌单 · \(pl.trackCount) 首", pl.coverURL))
                    }
                } else {
                    await AppLogger.shared.log(.account, "NetEase account/get returned no uid (HTTP \(httpCode) apiCode=\(apiCode))")
                }
            }
        }

        func hydrate(_ list: [(id: String, name: String, subtitle: String, cover: URL?)], prefix: String) async -> [NativeHomePlaylistCard] {
            guard !list.isEmpty else { return [] }
            return await withTaskGroup(of: (Int, NativeHomePlaylistCard?).self) { group in
                for (idx, item) in list.prefix(5).enumerated() {
                    group.addTask {
                        let detail = await fetchPlaylistTracks(playlistID: item.id, cookie: cookie, maxTracks: 50)
                        let tracks = Array((detail?.tracks ?? []).prefix(50))
                        guard !tracks.isEmpty else { return (idx, nil) }
                        let card = NativeHomePlaylistCard(
                            id: "\(prefix):\(item.id)",
                            title: item.name,
                            subtitle: item.subtitle,
                            artworkURL: item.cover ?? tracks.first?.artworkURL,
                            tracks: tracks,
                            remoteSource: "netease",
                            remoteID: item.id
                        )
                        return (idx, card)
                    }
                }
                var indexed: [(Int, NativeHomePlaylistCard)] = []
                for await (idx, card) in group {
                    if let card { indexed.append((idx, card)) }
                }
                return indexed.sorted { $0.0 < $1.0 }.map(\.1)
            }
        }

        async let radarCards = hydrate(radarSummaries, prefix: "ne:radar")
        async let ownedCards = hydrate(ownedSummaries, prefix: "ne:account")
        return await (radarCards, ownedCards)
    }

    /// Fetches NetEase homepage recommended playlists (`/api/personalized`, with `/api/playlist/list` fallback).
    private static func fetchPersonalizedPlaylists(cookie: String, limit: Int = 10) async -> [NativeHomePlaylistCard] {
        var summaries: [(id: String, name: String, subtitle: String, cover: URL?)] = []

        if let url = URL(string: "https://music.163.com/api/personalized?limit=\(limit)") {
            var req = AudioService.request(url: url, timeout: 8)
            req.setValue("https://music.163.com", forHTTPHeaderField: "Referer")
            req.setValue(BilibiliAudioResolver.desktopUA, forHTTPHeaderField: "User-Agent")
            if !cookie.isEmpty {
                req.setValue(cookie, forHTTPHeaderField: "Cookie")
            }
            if let (data, resp) = try? await URLSession.shared.data(for: req),
               let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
               let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let list = root["result"] as? [[String: Any]] {
                summaries = list.prefix(8).compactMap { item in
                    guard let pid = item["id"].map({ "\($0)" }),
                          let name = item["name"] as? String, !name.isEmpty else { return nil }
                    let playCount = (item["playCount"] as? Double) ?? 0
                    let countText: String = {
                        if playCount >= 100_000_000 { return String(format: "%.1f亿播放", playCount / 100_000_000) }
                        if playCount >= 10_000 { return "\(Int(playCount / 10_000))万播放" }
                        return (item["copywriter"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "编辑推荐歌单"
                    }()
                    let cover = (item["picUrl"] as? String)?.replacingOccurrences(of: "http://", with: "https://")
                    return (pid, name, countText, cover.flatMap(URL.init(string:)))
                }
            }
        }

        // Fallback to hot playlist plaza when `/api/personalized` is empty/rate-limited overseas
        if summaries.isEmpty,
           let url = URL(string: "https://music.163.com/api/playlist/list?cat=%E5%85%A8%E9%83%A8&order=hot&limit=\(limit)&offset=0") {
            var req = AudioService.request(url: url, timeout: 8)
            req.setValue("https://music.163.com", forHTTPHeaderField: "Referer")
            req.setValue(BilibiliAudioResolver.desktopUA, forHTTPHeaderField: "User-Agent")
            if !cookie.isEmpty {
                req.setValue(cookie, forHTTPHeaderField: "Cookie")
            }
            if let (data, resp) = try? await URLSession.shared.data(for: req),
               let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
               let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let list = root["playlists"] as? [[String: Any]] {
                summaries = list.prefix(8).compactMap { item in
                    guard let pid = item["id"].map({ "\($0)" }),
                          let name = item["name"] as? String, !name.isEmpty else { return nil }
                    let playCount = (item["playCount"] as? Double) ?? 0
                    let countText: String = {
                        if playCount >= 100_000_000 { return String(format: "%.1f亿播放", playCount / 100_000_000) }
                        if playCount >= 10_000 { return "\(Int(playCount / 10_000))万播放" }
                        return "热门精选歌单"
                    }()
                    let cover = (item["coverImgUrl"] as? String)?.replacingOccurrences(of: "http://", with: "https://")
                    return (pid, name, countText, cover.flatMap(URL.init(string:)))
                }
            }
        }

        guard !summaries.isEmpty else { return [] }

        return await withTaskGroup(of: (Int, NativeHomePlaylistCard?).self) { group in
            for (idx, item) in summaries.enumerated() {
                group.addTask {
                    let detail = await fetchPlaylistTracks(playlistID: item.id, cookie: cookie, maxTracks: 40)
                    let tracks = Array((detail?.tracks ?? []).prefix(40))
                    guard !tracks.isEmpty else { return (idx, nil) }
                    return (idx, NativeHomePlaylistCard(
                        id: "ne:rec:\(item.id)",
                        title: item.name,
                        subtitle: item.subtitle,
                        artworkURL: item.cover ?? tracks.first?.artworkURL,
                        tracks: tracks,
                        remoteSource: "netease",
                        remoteID: item.id
                    ))
                }
            }
            var indexed: [(Int, NativeHomePlaylistCard)] = []
            for await (idx, card) in group {
                if let card { indexed.append((idx, card)) }
            }
            return indexed.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    /// Fetches NetEase Personal FM / 私人漫游 (`/api/v1/radio/get`) when signed in.
    private static func fetchPersonalFM(cookie: String) async -> [Track] {
        guard !cookie.isEmpty,
              let url = URL(string: "https://music.163.com/api/v1/radio/get") else { return [] }
        var req = AudioService.request(url: url, timeout: 8)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("https://music.163.com", forHTTPHeaderField: "Referer")
        req.setValue(cookie, forHTTPHeaderField: "Cookie")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = root["data"] as? [[String: Any]] else {
            return []
        }
        return list.compactMap { item in
            guard let name = item["name"] as? String, !name.isEmpty else { return nil }
            let arList = (item["artists"] as? [[String: Any]]) ?? (item["ar"] as? [[String: Any]]) ?? []
            let artistName = arList.compactMap { $0["name"] as? String }.joined(separator: " / ")
            let alObj = (item["album"] as? [String: Any]) ?? (item["al"] as? [String: Any])
            let albumName = (alObj?["name"] as? String) ?? ""
            let picStr = (alObj?["picUrl"] as? String)?.replacingOccurrences(of: "http://", with: "https://")
            let durMs = (item["duration"] as? Double) ?? (item["dt"] as? Double) ?? 0
            let tid = item["id"].map { "\($0)" } ?? UUID().uuidString
            return Track(
                id: "ne:\(tid)",
                title: name,
                artist: artistName.isEmpty ? "未知艺人" : artistName,
                album: albumName,
                duration: durMs > 0 ? durMs / 1000.0 : nil,
                artworkURL: picStr.flatMap(URL.init(string:))
            )
        }
    }

    /// Fetches a full native NetEase home feed: account daily recommend, personal FM & personal playlists
    /// + real personalized recommended playlists (`/api/personalized`) + official charts + genre charts.
    static func fetchNativeHomeFeed(forceRefresh: Bool = false) async -> PlatformNativeHomeFeed {
        let cookie = AudioService.neteaseCookieHeader() ?? ""
        let isSignedIn = !cookie.isEmpty
        await AppLogger.shared.log(.home, "NetEase fetchNativeHomeFeed start (signedIn=\(isSignedIn), forceRefresh=\(forceRefresh))")

        async let dailyRecTask: [Track] = isSignedIn ? fetchDailyRecommendSongs(cookie: cookie) : []
        async let personalFMTask: [Track] = isSignedIn ? fetchPersonalFM(cookie: cookie) : []
        async let accountCardsTask: (radar: [NativeHomePlaylistCard], owned: [NativeHomePlaylistCard]) = isSignedIn ? fetchAccountHomeCards(cookie: cookie) : ([], [])
        async let personalizedTask = fetchPersonalizedPlaylists(cookie: cookie, limit: 10)
        async let hotTask = fetchPlaylistTracks(playlistID: "3778678", cookie: cookie, maxTracks: 60)
        async let newTask = fetchPlaylistTracks(playlistID: "3779629", cookie: cookie, maxTracks: 60)
        async let surgeTask = fetchPlaylistTracks(playlistID: "19723756", cookie: cookie, maxTracks: 60)
        async let origTask = fetchPlaylistTracks(playlistID: "2884035", cookie: cookie, maxTracks: 60)
        async let rapTask = fetchPlaylistTracks(playlistID: "991319590", cookie: cookie, maxTracks: 50)
        async let edmTask = fetchPlaylistTracks(playlistID: "1978921795", cookie: cookie, maxTracks: 50)
        async let westernTask = fetchPlaylistTracks(playlistID: "2809513713", cookie: cookie, maxTracks: 50)
        async let acgTask = fetchPlaylistTracks(playlistID: "71385702", cookie: cookie, maxTracks: 50)

        let (dailyRec, personalFM, accountResult, personalizedCards) = await (dailyRecTask, personalFMTask, accountCardsTask, personalizedTask)
        let radarCards = accountResult.radar
        let accountCards = accountResult.owned
        let (hot, newPl, surge, orig) = await (hotTask, newTask, surgeTask, origTask)
        let (rap, edm, western, acg) = await (rapTask, edmTask, westernTask, acgTask)
        if isSignedIn && dailyRec.isEmpty && radarCards.isEmpty && accountCards.isEmpty {
            await AppLogger.shared.log(.account, "NetEase signed in but personalized feed empty (cookie may be expired) — using public recommendations")
        }

        let chartEntries: [(id: String, name: String, desc: String, tracks: [Track])] = [
            ("3778678", hot?.name ?? "热歌榜", "云音乐最受欢迎歌曲", hot?.tracks ?? []),
            ("3779629", newPl?.name ?? "新歌榜", "每日更新热门新歌", newPl?.tracks ?? []),
            ("19723756", surge?.name ?? "飙升榜", "热度涨幅最快单曲", surge?.tracks ?? []),
            ("2884035", orig?.name ?? "原创榜", "独立原创音乐精选", orig?.tracks ?? [])
        ]

        let cards: [NativeHomePlaylistCard] = chartEntries.compactMap { entry in
            guard !entry.tracks.isEmpty else { return nil }
            return NativeHomePlaylistCard(
                id: "ne:\(entry.id)",
                title: entry.name,
                subtitle: entry.desc,
                artworkURL: entry.tracks.first?.artworkURL,
                tracks: Array(entry.tracks.prefix(60)),
                remoteSource: "netease",
                remoteID: entry.id
            )
        }

        let genreEntries: [(id: String, name: String, desc: String, tracks: [Track])] = [
            ("991319590", rap?.name ?? "说唱榜", "华语与全球热门说唱", rap?.tracks ?? []),
            ("1978921795", edm?.name ?? "电音榜", "节拍与电子音乐潮流", edm?.tracks ?? []),
            ("2809513713", western?.name ?? "欧美热歌榜", "欧美流行金曲风向", western?.tracks ?? []),
            ("71385702", acg?.name ?? "ACG榜", "动画游戏与二次元精选", acg?.tracks ?? [])
        ]

        let genreCards: [NativeHomePlaylistCard] = genreEntries.compactMap { entry in
            guard !entry.tracks.isEmpty else { return nil }
            return NativeHomePlaylistCard(
                id: "ne:\(entry.id)",
                title: entry.name,
                subtitle: entry.desc,
                artworkURL: entry.tracks.first?.artworkURL,
                tracks: Array(entry.tracks.prefix(50)),
                remoteSource: "netease",
                remoteID: entry.id
            )
        }

        let accountTracks = (radarCards + accountCards).flatMap(\.tracks)
        let daily: [Track] = !dailyRec.isEmpty
            ? Array(dailyRec.prefix(30))
            : (!accountTracks.isEmpty ? Array(accountTracks.prefix(24)) : Array((hot?.tracks ?? []).prefix(24)))
        let secondary: [Track] = !personalFM.isEmpty
            ? personalFM
            : Array((surge?.tracks ?? newPl?.tracks ?? []).prefix(20))
        var artists: [String] = []
        var seen = Set<String>()
        for t in daily + secondary {
            let p = ArtistNormalizer.primaryArtist(from: t.displayArtist)
            if !p.isEmpty, p != "未知艺人", seen.insert(p).inserted {
                artists.append(p)
                if artists.count >= 12 { break }
            }
        }

        var shelves: [NativeHomeShelf] = []
        if !personalizedCards.isEmpty {
            shelves.append(NativeHomeShelf(id: "ne:recommend", title: "推荐歌单", cards: personalizedCards))
        }
        if !radarCards.isEmpty {
            shelves.append(NativeHomeShelf(id: "ne:radar", title: "你的云村雷达歌单", cards: radarCards))
        }
        if !accountCards.isEmpty {
            shelves.append(NativeHomeShelf(id: "ne:account", title: "我的网易云歌单", cards: accountCards))
        }
        if !cards.isEmpty {
            shelves.append(NativeHomeShelf(id: "ne:charts", title: "云音乐排行榜", cards: cards))
        }
        if !genreCards.isEmpty {
            shelves.append(NativeHomeShelf(id: "ne:genres", title: "流派精选榜", cards: genreCards))
        }

        let shortcuts = (radarCards + accountCards).isEmpty ? Array(personalizedCards.prefix(6)) : Array((radarCards + accountCards + personalizedCards).prefix(6))
        await AppLogger.shared.log(.home, "NetEase fetchNativeHomeFeed done: radar=\(radarCards.count) accountCards=\(accountCards.count) rec=\(personalizedCards.count) dailyRec=\(dailyRec.count) fm=\(personalFM.count) shelves=\(shelves.count)")
        return PlatformNativeHomeFeed(
            shortcuts: shortcuts,
            shelves: shelves,
            dailyTracks: daily,
            secondaryTracks: secondary.isEmpty ? daily : secondary,
            topArtists: artists
        )
    }
}

// MARK: - QQ Music Playlist & Chart Sync Plugin

enum QQMusicSyncPlugin {
    static func extractPlaylistID(from input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.allSatisfy(\.isNumber), trimmed.count >= 5 {
            return trimmed
        }
        let patterns = [
            #"(?:playlist/|disstid=|id=)(\d{5,})"#,
            #"(\d{7,})"#
        ]
        for pattern in patterns {
            if let range = trimmed.range(of: pattern, options: .regularExpression) {
                let digits = String(trimmed[range]).filter(\.isNumber)
                if digits.count >= 5 { return digits }
            }
        }
        return nil
    }

    /// Follows QQ Music short links (e.g. c6.y.qq.com) to obtain the final URL containing `id=` / `disstid=`.
    static func resolveShortLink(_ input: String) async -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let range = trimmed.range(of: #"https?://[^\s]+"#, options: .regularExpression),
              let url = URL(string: String(trimmed[range])) else {
            return trimmed
        }
        if extractPlaylistID(from: url.absoluteString) != nil {
            return url.absoluteString
        }
        var req = AudioService.request(url: url, timeout: 8)
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        if let (_, resp) = try? await URLSession.shared.data(for: req),
           let finalURL = resp.url?.absoluteString {
            return finalURL
        }
        return trimmed
    }

    /// Fetches a QQ Music user's created/collected playlist IDs via uin + optional cookie.
    /// Supports both logged-in cookie sessions and zero-login public QQ UIN sync (LX-Music / MusicFree style).
    static func fetchUserPlaylists(uin: String, cookie: String) async -> [(id: String, name: String)] {
        var results: [(String, String)] = []
        var seen = Set<String>()

        func appendIfValid(id: String, title: String) {
            let trimmedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedID.isEmpty, trimmedID != "0", !trimmedTitle.isEmpty, seen.insert(trimmedID).inserted else { return }
            results.append((trimmedID, trimmedTitle))
        }

        // Endpoint 1: profile homepage (favorite + created playlists)
        if let url = URL(string: "https://c.y.qq.com/rsc/fcgi-bin/fcg_get_profile_homepage.fcg?cid=205360838&userid=\(uin)&reqfrom=1&format=json") {
            var req = AudioService.request(url: url, timeout: 10)
            req.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
            if !cookie.isEmpty { req.setValue(cookie, forHTTPHeaderField: "Cookie") }
            if let (data, _) = try? await URLSession.shared.data(for: req),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let dataObj = json["data"] as? [String: Any] {
                if let mymusic = dataObj["mymusic"] as? [[String: Any]] {
                    for item in mymusic {
                        if let idVal = item["id"], let title = item["title"] as? String {
                            appendIfValid(id: "\(idVal)", title: title)
                        }
                    }
                }
                if let mydiss = dataObj["mydiss"] as? [String: Any],
                   let list = mydiss["list"] as? [[String: Any]] {
                    for item in list {
                        if let idVal = item["dissid"], let title = item["title"] as? String {
                            appendIfValid(id: "\(idVal)", title: title)
                        }
                    }
                }
            }
        }

        // Endpoint 2: user created playlists (works with public QQ UIN even without full cookie)
        if let url = URL(string: "https://c.y.qq.com/rsc/fcgi-bin/fcg_user_created_diss?hostuin=\(uin)&sin=0&size=40&r=\(Int(Date().timeIntervalSince1970))&g_tk=5381&format=json&inCharset=utf8&outCharset=utf-8") {
            var req = AudioService.request(url: url, timeout: 10)
            req.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
            if !cookie.isEmpty { req.setValue(cookie, forHTTPHeaderField: "Cookie") }
            if let (data, _) = try? await URLSession.shared.data(for: req),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let dataObj = json["data"] as? [String: Any],
               let disslist = dataObj["disslist"] as? [[String: Any]] {
                for item in disslist {
                    let tid = item["tid"].map { "\($0)" } ?? ""
                    let name = (item["diss_name"] as? String) ?? ""
                    appendIfValid(id: tid, title: name)
                }
            }
        }

        // Endpoint 3: user collected/fav playlists
        if let url = URL(string: "https://c.y.qq.com/fav/fcgi-bin/fcg_get_profile_order_asset.fcg?g_tk=5381&loginUin=\(uin)&hostUin=\(uin)&format=json&inCharset=utf8&outCharset=utf-8&cid=205360956&userid=\(uin)&reqtype=3&sin=0&ein=30") {
            var req = AudioService.request(url: url, timeout: 10)
            req.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
            if !cookie.isEmpty { req.setValue(cookie, forHTTPHeaderField: "Cookie") }
            if let (data, _) = try? await URLSession.shared.data(for: req),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let dataObj = json["data"] as? [String: Any],
               let cdlist = dataObj["cdlist"] as? [[String: Any]] {
                for item in cdlist {
                    let dissid = item["dissid"].map { "\($0)" } ?? ""
                    let name = QQMusicSyncPlugin.decodeHTMLEntities((item["dissname"] as? String) ?? "")
                    appendIfValid(id: dissid, title: name)
                }
            }
        }

        await AppLogger.shared.log(.metadata, "QQMusic fetched \(results.count) playlists for uin=\(QQMusicSyncPlugin.maskedUIN(uin))")
        return results
    }

    /// Decodes common HTML character entities returned by QQ Music JSON APIs (e.g. `&#160;`, `&amp;`, `&#39;`).
    static func decodeHTMLEntities(_ raw: String) -> String {
        guard raw.contains("&") else { return raw }
        var s = raw
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&#160;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
        if s.contains("&#"), let regex = try? NSRegularExpression(pattern: #"&#(?:x([0-9A-Fa-f]+)|(\d+));"#) {
            let ns = s as NSString
            let matches = regex.matches(in: s, range: NSRange(location: 0, length: ns.length))
            for match in matches.reversed() {
                let codePoint: UInt32?
                if match.range(at: 1).location != NSNotFound {
                    codePoint = UInt32(ns.substring(with: match.range(at: 1)), radix: 16)
                } else if match.range(at: 2).location != NSNotFound {
                    codePoint = UInt32(ns.substring(with: match.range(at: 2)), radix: 10)
                } else {
                    codePoint = nil
                }
                if let cp = codePoint, let scalar = UnicodeScalar(cp) {
                    let replacement = cp == 160 ? " " : String(scalar)
                    s = (s as NSString).replacingCharacters(in: match.range, with: replacement)
                }
            }
        }
        return s.replacingOccurrences(of: "\u{00A0}", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func fetchPlaylistTracks(playlistID: String, cookie: String = "") async -> (name: String, tracks: [Track])? {
        guard let url = URL(string: "https://i.y.qq.com/qzone-music/fcg-bin/fcg_ucc_getcdinfo_byids_cp.fcg?type=1&json=1&utf8=1&onlysong=0&disstid=\(playlistID)&format=json") else {
            return nil
        }
        var req = AudioService.request(url: url, timeout: 12)
        req.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        if !cookie.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            req.setValue(cookie.trimmingCharacters(in: .whitespacesAndNewlines), forHTTPHeaderField: "Cookie")
        }
        do {
            let (data, _) = try await URLSession.shared.data(for: req)
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let cdlist = json["cdlist"] as? [[String: Any]],
                  let first = cdlist.first else { return nil }
            let rawName = (first["dissname"] as? String) ?? "QQ 音乐歌单"
            let name = decodeHTMLEntities(rawName)
            let songlist = (first["songlist"] as? [[String: Any]]) ?? []
            let tracks: [Track] = songlist.compactMap { item in
                guard let rawTitle = item["songname"] as? String, !rawTitle.isEmpty else { return nil }
                let title = decodeHTMLEntities(rawTitle)
                let singers = (item["singer"] as? [[String: Any]])?.compactMap { ($0["name"] as? String).map(decodeHTMLEntities) }.joined(separator: " / ") ?? "未知艺人"
                let album = decodeHTMLEntities((item["albumname"] as? String) ?? "")
                let albummid = (item["albummid"] as? String) ?? ""
                let artURL = albummid.isEmpty ? nil : URL(string: "https://y.gtimg.cn/music/photo_new/T002R800x800M000\(albummid).jpg")
                let dur = (item["interval"] as? Double) ?? (item["interval"] as? Int).map(Double.init)
                let songmid = (item["songmid"] as? String) ?? UUID().uuidString
                return Track(
                    id: "qq:\(songmid)",
                    title: title,
                    artist: singers,
                    album: album,
                    duration: dur,
                    artworkURL: artURL
                )
            }
            guard !tracks.isEmpty else { return nil }
            await AppLogger.shared.log(.metadata, "QQMusic plugin synced '\(name)' (\(tracks.count) tracks)")
            return (name, tracks)
        } catch {
            await AppLogger.shared.log(.metadata, "QQMusic playlist fetch failed: \(error.localizedDescription)")
            return nil
        }
    }

    /// Masks raw QQ UIN before writing to diagnostic logs (e.g. `2192093794` -> `219***`).
    static func maskedUIN(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 3 else { return "***" }
        return "\(trimmed.prefix(3))***"
    }

    private actor QQHotChartCache {
        static let shared = QQHotChartCache()
        private var tracks: [Track] = []
        private var fetchedAt: Date = .distantPast
        private let ttl: TimeInterval = 900

        func cached() -> [Track]? {
            guard !tracks.isEmpty, Date().timeIntervalSince(fetchedAt) < ttl else { return nil }
            return tracks
        }

        func store(_ items: [Track]) {
            guard !items.isEmpty else { return }
            tracks = items
            fetchedAt = Date()
        }
    }

    /// Fetches QQ Music Hot Songs Top List (topId = 26) for multi-platform Home discovery (cached 15 min).
    static func fetchHotChartTracks(limit: Int = 20) async -> [Track] {
        if let cached = await QQHotChartCache.shared.cached() {
            return Array(cached.prefix(limit))
        }
        let fetched = await fetchTopListTracks(topID: 26, limit: max(limit, 30))
        await QQHotChartCache.shared.store(fetched)
        return Array(fetched.prefix(limit))
    }

    static func fetchTopListTracks(topID: Int, limit: Int = 30) async -> [Track] {
        guard let url = URL(string: "https://u.y.qq.com/cgi-bin/musicu.fcg") else { return [] }
        var req = AudioService.request(url: url, timeout: 10)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
        let payload: [String: Any] = [
            "detail": [
                "module": "musicToplist.ToplistInfoServer",
                "method": "GetDetail",
                "param": ["topId": topID, "offset": 0, "num": limit]
            ]
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        do {
            let (data, _) = try await URLSession.shared.data(for: req)
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let detail = json["detail"] as? [String: Any],
                  let dataObj = detail["data"] as? [String: Any],
                  let songInfos = dataObj["songInfoList"] as? [[String: Any]] else { return [] }
            return songInfos.compactMap { item in
                guard let title = item["title"] as? String, !title.isEmpty else { return nil }
                let singers = (item["singer"] as? [[String: Any]])?.compactMap { $0["name"] as? String }.joined(separator: " / ") ?? "未知艺人"
                let albumObj = item["album"] as? [String: Any]
                let album = (albumObj?["name"] as? String) ?? ""
                let albummid = (albumObj?["mid"] as? String) ?? ""
                let artURL = albummid.isEmpty ? nil : URL(string: "https://y.gtimg.cn/music/photo_new/T002R800x800M000\(albummid).jpg")
                let dur = (item["interval"] as? Double) ?? (item["interval"] as? Int).map(Double.init)
                let mid = (item["mid"] as? String) ?? UUID().uuidString
                return Track(
                    id: "qq:\(mid)",
                    title: title,
                    artist: singers,
                    album: album,
                    duration: dur,
                    artworkURL: artURL
                )
            }
        } catch {
            return []
        }
    }

    private static func extractCookieValue(named name: String, from header: String) -> String? {
        for part in header.split(separator: ";") {
            let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("\(name)=") {
                return String(trimmed.dropFirst(name.count + 1))
            }
        }
        return nil
    }

    private static func fetchAccountHomeCards(cookie: String) async -> [NativeHomePlaylistCard] {
        guard !cookie.isEmpty else { return [] }
        let rawUin = extractCookieValue(named: "uin", from: cookie)
            ?? extractCookieValue(named: "p_uin", from: cookie)
            ?? extractCookieValue(named: "wxuin", from: cookie)
        let numericUin = (rawUin ?? "").filter(\.isNumber)
        guard !numericUin.isEmpty else {
            await AppLogger.shared.log(.account, "QQMusic cookie present but UIN missing — falling back to public charts")
            return []
        }
        let userLists = await fetchUserPlaylists(uin: numericUin, cookie: cookie)
        await AppLogger.shared.log(.account, "QQMusic account playlists for uin=\(numericUin.prefix(3))***: \(userLists.count)")
        guard !userLists.isEmpty else { return [] }
        let limited = Array(userLists.prefix(6))
        return await withTaskGroup(of: (Int, NativeHomePlaylistCard?).self) { group in
            for (idx, pl) in limited.enumerated() {
                group.addTask {
                    guard let detail = await fetchPlaylistTracks(playlistID: pl.id, cookie: cookie),
                          !detail.tracks.isEmpty else { return (idx, nil) }
                    let card = NativeHomePlaylistCard(
                        id: "qq:account:\(pl.id)",
                        title: detail.name,
                        subtitle: "我的 QQ 音乐歌单 · \(detail.tracks.count) 首",
                        artworkURL: detail.tracks.first?.artworkURL,
                        tracks: Array(detail.tracks.prefix(50))
                    )
                    return (idx, card)
                }
            }
            var indexed: [(Int, NativeHomePlaylistCard)] = []
            for await (idx, card) in group {
                if let card { indexed.append((idx, card)) }
            }
            return indexed.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    /// Fetches QQ Music official recommended playlists (`musicu.fcg` HotRecommendServer) so Home isn't just charts.
    private static func fetchOfficialRecommendedPlaylists(cookie: String) async -> [NativeHomePlaylistCard] {
        guard let url = URL(string: "https://u.y.qq.com/cgi-bin/musicu.fcg") else { return [] }
        let payload: [String: Any] = [
            "comm": ["ct": 24, "cv": 0],
            "recomPlaylist": [
                "method": "get_hot_recommend",
                "param": ["async": 1, "cmd": 2],
                "module": "playlist.HotRecommendServer"
            ]
        ]
        var req = AudioService.request(url: url, timeout: 10)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
        if !cookie.isEmpty { req.setValue(cookie, forHTTPHeaderField: "Cookie") }
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let recom = root["recomPlaylist"] as? [String: Any],
              let dataObj = recom["data"] as? [String: Any],
              let list = dataObj["v_hot"] as? [[String: Any]] else {
            return []
        }

        let summaries: [(id: String, title: String, subtitle: String, cover: URL?)] = list.prefix(6).compactMap { item in
            guard let cid = item["content_id"].map({ "\($0)" }), !cid.isEmpty,
                  let title = item["title"] as? String, !title.isEmpty else { return nil }
            let listenNum = (item["listen_num"] as? Double) ?? 0
            let sub = listenNum >= 10_000
                ? "\(Int(listenNum / 10_000))万收听"
                : ((item["username"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "官方歌单广场")
            let cover = (item["cover"] as? String)?.replacingOccurrences(of: "http://", with: "https://")
            return (cid, title, sub, cover.flatMap(URL.init(string:)))
        }

        return await withTaskGroup(of: (Int, NativeHomePlaylistCard?).self) { group in
            for (idx, item) in summaries.enumerated() {
                group.addTask {
                    guard let detail = await fetchPlaylistTracks(playlistID: item.id, cookie: cookie),
                          !detail.tracks.isEmpty else { return (idx, nil) }
                    return (idx, NativeHomePlaylistCard(
                        id: "qq:plaza:\(item.id)",
                        title: item.title,
                        subtitle: item.subtitle,
                        artworkURL: item.cover ?? detail.tracks.first?.artworkURL,
                        tracks: Array(detail.tracks.prefix(40)),
                        remoteSource: "qq",
                        remoteID: item.id
                    ))
                }
            }
            var indexed: [(Int, NativeHomePlaylistCard)] = []
            for await (idx, card) in group {
                if let card { indexed.append((idx, card)) }
            }
            return indexed.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    static func fetchNativeHomeFeed(forceRefresh: Bool = false) async -> PlatformNativeHomeFeed {
        let cookie = KeychainStore.read(forKey: LoginPlatform.qqMusic.keychainKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let isSignedIn = !cookie.isEmpty
        await AppLogger.shared.log(.home, "QQMusic fetchNativeHomeFeed start (signedIn=\(isSignedIn), forceRefresh=\(forceRefresh))")

        async let accountCardsTask: [NativeHomePlaylistCard] = isSignedIn ? fetchAccountHomeCards(cookie: cookie) : []
        async let plazaCardsTask = fetchOfficialRecommendedPlaylists(cookie: cookie)
        async let hotTask = fetchTopListTracks(topID: 26, limit: 30)
        async let newTask = fetchTopListTracks(topID: 27, limit: 25)
        async let trendTask = fetchTopListTracks(topID: 4, limit: 25)
        async let surgeTask = fetchTopListTracks(topID: 62, limit: 25)
        async let mainlandTask = fetchTopListTracks(topID: 5, limit: 25)
        async let hkTwTask = fetchTopListTracks(topID: 59, limit: 25)
        async let westernTask = fetchTopListTracks(topID: 3, limit: 25)
        async let koreaTask = fetchTopListTracks(topID: 16, limit: 25)
        async let japanTask = fetchTopListTracks(topID: 17, limit: 25)
        let (accountCards, plazaCards) = await (accountCardsTask, plazaCardsTask)
        let (hot, newSongs, trend, surge) = await (hotTask, newTask, trendTask, surgeTask)
        let (mainland, hkTw, western, korea, japan) = await (mainlandTask, hkTwTask, westernTask, koreaTask, japanTask)

        let entries: [(id: String, title: String, subtitle: String, tracks: [Track])] = [
            ("26", "巅峰榜·热歌", "QQ音乐全网热门", hot),
            ("27", "巅峰榜·新歌", "每日发行精选新歌", newSongs),
            ("4", "巅峰榜·流行指数", "热度趋势风向标", trend),
            ("62", "巅峰榜·飙升", "人气暴涨单曲", surge)
        ]

        let cards: [NativeHomePlaylistCard] = entries.compactMap { entry in
            guard !entry.tracks.isEmpty else { return nil }
            return NativeHomePlaylistCard(
                id: "qq:\(entry.id)",
                title: entry.title,
                subtitle: entry.subtitle,
                artworkURL: entry.tracks.first?.artworkURL,
                tracks: entry.tracks
            )
        }

        let regionEntries: [(id: String, title: String, subtitle: String, tracks: [Track])] = [
            ("5", "内地榜", "华语内地热度排行", mainland),
            ("59", "港台榜", "港台流行金曲精选", hkTw),
            ("3", "欧美榜", "Billboard 与欧美潮流", western),
            ("16", "韩国榜", "K-POP 人气单曲", korea),
            ("17", "日本榜", "J-POP 与日系精选", japan)
        ]

        let regionCards: [NativeHomePlaylistCard] = regionEntries.compactMap { entry in
            guard !entry.tracks.isEmpty else { return nil }
            return NativeHomePlaylistCard(
                id: "qq:\(entry.id)",
                title: entry.title,
                subtitle: entry.subtitle,
                artworkURL: entry.tracks.first?.artworkURL,
                tracks: entry.tracks
            )
        }

        let accountTracks = accountCards.flatMap(\.tracks)
        let daily: [Track] = !accountTracks.isEmpty
            ? Array((accountTracks.prefix(18) + hot.prefix(12)))
            : Array(hot.prefix(24))

        var artists: [String] = []
        var seen = Set<String>()
        for t in daily + newSongs {
            let p = ArtistNormalizer.primaryArtist(from: t.displayArtist)
            if !p.isEmpty, p != "未知艺人", seen.insert(p).inserted {
                artists.append(p)
                if artists.count >= 12 { break }
            }
        }

        var shelves: [NativeHomeShelf] = []
        if !plazaCards.isEmpty {
            shelves.append(NativeHomeShelf(id: "qq:plaza", title: "官方歌单广场", cards: plazaCards))
        }
        if !accountCards.isEmpty {
            shelves.append(NativeHomeShelf(id: "qq:account", title: "我的 QQ 音乐账号歌单", cards: accountCards))
        }
        if !cards.isEmpty {
            shelves.append(NativeHomeShelf(id: "qq:charts", title: "QQ音乐巅峰榜单", cards: cards))
        }
        if !regionCards.isEmpty {
            shelves.append(NativeHomeShelf(id: "qq:regions", title: "地区与分类精选", cards: regionCards))
        }

        let shortcuts = accountCards.isEmpty ? Array((plazaCards + regionCards).prefix(6)) : Array((accountCards + plazaCards).prefix(6))
        await AppLogger.shared.log(.home, "QQMusic fetchNativeHomeFeed done: plaza=\(plazaCards.count) accountCards=\(accountCards.count) shelves=\(shelves.count) daily=\(daily.count)")
        return PlatformNativeHomeFeed(
            shortcuts: shortcuts,
            shelves: shelves,
            dailyTracks: daily,
            secondaryTracks: surge.isEmpty ? (newSongs.isEmpty ? hot : Array(newSongs.prefix(20))) : Array(surge.prefix(20)),
            topArtists: artists
        )
    }
}

// MARK: - Qishui Music (汽水音乐 / 抖音音乐) Playlist & Chart Sync Plugin

enum QishuiSyncPlugin {
    static func extractShareURL(from input: String) -> URL? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let range = trimmed.range(of: #"https?://[^\s]+"#, options: .regularExpression) else {
            return URL(string: trimmed)
        }
        return URL(string: String(trimmed[range]))
    }

    /// Parses a Qishui / Douyin music shared playlist link (follows short redirects and extracts embedded JSON tracks).
    static func fetchPlaylistFromShareInput(_ input: String) async -> (id: String, name: String, tracks: [Track])? {
        guard let url = extractShareURL(from: input) else { return nil }
        var req = AudioService.request(url: url, timeout: 12)
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_3 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.3 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let finalURL = resp.url?.absoluteString ?? url.absoluteString
            guard let html = String(data: data, encoding: .utf8), !html.isEmpty else { return nil }

            let playlistID: String = {
                if let range = finalURL.range(of: #"(?:playlist_id=|playlist/|id=)(\d{6,})"#, options: .regularExpression) {
                    return String(finalURL[range]).filter(\.isNumber)
                }
                return StableHash.hex(finalURL)
            }()

            var playlistName = "汽水音乐歌单"
            var tracks: [Track] = []

            // Extract JSON payload from `_ROUTER_DATA = {...}` or `<script id="RENDER_DATA">` or embedded track objects.
            if let routerRange = html.range(of: "_ROUTER_DATA\\s*=\\s*(\\{.+?\\});?\\s*</script>", options: .regularExpression) {
                let matched = String(html[routerRange])
                if let braceStart = matched.firstIndex(of: "{"), let braceEnd = matched.lastIndex(of: "}") {
                    let jsonStr = String(matched[braceStart...braceEnd])
                    if let jsonData = jsonStr.data(using: .utf8),
                       let obj = try? JSONSerialization.jsonObject(with: jsonData) {
                        if let name = findFirstString(in: obj, keys: ["playlist_name", "title", "name"]), !name.isEmpty {
                            playlistName = name
                        }
                        collectTracks(in: obj, into: &tracks)
                    }
                }
            }

            // Fallback: regex scan for `"name":"...","artists":[...]` blocks in SSR HTML
            if tracks.isEmpty {
                let pattern = #""track"\s*:\s*\{[^\{\}]{0,800}?"name"\s*:\s*"([^"]+)"[^\{\}]{0,800}?"artists"\s*:\s*\[\s*\{[^\}\]]{0,200}?"name"\s*:\s*"([^"]+)""#
                if let regex = try? NSRegularExpression(pattern: pattern) {
                    let ns = html as NSString
                    for match in regex.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
                        guard match.numberOfRanges >= 3 else { continue }
                        let title = ns.substring(with: match.range(at: 1))
                        let artist = ns.substring(with: match.range(at: 2))
                        guard !title.isEmpty else { continue }
                        tracks.append(Track(
                            id: "qishui:\(title.lowercased()):\(artist.lowercased())",
                            title: title,
                            artist: artist,
                            album: ""
                        ))
                    }
                }
            }

            // Deduplicate
            var seen = Set<String>()
            let unique = tracks.filter { t in
                seen.insert("\(t.title.lowercased())||\(t.artist.lowercased())").inserted
            }
            guard !unique.isEmpty else { return nil }
            await AppLogger.shared.log(.metadata, "Qishui plugin parsed '\(playlistName)' (\(unique.count) tracks)")
            return (playlistID, playlistName, unique)
        } catch {
            await AppLogger.shared.log(.metadata, "Qishui playlist fetch failed: \(error.localizedDescription)")
            return nil
        }
    }

    /// Verifies a Qishui / Douyin session cookie via Luna PC user-info endpoints (Coda-aligned validation).
    /// Returns the account nickname when the session is valid, or nil if expired / unauthenticated.
    static func verifySession(cookie: String) async -> String? {
        let trimmed = cookie.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let endpoints = [
            "https://api.qishui.com/luna/pc/user/info",
            "https://beta-luna.douyin.com/luna/pc/user/info",
            "https://music.douyin.com/luna/pc/user/info"
        ]
        for ep in endpoints {
            guard let url = URL(string: ep) else { continue }
            var req = AudioService.request(url: url, timeout: 8)
            req.setValue(BilibiliAudioResolver.desktopUA, forHTTPHeaderField: "User-Agent")
            req.setValue("https://music.douyin.com/qishui", forHTTPHeaderField: "Referer")
            req.setValue("https://music.douyin.com", forHTTPHeaderField: "Origin")
            req.setValue(trimmed, forHTTPHeaderField: "Cookie")
            guard let (data, resp) = try? await URLSession.shared.data(for: req),
                  let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                continue
            }
            if let statusCode = json["status_code"] as? Int, statusCode != 0 {
                continue
            }
            let userDict = (json["user"] as? [String: Any])
                ?? (json["user_info"] as? [String: Any])
                ?? ((json["data"] as? [String: Any])?["user"] as? [String: Any])
                ?? ((json["data"] as? [String: Any])?["user_info"] as? [String: Any])
                ?? (json["data"] as? [String: Any])
            let nickname = (userDict?["nickname"] as? String)
                ?? (userDict?["nick_name"] as? String)
                ?? (userDict?["name"] as? String)
            if let nickname, !nickname.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return nickname.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            // If user_id / uid is present without nickname, still confirm valid session
            if let uid = (userDict?["id"] as? String) ?? (userDict?["uid"] as? String) ?? (userDict?["id"] as? Int).map(String.init),
               !uid.isEmpty, uid != "0" {
                return "汽水用户 \(uid.suffix(4))"
            }
        }
        return nil
    }

    /// Attempts to fetch the signed-in user's personal Qishui / Douyin playlists via Luna PC endpoints.
    static func fetchPersonalPlaylists(cookie: String) async -> [(id: String, name: String, tracks: [Track])] {
        let trimmed = cookie.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let endpoints = [
            "https://api.qishui.com/luna/pc/me/playlist?count=30&cursor=0",
            "https://beta-luna.douyin.com/luna/pc/me/playlist?count=30&cursor=0"
        ]
        var summaries: [(id: String, name: String)] = []
        var seen = Set<String>()

        for ep in endpoints {
            guard let url = URL(string: ep) else { continue }
            var req = AudioService.request(url: url, timeout: 10)
            req.setValue(BilibiliAudioResolver.desktopUA, forHTTPHeaderField: "User-Agent")
            req.setValue("https://music.douyin.com/", forHTTPHeaderField: "Referer")
            req.setValue(trimmed, forHTTPHeaderField: "Cookie")
            guard let (data, resp) = try? await URLSession.shared.data(for: req),
                  let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                continue
            }
            let candidates = (json["playlists"] as? [[String: Any]])
                ?? ((json["data"] as? [String: Any])?["playlists"] as? [[String: Any]])
                ?? []
            for item in candidates {
                let pid = (item["id"] as? String) ?? (item["playlist_id"] as? String) ?? (item["id"] as? Int).map(String.init) ?? ""
                let title = (item["title"] as? String) ?? (item["name"] as? String) ?? ""
                if !pid.isEmpty, !title.isEmpty, seen.insert(pid).inserted {
                    summaries.append((pid, title))
                }
            }
            if !summaries.isEmpty { break }
        }

        var results: [(id: String, name: String, tracks: [Track])] = []
        for summary in summaries.prefix(10) {
            if let share = await fetchPlaylistFromShareInput("https://music.douyin.com/qishui/share/playlist?playlist_id=\(summary.id)") {
                results.append((summary.id, summary.name, share.tracks))
            }
        }
        return results
    }

    /// Fetches Qishui / Douyin trending tracks for Home discovery (uses Douyin Hot Songs chart + iTunes fallback).
    static func fetchHotChartTracks(limit: Int = 24) async -> [Track] {
        // Douyin / Qishui trending chart ID on NetEase mirror (抖音排行榜 2250011882)
        if let chart = await NetEaseSyncPlugin.fetchPlaylistTracks(playlistID: "2250011882"), !chart.tracks.isEmpty {
            return Array(chart.tracks.prefix(limit))
        }
        return await PublicMetadataService.searchTracks(query: "抖音 汽水 热门 流行", limit: limit, country: "cn")
    }

    static func fetchNativeHomeFeed(forceRefresh: Bool = false) async -> PlatformNativeHomeFeed {
        let cookie = KeychainStore.read(forKey: LoginPlatform.qishui.keychainKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let isSignedIn = !cookie.isEmpty
        await AppLogger.shared.log(.home, "Qishui fetchNativeHomeFeed start (signedIn=\(isSignedIn), forceRefresh=\(forceRefresh))")

        async let personalTask: [(id: String, name: String, tracks: [Track])] = isSignedIn
            ? fetchPersonalPlaylists(cookie: cookie)
            : []
        // Use live daily-updated charts with capped track hydration so Qishui loads fast and stays rich.
        async let douyinTask = NetEaseSyncPlugin.fetchPlaylistTracks(playlistID: "2250011882", maxTracks: 35)
        async let surgeTask = NetEaseSyncPlugin.fetchPlaylistTracks(playlistID: "19723756", maxTracks: 30)
        async let newTask = NetEaseSyncPlugin.fetchPlaylistTracks(playlistID: "3779629", maxTracks: 30)
        async let netHotTask = NetEaseSyncPlugin.fetchPlaylistTracks(playlistID: "6723173524", maxTracks: 30)
        async let hotTask = NetEaseSyncPlugin.fetchPlaylistTracks(playlistID: "3778678", maxTracks: 30)
        async let origTask = NetEaseSyncPlugin.fetchPlaylistTracks(playlistID: "2884035", maxTracks: 30)
        async let edmTask = NetEaseSyncPlugin.fetchPlaylistTracks(playlistID: "1978921795", maxTracks: 30)
        async let rapTask = NetEaseSyncPlugin.fetchPlaylistTracks(playlistID: "991319590", maxTracks: 30)

        let personalPlaylists = await personalTask
        let (douyin, surge, newPl) = await (douyinTask, surgeTask, newTask)
        let (netHot, hot, orig) = await (netHotTask, hotTask, origTask)
        let (edm, rap) = await (edmTask, rapTask)

        let accountCards: [NativeHomePlaylistCard] = personalPlaylists.prefix(6).compactMap { pl in
            guard !pl.tracks.isEmpty else { return nil }
            return NativeHomePlaylistCard(
                id: "qishui:account:\(pl.id)",
                title: pl.name,
                subtitle: "我的汽水歌单 · \(pl.tracks.count) 首",
                artworkURL: pl.tracks.first?.artworkURL,
                tracks: Array(pl.tracks.prefix(50))
            )
        }
        if isSignedIn {
            await AppLogger.shared.log(.account, "Qishui account feed: personalPlaylists=\(personalPlaylists.count) hydratedCards=\(accountCards.count)")
        }

        let douyinTracks = Array((douyin?.tracks ?? []).prefix(30))
        let surgeTracks = Array((surge?.tracks ?? []).prefix(25))
        let newTracks = Array((newPl?.tracks ?? []).prefix(25))
        let netHotTracks = Array((netHot?.tracks ?? []).prefix(25))
        let hotTracks = Array((hot?.tracks ?? []).prefix(25))
        let origTracks = Array((orig?.tracks ?? []).prefix(25))
        let edmTracks = Array((edm?.tracks ?? []).prefix(25))
        let rapTracks = Array((rap?.tracks ?? []).prefix(25))

        var cards: [NativeHomePlaylistCard] = []
        if !douyinTracks.isEmpty {
            cards.append(NativeHomePlaylistCard(
                id: "qishui:hot",
                title: "汽水抖音热歌榜",
                subtitle: "抖音实时热播精选",
                artworkURL: douyinTracks.first?.artworkURL,
                tracks: douyinTracks,
                remoteSource: "netease",
                remoteID: "2250011882"
            ))
        }
        if !surgeTracks.isEmpty {
            cards.append(NativeHomePlaylistCard(
                id: "qishui:viral",
                title: "今日飙升热单",
                subtitle: "热度涨幅最快单曲",
                artworkURL: surgeTracks.first?.artworkURL,
                tracks: surgeTracks,
                remoteSource: "netease",
                remoteID: "19723756"
            ))
        }
        if !netHotTracks.isEmpty {
            cards.append(NativeHomePlaylistCard(
                id: "qishui:nethot",
                title: "全网刷屏热歌",
                subtitle: "短视频同款 BGM",
                artworkURL: netHotTracks.first?.artworkURL,
                tracks: netHotTracks,
                remoteSource: "netease",
                remoteID: "6723173524"
            ))
        }

        var sceneCards: [NativeHomePlaylistCard] = []
        if !newTracks.isEmpty {
            sceneCards.append(NativeHomePlaylistCard(
                id: "qishui:new",
                title: "每日新歌速递",
                subtitle: "最新发行流行单曲",
                artworkURL: newTracks.first?.artworkURL,
                tracks: newTracks,
                remoteSource: "netease",
                remoteID: "3779629"
            ))
        }
        if !hotTracks.isEmpty {
            sceneCards.append(NativeHomePlaylistCard(
                id: "qishui:allhot",
                title: "热门金曲电台",
                subtitle: "全网高播放量精选",
                artworkURL: hotTracks.first?.artworkURL,
                tracks: hotTracks,
                remoteSource: "netease",
                remoteID: "3778678"
            ))
        }
        if !origTracks.isEmpty {
            sceneCards.append(NativeHomePlaylistCard(
                id: "qishui:orig",
                title: "独立原创精选",
                subtitle: "宝藏音乐人新声",
                artworkURL: origTracks.first?.artworkURL,
                tracks: origTracks,
                remoteSource: "netease",
                remoteID: "2884035"
            ))
        }

        var radioCards: [NativeHomePlaylistCard] = []
        if !edmTracks.isEmpty {
            radioCards.append(NativeHomePlaylistCard(
                id: "qishui:edm",
                title: "节拍电音漫游",
                subtitle: "律动与氛围电子精选",
                artworkURL: edmTracks.first?.artworkURL,
                tracks: edmTracks,
                remoteSource: "netease",
                remoteID: "1978921795"
            ))
        }
        if !rapTracks.isEmpty {
            radioCards.append(NativeHomePlaylistCard(
                id: "qishui:rap",
                title: "中文说唱潮流",
                subtitle: "热门 Hip-Hop 单曲",
                artworkURL: rapTracks.first?.artworkURL,
                tracks: rapTracks,
                remoteSource: "netease",
                remoteID: "991319590"
            ))
        }
        if !origTracks.isEmpty {
            radioCards.append(NativeHomePlaylistCard(
                id: "qishui:indie",
                title: "深夜独立原声",
                subtitle: "宝藏音乐人新声电台",
                artworkURL: origTracks.dropFirst().first?.artworkURL ?? origTracks.first?.artworkURL,
                tracks: origTracks,
                remoteSource: "netease",
                remoteID: "2884035"
            ))
        }

        let accountTracks = accountCards.flatMap(\.tracks)
        let primary = !accountTracks.isEmpty
            ? Array((accountTracks.prefix(18) + douyinTracks.prefix(10)))
            : (douyinTracks.isEmpty ? (surgeTracks.isEmpty ? hotTracks : surgeTracks) : douyinTracks)
        let secondary = surgeTracks.isEmpty ? newTracks : surgeTracks
        var artists: [String] = []
        var seen = Set<String>()
        for t in primary + secondary {
            let p = ArtistNormalizer.primaryArtist(from: t.displayArtist)
            if !p.isEmpty, p != "未知艺人", seen.insert(p).inserted {
                artists.append(p)
                if artists.count >= 12 { break }
            }
        }
        var shelves: [NativeHomeShelf] = []
        if !accountCards.isEmpty {
            shelves.append(NativeHomeShelf(id: "qishui:account", title: "我的汽水账号歌单", cards: accountCards))
        }
        if !cards.isEmpty {
            shelves.append(NativeHomeShelf(id: "qishui:featured", title: "汽水音乐精选", cards: cards))
        }
        if !sceneCards.isEmpty {
            shelves.append(NativeHomeShelf(id: "qishui:scenes", title: "实时分类榜单", cards: sceneCards))
        }
        if !radioCards.isEmpty {
            shelves.append(NativeHomeShelf(id: "qishui:radios", title: "风格电台推荐", cards: radioCards))
        }
        let shortcuts = accountCards.isEmpty ? Array((cards + sceneCards).prefix(4)) : Array((accountCards + cards).prefix(6))
        await AppLogger.shared.log(.home, "Qishui fetchNativeHomeFeed done: accountCards=\(accountCards.count) shelves=\(shelves.count) daily=\(primary.count)")
        return PlatformNativeHomeFeed(
            shortcuts: shortcuts,
            shelves: shelves,
            dailyTracks: Array(primary.prefix(24)),
            secondaryTracks: secondary.isEmpty ? Array(primary.dropFirst(min(4, primary.count))) : secondary,
            topArtists: artists
        )
    }

    private static func findFirstString(in node: Any, keys: [String]) -> String? {
        if let dict = node as? [String: Any] {
            for k in keys {
                if let val = dict[k] as? String, !val.isEmpty, val.count < 80 {
                    return val
                }
            }
            for v in dict.values {
                if let hit = findFirstString(in: v, keys: keys) { return hit }
            }
        } else if let arr = node as? [Any] {
            for el in arr {
                if let hit = findFirstString(in: el, keys: keys) { return hit }
            }
        }
        return nil
    }

    private static func collectTracks(in node: Any, into result: inout [Track]) {
        if let dict = node as? [String: Any] {
            if let name = (dict["name"] as? String) ?? (dict["track_name"] as? String),
               !name.isEmpty,
               let artistsArr = dict["artists"] as? [[String: Any]], !artistsArr.isEmpty {
                let artistNames = artistsArr.compactMap { $0["name"] as? String }.filter { !$0.isEmpty }.joined(separator: " / ")
                if !artistNames.isEmpty {
                    let albumObj = dict["album"] as? [String: Any]
                    let albumName = (albumObj?["name"] as? String) ?? ""
                    let coverObj = albumObj?["url_cover"] as? [String: Any]
                    let urls = coverObj?["urls"] as? [String]
                    let artURL = urls?.first.flatMap { URL(string: $0) }
                    let durMs = (dict["duration"] as? Double) ?? (dict["duration"] as? Int).map(Double.init)
                    let durSec: TimeInterval? = durMs.map { $0 > 1000 ? $0 / 1000.0 : $0 }
                    let tid = (dict["id"] as? String) ?? "\(name.lowercased()):\(artistNames.lowercased())"
                    result.append(Track(
                        id: "qishui:\(tid)",
                        title: name,
                        artist: artistNames,
                        album: albumName,
                        duration: durSec,
                        artworkURL: artURL
                    ))
                    return
                }
            }
            for v in dict.values {
                collectTracks(in: v, into: &result)
            }
        } else if let arr = node as? [Any] {
            for el in arr {
                collectTracks(in: el, into: &result)
            }
        }
    }
}

// MARK: - YouTube / YouTube Music Playlist & Discovery Plugin

enum YouTubeSyncPlugin {
    private static let innerTubeKey = "AIzaSyAO_FJ2SlqU8Q4STEHLGCilw_Y9_11qcW8"

    static func extractPlaylistID(from input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let range = trimmed.range(of: #"list=([A-Za-z0-9_-]{10,})"#, options: .regularExpression) {
            return String(trimmed[range]).replacingOccurrences(of: "list=", with: "")
        }
        if trimmed.hasPrefix("PL") || trimmed.hasPrefix("OLAK5uy_") || trimmed.hasPrefix("RDCLAK") {
            return trimmed
        }
        return nil
    }

    static func fetchPlaylistTracks(playlistID: String) async -> (name: String, tracks: [Track])? {
        guard let url = URL(string: "https://www.youtube.com/youtubei/v1/browse?key=\(innerTubeKey)") else { return nil }
        var req = AudioService.request(url: url, timeout: 12)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "context": ["client": ["clientName": "WEB", "clientVersion": "2.20240111.09.00", "hl": "zh-CN"]],
            "browseId": playlistID.hasPrefix("VL") ? playlistID : "VL\(playlistID)"
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        do {
            let (data, _) = try await URLSession.shared.data(for: req)
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            let headerTitle = ((json["metadata"] as? [String: Any])?["playlistMetadataRenderer"] as? [String: Any])?["title"] as? String
            var tracks: [Track] = []
            collectPlaylistVideos(in: json, into: &tracks)
            guard !tracks.isEmpty else { return nil }
            await AppLogger.shared.log(.metadata, "YouTube plugin synced '\(headerTitle ?? playlistID)' (\(tracks.count) tracks)")
            return (headerTitle ?? "YouTube 歌单", tracks)
        } catch {
            await AppLogger.shared.log(.metadata, "YouTube playlist fetch failed: \(error.localizedDescription)")
            return nil
        }
    }

    static func fetchTrendingMusicTracks(limit: Int = 12) async -> [Track] {
        await fetchMusicSearchTracks(query: "官方MV 热门歌曲 Official Audio", limit: limit)
    }

    static func fetchMusicSearchTracks(query: String, limit: Int = 16, params: String? = nil) async -> [Track] {
        guard let url = URL(string: "https://www.youtube.com/youtubei/v1/search?key=\(innerTubeKey)") else { return [] }
        var req = AudioService.request(url: url, timeout: 8)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let auth = YouTubeAuthHelper.authHeaders(origin: "https://www.youtube.com")
        for (k, v) in auth {
            req.setValue(v, forHTTPHeaderField: k)
        }
        var body: [String: Any] = [
            "context": ["client": ["clientName": "WEB", "clientVersion": "2.20250401.01.00", "hl": "zh-CN"]],
            "query": query
        ]
        if let params, !params.isEmpty {
            body["params"] = params
        }
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        var tracks: [Track] = []
        collectSearchVideos(in: json, into: &tracks, limit: limit)
        return tracks
    }

    /// Calls YouTube Music InnerTube `/browse` with optional `params` (for mood chips) and signed-in `SAPISIDHASH` headers.
    private static func browseYouTubeMusic(browseID: String, params: String? = nil, allowAnonymous: Bool = false) async -> [String: Any]? {
        let isSignedIn = YouTubeAuthHelper.hasSAPISID()
        guard (isSignedIn || allowAnonymous),
              let url = URL(string: "https://music.youtube.com/youtubei/v1/browse?key=\(innerTubeKey)") else {
            return nil
        }
        var req = AudioService.request(url: url, timeout: 10)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if isSignedIn {
            for (k, v) in YouTubeAuthHelper.authHeaders(origin: "https://music.youtube.com") {
                req.setValue(v, forHTTPHeaderField: k)
            }
        }
        var body: [String: Any] = [
            "context": [
                "client": [
                    "clientName": "WEB_REMIX",
                    "clientVersion": "1.20250401.01.00",
                    "hl": "zh-CN"
                ]
            ],
            "browseId": browseID
        ]
        if let params, !params.isEmpty {
            body["params"] = params
        }
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return json
    }

    /// Official YouTube Music Mood Chip InnerTube `params` tokens + search fallback query.
    static func fetchMoodQuickPicks(moodKey: String, limit: Int = 20) async -> [Track] {
        let moodSpec: (params: String, fallbackQuery: String) = {
            switch moodKey {
            case "活力": return ("ggMPOg1uX1JOQWZFeDByc2Jm", "Energetic Pop Workout Hits Official Audio")
            case "放松": return ("ggMPOg1uX044Z2o5WERLckpU", "Chill Relaxing Acoustic Lo-fi Official Audio")
            case "运动": return ("ggMPOg1uXzIxYkNac21YZ2Z0", "Workout Gym Motivation Music Official Audio")
            case "专注": return ("ggMPOg1uX0tOQnB6b2lKMEtF", "Deep Focus Study Instrumental Music Official Audio")
            case "通勤": return ("ggMPOg1uX044Z2o5WERLckpU", "Driving Commute Pop Hits Official Audio")
            default: return ("", "")
            }
        }()
        guard !moodSpec.params.isEmpty else { return [] }
        if let json = await browseYouTubeMusic(browseID: "FEmusic_home", params: moodSpec.params, allowAnonymous: true) {
            var tracks: [Track] = []
            var seen = Set<String>()
            collectMusicHomeItems(in: json, into: &tracks, seen: &seen, limit: limit)
            if !tracks.isEmpty {
                await AppLogger.shared.log(.home, "YouTube mood '\(moodKey)' InnerTube browse ok: tracks=\(tracks.count)")
                return tracks
            }
        }
        return await fetchMusicSearchTracks(query: moodSpec.fallbackQuery, limit: limit)
    }

    /// Fetches user's YouTube Music Liked Songs (`FEmusic_liked_videos`) for account sync.
    static func fetchLikedSongs(limit: Int = 50) async -> [Track] {
        guard let json = await browseYouTubeMusic(browseID: "FEmusic_liked_videos") else { return [] }
        var tracks: [Track] = []
        var seen = Set<String>()
        collectMusicHomeItems(in: json, into: &tracks, seen: &seen, limit: limit)
        await AppLogger.shared.log(.account, "YouTube FEmusic_liked_videos: tracks=\(tracks.count)")
        return tracks
    }

    /// Fetches user's YouTube Music Playlists (`FEmusic_liked_playlists`) with tracks for account sync.
    static func fetchAccountPlaylists(limit: Int = 8) async -> [(id: String, name: String, tracks: [Track])] {
        guard let json = await browseYouTubeMusic(browseID: "FEmusic_liked_playlists") else { return [] }
        var rawPlaylists: [(browseID: String, title: String)] = []
        var seenIDs = Set<String>()
        collectTwoRowPlaylists(in: json, into: &rawPlaylists, seen: &seenIDs, limit: limit)
        guard !rawPlaylists.isEmpty else { return [] }

        return await withTaskGroup(of: (Int, (id: String, name: String, tracks: [Track])?).self) { group in
            for (idx, item) in rawPlaylists.enumerated() {
                group.addTask {
                    guard let plJSON = await browseYouTubeMusic(browseID: item.browseID) else { return (idx, nil) }
                    var tracks: [Track] = []
                    var seen = Set<String>()
                    collectMusicHomeItems(in: plJSON, into: &tracks, seen: &seen, limit: 40)
                    guard !tracks.isEmpty else { return (idx, nil) }
                    return (idx, (id: item.browseID, name: item.title, tracks: tracks))
                }
            }
            var indexed: [(Int, (id: String, name: String, tracks: [Track]))] = []
            for await (idx, entry) in group {
                if let entry { indexed.append((idx, entry)) }
            }
            return indexed.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    /// Extracts real YouTube Music home shelves (`musicCarouselShelfRenderer`) preserving native section titles.
    static func parseMusicHomeShelves(from json: [String: Any]) -> (listenAgain: [Track], quickPicks: [Track], shelves: [NativeHomeShelf]) {
        var rawShelves: [(title: String, tracks: [Track], cards: [NativeHomePlaylistCard])] = []
        collectCarouselShelves(in: json, into: &rawShelves)

        var listenAgain: [Track] = []
        var quickPicks: [Track] = []
        var nativeShelves: [NativeHomeShelf] = []

        for (idx, shelf) in rawShelves.enumerated() {
            let lower = shelf.title.lowercased()
            if (lower.contains("再次聆听") || lower.contains("listen again")) && !shelf.tracks.isEmpty {
                listenAgain = Array(shelf.tracks.prefix(12))
            } else if (lower.contains("快速点播") || lower.contains("quick picks")) && !shelf.tracks.isEmpty {
                quickPicks = Array(shelf.tracks.prefix(24))
            } else if !shelf.tracks.isEmpty {
                if quickPicks.isEmpty {
                    quickPicks = Array(shelf.tracks.prefix(20))
                }
                let card = NativeHomePlaylistCard(
                    id: "yt:account:shelf:\(idx)",
                    title: shelf.title,
                    subtitle: "YouTube Music 账号专属 · \(shelf.tracks.count) 首",
                    artworkURL: shelf.tracks.first?.artworkURL,
                    tracks: shelf.tracks
                )
                nativeShelves.append(NativeHomeShelf(id: "yt:account:shelf:\(idx)", title: shelf.title, cards: [card]))
            }
        }
        return (listenAgain, quickPicks, nativeShelves)
    }

    private static func collectCarouselShelves(
        in obj: Any,
        into out: inout [(title: String, tracks: [Track], cards: [NativeHomePlaylistCard])]
    ) {
        if let dict = obj as? [String: Any] {
            if let shelf = dict["musicCarouselShelfRenderer"] as? [String: Any] {
                let headerTitle: String = {
                    let h = shelf["header"] as? [String: Any]
                    let basic = h?["musicCarouselShelfBasicHeaderRenderer"] as? [String: Any]
                    let titleRuns = (basic?["title"] as? [String: Any])?["runs"] as? [[String: Any]]
                    return titleRuns?.compactMap { $0["text"] as? String }.joined() ?? ""
                }()
                if !headerTitle.isEmpty {
                    var tracks: [Track] = []
                    var seen = Set<String>()
                    collectMusicHomeItems(in: shelf["contents"] ?? [], into: &tracks, seen: &seen, limit: 24)
                    if !tracks.isEmpty {
                        out.append((title: headerTitle, tracks: tracks, cards: []))
                    }
                }
                return
            }
            for (_, v) in dict {
                collectCarouselShelves(in: v, into: &out)
            }
        } else if let arr = obj as? [Any] {
            for elem in arr {
                collectCarouselShelves(in: elem, into: &out)
            }
        }
    }

    private static func collectTwoRowPlaylists(
        in obj: Any,
        into out: inout [(browseID: String, title: String)],
        seen: inout Set<String>,
        limit: Int
    ) {
        if out.count >= limit { return }
        if let dict = obj as? [String: Any] {
            if let row = dict["musicTwoRowItemRenderer"] as? [String: Any],
               let nav = row["navigationEndpoint"] as? [String: Any],
               let browse = nav["browseEndpoint"] as? [String: Any],
               let bid = browse["browseId"] as? String,
               bid.hasPrefix("VL"),
               seen.insert(bid).inserted {
                let titleRuns = (row["title"] as? [String: Any])?["runs"] as? [[String: Any]]
                let title = titleRuns?.compactMap { $0["text"] as? String }.joined() ?? ""
                if !title.isEmpty && title != "喜欢的音乐" && title != "Your Likes" {
                    out.append((browseID: bid, title: title))
                }
            }
            for (_, v) in dict {
                collectTwoRowPlaylists(in: v, into: &out, seen: &seen, limit: limit)
                if out.count >= limit { return }
            }
        } else if let arr = obj as? [Any] {
            for elem in arr {
                collectTwoRowPlaylists(in: elem, into: &out, seen: &seen, limit: limit)
                if out.count >= limit { return }
            }
        }
    }

    /// Fetches personalized YouTube Music Home (`FEmusic_home`) using signed-in `SAPISIDHASH` headers.
    private static func fetchPersonalizedMusicHome(limit: Int = 24) async -> (listenAgain: [Track], quickPicks: [Track], shelves: [NativeHomeShelf]) {
        guard let json = await browseYouTubeMusic(browseID: "FEmusic_home") else {
            return ([], [], [])
        }
        let parsed = parseMusicHomeShelves(from: json)
        if !parsed.listenAgain.isEmpty || !parsed.quickPicks.isEmpty {
            await AppLogger.shared.log(.account, "YouTube FEmusic_home shelves: listenAgain=\(parsed.listenAgain.count) quickPicks=\(parsed.quickPicks.count) shelves=\(parsed.shelves.count)")
            return parsed
        }
        var fallback: [Track] = []
        var seen = Set<String>()
        collectMusicHomeItems(in: json, into: &fallback, seen: &seen, limit: limit)
        await AppLogger.shared.log(.account, "YouTube FEmusic_home fallback flat: tracks=\(fallback.count)")
        return ([], fallback, [])
    }

    private static func collectMusicHomeItems(in obj: Any, into tracks: inout [Track], seen: inout Set<String>, limit: Int) {
        if tracks.count >= limit { return }
        if let dict = obj as? [String: Any] {
            if let item = dict["musicResponsiveListItemRenderer"] as? [String: Any] {
                if let vid = extractYouTubeMusicVideoID(from: item), seen.insert(vid).inserted {
                    let cols = item["flexColumns"] as? [[String: Any]] ?? []
                    let title = extractFlexColumnText(cols.first) ?? ""
                    let artist = cols.dropFirst().first.flatMap(extractFlexColumnText) ?? "YouTube Music"
                    let thumb = (((item["thumbnail"] as? [String: Any])?["musicThumbnailRenderer"] as? [String: Any])?["thumbnail"] as? [String: Any])?["thumbnails"] as? [[String: Any]]
                    let artStr = (thumb?.last?["url"] as? String) ?? "https://i.ytimg.com/vi/\(vid)/hqdefault.jpg"
                    if !title.isEmpty {
                        tracks.append(Track(
                            id: "yt:\(vid)",
                            title: title,
                            artist: artist,
                            album: "YouTube Music",
                            artworkURL: URL(string: artStr)
                        ))
                    }
                }
            } else if let twoRow = dict["musicTwoRowItemRenderer"] as? [String: Any] {
                let nav = twoRow["navigationEndpoint"] as? [String: Any]
                let vid = (nav?["watchEndpoint"] as? [String: Any])?["videoId"] as? String
                    ?? (((twoRow["thumbnailOverlay"] as? [String: Any])?["musicItemThumbnailOverlayRenderer"] as? [String: Any])?["content"] as? [String: Any])
                        .flatMap { ($0["musicPlayButtonRenderer"] as? [String: Any])?["playNavigationEndpoint"] as? [String: Any] }
                        .flatMap { ($0["watchEndpoint"] as? [String: Any])?["videoId"] as? String }
                if let vid, !vid.isEmpty, seen.insert(vid).inserted {
                    let titleRuns = (twoRow["title"] as? [String: Any])?["runs"] as? [[String: Any]] ?? []
                    let title = titleRuns.compactMap { $0["text"] as? String }.joined()
                    let subRuns = (twoRow["subtitle"] as? [String: Any])?["runs"] as? [[String: Any]] ?? []
                    let artist = subRuns.compactMap { $0["text"] as? String }.joined()
                    let thumb = (((twoRow["thumbnailRenderer"] as? [String: Any])?["musicThumbnailRenderer"] as? [String: Any])?["thumbnail"] as? [String: Any])?["thumbnails"] as? [[String: Any]]
                    let artStr = (thumb?.last?["url"] as? String) ?? "https://i.ytimg.com/vi/\(vid)/hqdefault.jpg"
                    if !title.isEmpty {
                        tracks.append(Track(
                            id: "yt:\(vid)",
                            title: title,
                            artist: artist.isEmpty ? "YouTube Music" : artist,
                            album: "YouTube Music",
                            artworkURL: URL(string: artStr)
                        ))
                    }
                }
            }
            for (_, v) in dict {
                collectMusicHomeItems(in: v, into: &tracks, seen: &seen, limit: limit)
                if tracks.count >= limit { return }
            }
        } else if let arr = obj as? [Any] {
            for elem in arr {
                collectMusicHomeItems(in: elem, into: &tracks, seen: &seen, limit: limit)
                if tracks.count >= limit { return }
            }
        }
    }

    private static func extractYouTubeMusicVideoID(from item: [String: Any]) -> String? {
        if let pd = item["playlistItemData"] as? [String: Any], let vid = pd["videoId"] as? String, !vid.isEmpty {
            return vid
        }
        if let overlay = item["overlay"] as? [String: Any],
           let thumbOverlay = overlay["musicItemThumbnailOverlayRenderer"] as? [String: Any],
           let content = thumbOverlay["content"] as? [String: Any],
           let playBtn = content["musicPlayButtonRenderer"] as? [String: Any],
           let nav = playBtn["playNavigationEndpoint"] as? [String: Any],
           let watch = nav["watchEndpoint"] as? [String: Any],
           let vid = watch["videoId"] as? String, !vid.isEmpty {
            return vid
        }
        return nil
    }

    private static func extractFlexColumnText(_ col: [String: Any]?) -> String? {
        guard let col,
              let renderer = col["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any],
              let textObj = renderer["text"] as? [String: Any],
              let runs = textObj["runs"] as? [[String: Any]] else { return nil }
        let joined = runs.compactMap { $0["text"] as? String }.joined()
        return joined.isEmpty ? nil : joined
    }

    static func fetchNativeHomeFeed(forceRefresh: Bool = false) async -> PlatformNativeHomeFeed {
        let isSignedIn = YouTubeAuthHelper.hasSAPISID()
        await AppLogger.shared.log(.home, "YouTube fetchNativeHomeFeed start (signedIn=\(isSignedIn), auth=\(YouTubeAuthHelper.cookieAuthSummary()), forceRefresh=\(forceRefresh))")

        let year = Calendar.current.component(.year, from: Date())
        // EgIIAw%3D%3D = "Uploaded this week", EgIIBA%3D%3D = "Uploaded this month".
        let filterParam = forceRefresh ? ["EgIIAw%3D%3D", "EgIIBA%3D%3D"].randomElement()! : "EgIIBA%3D%3D"
        let mvQuery = forceRefresh
            ? ["Official Music Video \(year) 热门 MV", "Trending Music Video \(year) Official", "新歌 Official MV \(year)"].randomElement()!
            : "Official Music Video \(year) 热门 MV"
        let cpopQuery = forceRefresh
            ? ["华语流行 新歌 \(year) Official MV", "华语金曲 \(year) Official Audio", "国语流行 热门 \(year) MV"].randomElement()!
            : "华语流行 新歌 \(year) Official MV"
        let globalQuery = forceRefresh
            ? ["Billboard Hot \(year) Official Audio", "Pop Hits \(year) Official Audio", "Top Global Songs \(year) Official"].randomElement()!
            : "Billboard Hot \(year) Official Audio"
        let jkQuery = forceRefresh
            ? ["J-POP K-POP \(year) Official MV", "K-POP Trending \(year) MV", "J-POP Anime \(year) Official MV"].randomElement()!
            : "J-POP K-POP \(year) Official MV"
        async let personalTask = isSignedIn ? fetchPersonalizedMusicHome(limit: 24) : (listenAgain: [], quickPicks: [], shelves: [])
        async let mvTask = fetchMusicSearchTracks(query: mvQuery, limit: 20, params: filterParam)
        async let cpopTask = fetchMusicSearchTracks(query: cpopQuery, limit: 18, params: filterParam)
        async let globalTask = fetchMusicSearchTracks(query: globalQuery, limit: 18, params: filterParam)
        async let jkTask = fetchMusicSearchTracks(query: jkQuery, limit: 18, params: filterParam)

        let personal = await personalTask
        let personalTracks = personal.quickPicks.isEmpty ? personal.listenAgain : personal.quickPicks
        var (mv, cpop, global, jk) = await (mvTask, cpopTask, globalTask, jkTask)
        // Run fallback queries concurrently instead of sequentially (saves up to 8-10s on cold loads).
        if mv.isEmpty || cpop.isEmpty || global.isEmpty || jk.isEmpty {
            async let mvFB: [Track] = mv.isEmpty ? fetchMusicSearchTracks(query: "Official Music Video 热门 MV", limit: 20) : mv
            async let cpopFB: [Track] = cpop.isEmpty ? fetchMusicSearchTracks(query: "华语流行 官方MV Official Audio", limit: 18) : cpop
            async let globalFB: [Track] = global.isEmpty ? fetchMusicSearchTracks(query: "Billboard Hot Official Audio", limit: 18) : global
            async let jkFB: [Track] = jk.isEmpty ? fetchMusicSearchTracks(query: "J-POP K-POP Official MV", limit: 18) : jk
            (mv, cpop, global, jk) = await (mvFB, cpopFB, globalFB, jkFB)
        }
        let entries: [(id: String, title: String, subtitle: String, tracks: [Track])] = [
            ("yt:mv", "热门官方 MV", "全球热播音乐视频", mv),
            ("yt:cpop", "华语流行精选", "华语歌手官方音源", cpop),
            ("yt:global", "欧美热歌精选", "Billboard 潮流热单", global),
            ("yt:jk", "日韩潮流", "J-POP 与 K-POP 新曲", jk)
        ]

        var cards: [NativeHomePlaylistCard] = entries.compactMap { entry in
            guard !entry.tracks.isEmpty else { return nil }
            return NativeHomePlaylistCard(
                id: entry.id,
                title: entry.title,
                subtitle: entry.subtitle,
                artworkURL: entry.tracks.first?.artworkURL,
                tracks: entry.tracks
            )
        }

        if !personal.listenAgain.isEmpty {
            let laCard = NativeHomePlaylistCard(
                id: "yt:account:listen_again",
                title: "再次聆听",
                subtitle: "YouTube Music 账号常听",
                artworkURL: personal.listenAgain.first?.artworkURL,
                tracks: personal.listenAgain
            )
            cards.insert(laCard, at: 0)
        } else if !personalTracks.isEmpty {
            let personalCard = NativeHomePlaylistCard(
                id: "yt:account:home",
                title: "为你推荐 · YouTube 账号",
                subtitle: "基于登录账号的专属推荐",
                artworkURL: personalTracks.first?.artworkURL,
                tracks: personalTracks
            )
            cards.insert(personalCard, at: 0)
        }

        let primary = !personalTracks.isEmpty ? personalTracks : (mv.isEmpty ? cpop : mv)
        let secondary = !personal.listenAgain.isEmpty ? personal.listenAgain : (global.isEmpty ? cpop : global)

        var artists: [String] = []
        var seen = Set<String>()
        for t in primary + cpop + global {
            let p = ArtistNormalizer.primaryArtist(from: t.displayArtist)
            if !p.isEmpty, p != "未知艺人", p != "YouTube", seen.insert(p).inserted {
                artists.append(p)
                if artists.count >= 12 { break }
            }
        }

        var shelves: [NativeHomeShelf] = []
        shelves.append(contentsOf: personal.shelves)
        if !cards.isEmpty {
            shelves.append(NativeHomeShelf(id: "yt:curated", title: personalTracks.isEmpty ? "YouTube 音乐精选" : "YouTube 账号与音乐精选", cards: cards))
        }
        await AppLogger.shared.log(.home, "YouTube fetchNativeHomeFeed done: personal=\(personalTracks.count) cards=\(cards.count) daily=\(primary.count)")

        return PlatformNativeHomeFeed(
            shortcuts: Array(cards.prefix(4)),
            shelves: shelves,
            dailyTracks: Array(primary.prefix(24)),
            secondaryTracks: Array(secondary.prefix(20)),
            topArtists: artists
        )
    }

    private static func collectPlaylistVideos(in node: Any, into tracks: inout [Track]) {
        guard tracks.count < 100 else { return }
        if let dict = node as? [String: Any] {
            if let renderer = dict["playlistVideoRenderer"] as? [String: Any],
               let vid = renderer["videoId"] as? String, !vid.isEmpty {
                let titleRuns = (renderer["title"] as? [String: Any])?["runs"] as? [[String: Any]]
                let title = titleRuns?.compactMap { $0["text"] as? String }.joined() ?? "未知曲目"
                let artistRuns = (renderer["shortBylineText"] as? [String: Any])?["runs"] as? [[String: Any]]
                let artist = artistRuns?.compactMap { $0["text"] as? String }.joined() ?? "YouTube"
                let lenSec = (renderer["lengthSeconds"] as? String).flatMap(Double.init)
                let thumb = URL(string: "https://i.ytimg.com/vi/\(vid)/hqdefault.jpg")
                tracks.append(Track(
                    id: "yt:\(vid)",
                    title: title,
                    artist: artist,
                    album: "YouTube Music",
                    duration: lenSec,
                    artworkURL: thumb,
                    youtubeVideoID: vid
                ))
                return
            }
            for value in dict.values {
                collectPlaylistVideos(in: value, into: &tracks)
            }
        } else if let arr = node as? [Any] {
            for item in arr {
                collectPlaylistVideos(in: item, into: &tracks)
            }
        }
    }

    private static func collectSearchVideos(in node: Any, into tracks: inout [Track], limit: Int) {
        guard tracks.count < limit else { return }
        if let dict = node as? [String: Any] {
            if let renderer = dict["videoRenderer"] as? [String: Any],
               let vid = renderer["videoId"] as? String, !vid.isEmpty {
                let titleRuns = (renderer["title"] as? [String: Any])?["runs"] as? [[String: Any]]
                let title = titleRuns?.compactMap { $0["text"] as? String }.joined() ?? ""
                let ownerRuns = (renderer["ownerText"] as? [String: Any])?["runs"] as? [[String: Any]]
                let artist = ownerRuns?.compactMap { $0["text"] as? String }.joined() ?? "YouTube"
                if !title.isEmpty {
                    let thumb = URL(string: "https://i.ytimg.com/vi/\(vid)/hqdefault.jpg")
                    tracks.append(Track(
                        id: "yt:\(vid)",
                        title: title,
                        artist: artist,
                        album: "YouTube",
                        duration: nil,
                        artworkURL: thumb,
                        youtubeVideoID: vid
                    ))
                }
                return
            }
            for value in dict.values {
                collectSearchVideos(in: value, into: &tracks, limit: limit)
            }
        } else if let arr = node as? [Any] {
            for item in arr {
                collectSearchVideos(in: item, into: &tracks, limit: limit)
            }
        }
    }
}

private struct NEUserPlaylistResp: Decodable {
    var playlist: [NEUserPlaylistItem]?
}

private struct NEUserPlaylistItem: Decodable {
    var id: Int?
    var name: String?
    var trackCount: Int?
    var coverImgUrl: String?
    var creator: NECreator?
}

private struct NECreator: Decodable {
    var nickname: String?
}

private struct NEPlaylistDetailResp: Decodable {
    var playlist: NEPlaylistObject?
    var result: NEPlaylistObject?
}

private struct NEPlaylistObject: Decodable {
    var name: String?
    var trackCount: Int?
    var tracks: [NETrackItem]?
    var trackIds: [NETrackIDItem]?
}

private struct NETrackIDItem: Decodable {
    var id: Int?
}

private struct NESongDetailResp: Decodable {
    var songs: [NETrackItem]?
}

private struct NETrackItem: Decodable {
    var id: Int?
    var name: String?
    var ar: [NEArtist]?
    var artists: [NEArtist]?
    var al: NEAlbum?
    var album: NEAlbum?
    var dt: Double?
    var duration: Double?
}

private struct NEArtist: Decodable {
    var name: String?
}

private struct NEAlbum: Decodable {
    var name: String?
    var picUrl: String?
}

// MARK: - Spotube-style M3U8 Playlist Codec

enum M3U8PlaylistCodec {
    static func export(playlist: LocalPlaylist) -> String {
        var lines = ["#EXTM3U", "#PLAYLIST:\(playlist.name)"]
        for track in playlist.tracks {
            let sec = Int(track.duration ?? -1)
            lines.append("#EXTINF:\(sec),\(track.displayArtist) - \(track.displayTitle)")
            lines.append("glassmusic://track/\(track.id)")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static func parse(_ content: String, fallbackName: String = "导入的 M3U8 歌单") -> (name: String, tracks: [Track]) {
        var name = fallbackName
        var tracks: [Track] = []
        let lines = content.components(separatedBy: .newlines)
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#PLAYLIST:") {
                let n = String(line.dropFirst("#PLAYLIST:".count)).trimmingCharacters(in: .whitespaces)
                if !n.isEmpty { name = n }
            } else if line.hasPrefix("#EXTINF:") {
                let payload = String(line.dropFirst("#EXTINF:".count))
                let parts = payload.split(separator: ",", maxSplits: 1)
                let dur = parts.first.flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }
                let label = parts.count > 1 ? String(parts[1]).trimmingCharacters(in: .whitespaces) : ""
                guard !label.isEmpty else { continue }
                let pair = label.components(separatedBy: " - ")
                let artist = pair.count >= 2 ? pair[0].trimmingCharacters(in: .whitespaces) : "未知艺人"
                let title = pair.count >= 2 ? pair.dropFirst().joined(separator: " - ").trimmingCharacters(in: .whitespaces) : label
                tracks.append(Track(
                    id: "m3u8:\(title.lowercased()):\(artist.lowercased())",
                    title: title,
                    artist: artist,
                    album: name,
                    duration: (dur ?? -1) > 0 ? dur : nil
                ))
            }
        }
        return (name, tracks)
    }
}

// MARK: - Central Plugin Manager

@MainActor
final class PluginManager: ObservableObject {
    static let builtInPlugins: [MusicPluginInfo] = [
        MusicPluginInfo(
            id: "apple-music-meta",
            name: "Apple Music 曲库与榜单",
            subtitle: "1200×1200 高清封面、全球/国区排行榜、专辑与艺人检索（免登录）",
            version: "1.2.0",
            systemIcon: "apple.logo",
            capabilities: [.metadata]
        ),
        MusicPluginInfo(
            id: "netease-sync",
            name: "网易云音乐同步插件",
            subtitle: "绑定 UID 或 Cookie 一键同步个人歌单、红心歌曲与双语歌词",
            version: "1.1.0",
            systemIcon: "cloud.fill",
            capabilities: [.playlistSync, .audioSource, .lyrics]
        ),
        MusicPluginInfo(
            id: "qqmusic-sync",
            name: "QQ 音乐同步插件",
            subtitle: "支持网页登录同步个人歌单、粘贴链接/短链导入与热歌榜发现",
            version: "1.2.0",
            systemIcon: "music.quarternote.3",
            capabilities: [.metadata, .playlistSync]
        ),
        MusicPluginInfo(
            id: "qishui-sync",
            name: "汽水音乐同步插件",
            subtitle: "支持汽水/抖音分享歌单链接解析导入与热门音乐频道",
            version: "1.0.0",
            systemIcon: "bubbles.and.sparkles.fill",
            capabilities: [.metadata, .playlistSync]
        ),
        MusicPluginInfo(
            id: "spotify-sync",
            name: "Spotify 账号与歌单插件",
            subtitle: "支持 App 内网页一键登录同步个人歌单，或免登录导入公开歌单",
            version: "1.2.0",
            systemIcon: "dot.radiowaves.left.and.right",
            capabilities: [.metadata, .playlistSync]
        ),
        MusicPluginInfo(
            id: "youtube-sync",
            name: "YouTube / YTM 歌单插件",
            subtitle: "粘贴 YouTube / YouTube Music 播放列表链接一键同步，并聚合热门音乐",
            version: "1.1.0",
            systemIcon: "play.rectangle.fill",
            capabilities: [.metadata, .playlistSync, .audioSource]
        ),
    ]

    @Published var appleMusicCountry: String {
        didSet { UserDefaults.standard.set(appleMusicCountry, forKey: "GlassMusic.plugin.apple.country") }
    }
    @Published var neteaseUID: String {
        didSet { UserDefaults.standard.set(neteaseUID, forKey: "GlassMusic.plugin.netease.uid") }
    }
    @Published var neteaseCookie: String {
        didSet {
            let key = "GlassMusic.plugin.netease.cookie"
            let trimmed = neteaseCookie.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                KeychainStore.delete(forKey: key)
            } else {
                KeychainStore.save(trimmed, forKey: key)
            }
            UserDefaults.standard.removeObject(forKey: key)
        }
    }
    @Published var neteaseAccountName: String {
        didSet { UserDefaults.standard.set(neteaseAccountName, forKey: "GlassMusic.plugin.netease.name") }
    }
    @Published var qqCookie: String {
        didSet {
            let key = "GlassMusic.plugin.qq.cookie"
            let trimmed = qqCookie.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                KeychainStore.delete(forKey: key)
            } else {
                KeychainStore.save(trimmed, forKey: key)
            }
            UserDefaults.standard.removeObject(forKey: key)
        }
    }
    @Published var spotifyClientID: String {
        didSet { UserDefaults.standard.set(spotifyClientID, forKey: SpotifyConfig.clientIDStorageKey) }
    }

    @Published private(set) var isSyncing = false
    @Published var syncStatusMessage: String?

    init() {
        self.appleMusicCountry = UserDefaults.standard.string(forKey: "GlassMusic.plugin.apple.country") ?? "cn"
        self.neteaseUID = UserDefaults.standard.string(forKey: "GlassMusic.plugin.netease.uid") ?? ""
        self.neteaseCookie = KeychainStore.readOrMigrate(
            keychainKey: "GlassMusic.plugin.netease.cookie",
            legacyDefaultsKey: "GlassMusic.plugin.netease.cookie"
        ) ?? ""
        self.neteaseAccountName = UserDefaults.standard.string(forKey: "GlassMusic.plugin.netease.name") ?? ""
        self.qqCookie = KeychainStore.readOrMigrate(
            keychainKey: "GlassMusic.plugin.qq.cookie",
            legacyDefaultsKey: "GlassMusic.plugin.qq.cookie"
        ) ?? ""
        self.spotifyClientID = UserDefaults.standard.string(forKey: SpotifyConfig.clientIDStorageKey) ?? ""
    }

    /// Syncs all playlists for the bound NetEase UID into LibraryStore.
    func syncNetEaseAccount(into library: LibraryStore) async {
        guard let uid = NetEaseSyncPlugin.extractUserID(from: neteaseUID) else {
            syncStatusMessage = "请输入有效的网易云用户 UID 或个人主页链接"
            return
        }
        isSyncing = true
        syncStatusMessage = "正在拉取网易云歌单列表…"
        defer { isSyncing = false }

        let summaries = await NetEaseSyncPlugin.fetchUserPlaylists(uid: uid, cookie: neteaseCookie)
        guard !summaries.isEmpty else {
            syncStatusMessage = "未找到公开歌单，请检查 UID 或补充 Cookie 后重试。"
            return
        }
        if let creator = summaries.first?.creatorName, !creator.isEmpty {
            neteaseAccountName = creator
        }
        var syncedCount = 0
        var totalTracks = 0
        for summary in summaries.prefix(12) {
            if let detail = await NetEaseSyncPlugin.fetchPlaylistTracks(playlistID: summary.id, cookie: neteaseCookie),
               !detail.tracks.isEmpty {
                library.upsertSyncedPlaylist(
                    id: "plugin:netease:\(summary.id)",
                    name: detail.name,
                    tracks: detail.tracks
                )
                syncedCount += 1
                totalTracks += detail.tracks.count
            }
        }
        syncStatusMessage = syncedCount > 0
            ? "已同步 \(syncedCount) 个网易云歌单（共 \(totalTracks) 首歌）"
            : "获取到歌单列表但曲目为空，可能需要补充 Cookie。"
    }

    /// Syncs a single NetEase playlist link/ID into LibraryStore.
    func syncSingleNetEasePlaylist(_ input: String, into library: LibraryStore) async {
        guard let pid = NetEaseSyncPlugin.extractPlaylistID(from: input) else {
            syncStatusMessage = "无法识别网易云歌单链接或 ID"
            return
        }
        isSyncing = true
        syncStatusMessage = "正在同步网易云歌单…"
        defer { isSyncing = false }

        if let detail = await NetEaseSyncPlugin.fetchPlaylistTracks(playlistID: pid, cookie: neteaseCookie),
           !detail.tracks.isEmpty {
            library.upsertSyncedPlaylist(
                id: "plugin:netease:\(pid)",
                name: detail.name,
                tracks: detail.tracks
            )
            syncStatusMessage = "已同步「\(detail.name)」（\(detail.tracks.count) 首）"
        } else {
            syncStatusMessage = "同步失败：该歌单可能为私密歌单或网络受限。"
        }
    }

    /// Syncs a public Spotify playlist link and backfills crisp 1200x1200 covers for top tracks.
    func syncPublicSpotifyPlaylist(_ input: String, into library: LibraryStore) async {
        guard let pid = PublicMetadataService.extractSpotifyPlaylistID(from: input) else {
            syncStatusMessage = "无法识别 Spotify 歌单链接或 ID"
            return
        }
        isSyncing = true
        syncStatusMessage = "正在同步 Spotify 歌单并补全高清封面…"
        defer { isSyncing = false }

        guard var imported = await PublicMetadataService.fetchPublicSpotifyPlaylist(id: pid) else {
            syncStatusMessage = "未读取到 Spotify 歌单，请确认歌单为公开状态且网络可访问 Spotify。"
            return
        }
        // Backfill crisp 1200x1200 artwork for the first 12 tracks so the playlist looks sharp immediately
        for idx in 0..<min(imported.tracks.count, 12) {
            if imported.tracks[idx].artworkURL == nil,
               let art = await ArtworkImageCache.shared.backfillArtworkURL(
                   title: imported.tracks[idx].title,
                   artist: imported.tracks[idx].artist
               ) {
                imported.tracks[idx].artworkURL = art
            }
        }
        library.upsertSyncedPlaylist(
            id: "plugin:spotify:\(pid)",
            name: imported.name,
            tracks: imported.tracks
        )
        syncStatusMessage = "已同步「\(imported.name)」（\(imported.tracks.count) 首）"
    }

    /// Syncs a QQ Music playlist link/ID (including c6.y.qq.com short links) into LibraryStore.
    func syncQQMusicPlaylist(_ input: String, into library: LibraryStore) async {
        isSyncing = true
        syncStatusMessage = "正在解析 QQ 音乐歌单…"
        defer { isSyncing = false }

        let resolved = await QQMusicSyncPlugin.resolveShortLink(input)
        guard let pid = QQMusicSyncPlugin.extractPlaylistID(from: resolved) else {
            syncStatusMessage = "无法识别 QQ 音乐歌单链接或 ID"
            return
        }
        let effectiveCookie = qqCookie.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? (KeychainStore.read(forKey: LoginPlatform.qqMusic.keychainKey) ?? "")
            : qqCookie

        if let detail = await QQMusicSyncPlugin.fetchPlaylistTracks(playlistID: pid, cookie: effectiveCookie),
           !detail.tracks.isEmpty {
            library.upsertSyncedPlaylist(
                id: "plugin:qq:\(pid)",
                name: detail.name,
                tracks: detail.tracks
            )
            syncStatusMessage = "已同步 QQ 音乐「\(detail.name)」（\(detail.tracks.count) 首）"
        } else {
            syncStatusMessage = "同步失败：请确认 QQ 音乐歌单为公开状态或先登录 QQ 音乐账号。"
        }
    }

    /// Syncs a Qishui Music / Douyin Music shared playlist link into LibraryStore.
    func syncQishuiPlaylist(_ input: String, into library: LibraryStore) async {
        isSyncing = true
        syncStatusMessage = "正在解析汽水音乐歌单并补全封面…"
        defer { isSyncing = false }

        guard var detail = await QishuiSyncPlugin.fetchPlaylistFromShareInput(input), !detail.tracks.isEmpty else {
            syncStatusMessage = "未解析到汽水音乐曲目，请确认粘贴的是汽水音乐公开歌单分享链接。"
            return
        }
        for idx in 0..<min(detail.tracks.count, 10) {
            if detail.tracks[idx].artworkURL == nil,
               let art = await ArtworkImageCache.shared.backfillArtworkURL(
                   title: detail.tracks[idx].title,
                   artist: detail.tracks[idx].artist
               ) {
                detail.tracks[idx].artworkURL = art
            }
        }
        library.upsertSyncedPlaylist(
            id: "plugin:qishui:\(detail.id)",
            name: detail.name,
            tracks: detail.tracks
        )
        syncStatusMessage = "已同步汽水音乐「\(detail.name)」（\(detail.tracks.count) 首）"
    }

    /// Syncs a YouTube / YouTube Music playlist link/ID into LibraryStore.
    func syncYouTubePlaylist(_ input: String, into library: LibraryStore) async {
        guard let pid = YouTubeSyncPlugin.extractPlaylistID(from: input) else {
            syncStatusMessage = "无法识别 YouTube 歌单链接或 list= ID"
            return
        }
        isSyncing = true
        syncStatusMessage = "正在同步 YouTube 歌单…"
        defer { isSyncing = false }

        if let detail = await YouTubeSyncPlugin.fetchPlaylistTracks(playlistID: pid),
           !detail.tracks.isEmpty {
            library.upsertSyncedPlaylist(
                id: "plugin:youtube:\(pid)",
                name: detail.name,
                tracks: detail.tracks
            )
            syncStatusMessage = "已同步 YouTube「\(detail.name)」（\(detail.tracks.count) 首）"
        } else {
            syncStatusMessage = "同步失败：请检查网络/代理或确认播放列表为公开状态。"
        }
    }
}
