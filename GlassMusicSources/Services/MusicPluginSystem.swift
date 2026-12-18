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

    static func fetchPlaylistTracks(playlistID: String, cookie: String = "") async -> (name: String, tracks: [Track])? {
        let endpoints = [
            "https://music.163.com/api/v6/playlist/detail?id=\(playlistID)&n=200",
            "https://music.163.com/api/playlist/detail?id=\(playlistID)",
        ]
        for endpoint in endpoints {
            guard let url = URL(string: endpoint) else { continue }
            var req = AudioService.request(url: url, timeout: 14)
            req.setValue("https://music.163.com", forHTTPHeaderField: "Referer")
            if !cookie.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                req.setValue(cookie.trimmingCharacters(in: .whitespacesAndNewlines), forHTTPHeaderField: "Cookie")
            }
            do {
                let (data, _) = try await URLSession.shared.data(for: req)
                let decoded = try JSONDecoder().decode(NEPlaylistDetailResp.self, from: data)
                let playlistObj = decoded.playlist ?? decoded.result
                guard let playlistObj else { continue }
                let rawTracks = playlistObj.tracks ?? []
                guard !rawTracks.isEmpty else { continue }
                let tracks: [Track] = rawTracks.compactMap { item in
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
                let name = playlistObj.name ?? "网易云歌单"
                await AppLogger.shared.log(.metadata, "NetEase plugin synced '\(name)' (\(tracks.count) tracks)")
                return (name, tracks)
            } catch {
                continue
            }
        }
        return nil
    }
    /// Fetches NetEase Hot Songs chart (playlist 3778678) for multi-platform Home discovery.
    static func fetchHotChartTracks(limit: Int = 20) async -> [Track] {
        guard let detail = await fetchPlaylistTracks(playlistID: "3778678") else { return [] }
        return Array(detail.tracks.prefix(limit))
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
            let name = (first["dissname"] as? String) ?? "QQ 音乐歌单"
            let songlist = (first["songlist"] as? [[String: Any]]) ?? []
            let tracks: [Track] = songlist.compactMap { item in
                guard let title = item["songname"] as? String, !title.isEmpty else { return nil }
                let singers = (item["singer"] as? [[String: Any]])?.compactMap { $0["name"] as? String }.joined(separator: " / ") ?? "未知艺人"
                let album = (item["albumname"] as? String) ?? ""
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

    /// Fetches QQ Music Hot Songs Top List (topId = 26) for multi-platform Home discovery.
    static func fetchHotChartTracks(limit: Int = 20) async -> [Track] {
        guard let url = URL(string: "https://u.y.qq.com/cgi-bin/musicu.fcg") else { return [] }
        var req = AudioService.request(url: url, timeout: 10)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
        let payload: [String: Any] = [
            "detail": [
                "module": "musicToplist.ToplistInfoServer",
                "method": "GetDetail",
                "param": ["topId": 26, "offset": 0, "num": limit]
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
        guard let url = URL(string: "https://www.youtube.com/youtubei/v1/search?key=\(innerTubeKey)") else { return [] }
        var req = AudioService.request(url: url, timeout: 8)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "context": ["client": ["clientName": "WEB", "clientVersion": "2.20240111.09.00", "hl": "zh-CN"]],
            "query": "官方MV 热门歌曲 Official Audio"
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        var tracks: [Track] = []
        collectSearchVideos(in: json, into: &tracks, limit: limit)
        return tracks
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
    var tracks: [NETrackItem]?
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
            name: "QQ 音乐歌单与榜单插件",
            subtitle: "粘贴 QQ 音乐歌单链接/ID 一键同步个人歌单，主页畅听 QQ 热歌榜",
            version: "1.0.0",
            systemIcon: "music.quarternote.3",
            capabilities: [.metadata, .playlistSync]
        ),
        MusicPluginInfo(
            id: "spotify-sync",
            name: "Spotify 账号与歌单插件",
            subtitle: "支持 App 内直填 Client ID OAuth 登录，或免登录链接同步公开歌单",
            version: "1.1.0",
            systemIcon: "dot.radiowaves.left.and.right",
            capabilities: [.metadata, .playlistSync]
        ),
        MusicPluginInfo(
            id: "youtube-sync",
            name: "YouTube / YTM 歌单插件",
            subtitle: "粘贴 YouTube / YouTube Music 播放列表链接一键同步，并聚合热门音乐",
            version: "1.0.0",
            systemIcon: "play.rectangle.fill",
            capabilities: [.metadata, .playlistSync, .audioSource]
        ),
        MusicPluginInfo(
            id: "custom-audio-plugin",
            name: "自建解析器 & M3U8 插件",
            subtitle: "接入自定义高码率音频后端，支持 Spotube 标准 M3U8 歌单导入导出",
            version: "1.0.0",
            systemIcon: "puzzlepiece.extension.fill",
            capabilities: [.audioSource, .playlistSync]
        ),
    ]

    @Published var appleMusicCountry: String {
        didSet { UserDefaults.standard.set(appleMusicCountry, forKey: "GlassMusic.plugin.apple.country") }
    }
    @Published var neteaseUID: String {
        didSet { UserDefaults.standard.set(neteaseUID, forKey: "GlassMusic.plugin.netease.uid") }
    }
    @Published var neteaseCookie: String {
        didSet { UserDefaults.standard.set(neteaseCookie, forKey: "GlassMusic.plugin.netease.cookie") }
    }
    @Published var neteaseAccountName: String {
        didSet { UserDefaults.standard.set(neteaseAccountName, forKey: "GlassMusic.plugin.netease.name") }
    }
    @Published var qqCookie: String {
        didSet { UserDefaults.standard.set(qqCookie, forKey: "GlassMusic.plugin.qq.cookie") }
    }
    @Published var spotifyClientID: String {
        didSet { UserDefaults.standard.set(spotifyClientID, forKey: SpotifyConfig.clientIDStorageKey) }
    }

    @Published private(set) var isSyncing = false
    @Published var syncStatusMessage: String?

    init() {
        self.appleMusicCountry = UserDefaults.standard.string(forKey: "GlassMusic.plugin.apple.country") ?? "cn"
        self.neteaseUID = UserDefaults.standard.string(forKey: "GlassMusic.plugin.netease.uid") ?? ""
        self.neteaseCookie = UserDefaults.standard.string(forKey: "GlassMusic.plugin.netease.cookie") ?? ""
        self.neteaseAccountName = UserDefaults.standard.string(forKey: "GlassMusic.plugin.netease.name") ?? ""
        self.qqCookie = UserDefaults.standard.string(forKey: "GlassMusic.plugin.qq.cookie") ?? ""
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

    /// Syncs a QQ Music playlist link/ID into LibraryStore.
    func syncQQMusicPlaylist(_ input: String, into library: LibraryStore) async {
        guard let pid = QQMusicSyncPlugin.extractPlaylistID(from: input) else {
            syncStatusMessage = "无法识别 QQ 音乐歌单链接或 ID"
            return
        }
        isSyncing = true
        syncStatusMessage = "正在同步 QQ 音乐歌单…"
        defer { isSyncing = false }

        if let detail = await QQMusicSyncPlugin.fetchPlaylistTracks(playlistID: pid, cookie: qqCookie),
           !detail.tracks.isEmpty {
            library.upsertSyncedPlaylist(
                id: "plugin:qq:\(pid)",
                name: detail.name,
                tracks: detail.tracks
            )
            syncStatusMessage = "已同步 QQ 音乐「\(detail.name)」（\(detail.tracks.count) 首）"
        } else {
            syncStatusMessage = "同步失败：请确认 QQ 音乐歌单为公开状态或补充 Cookie。"
        }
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
