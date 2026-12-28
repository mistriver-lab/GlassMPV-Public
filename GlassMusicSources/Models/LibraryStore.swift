import Foundation

// MARK: - Local library (Apple Music 资料库：喜欢、歌单、最近播放、黑名单)
//
// One store, JSON in Documents (no SwiftData, no new deps). Everything
// here works with NO Spotify login — likes / playlists / recents /
// blacklist are local-first by design (Spotube's model: the library is
// yours even when the metadata source is not signed in).

enum PlaylistPlatform: String, CaseIterable, Identifiable, Sendable {
    case all = "全部"
    case netease = "网易云"
    case qqMusic = "QQ音乐"
    case qishui = "汽水音乐"
    case spotify = "Spotify"
    case bilibili = "Bilibili"
    case youtube = "YouTube"
    case local = "本地"

    var id: String { rawValue }

    var systemIcon: String {
        switch self {
        case .all: return "square.grid.2x2"
        case .netease: return "cloud.fill"
        case .qqMusic: return "music.quarternote.3"
        case .qishui: return "bubbles.and.sparkles.fill"
        case .spotify: return "dot.radiowaves.left.and.right"
        case .bilibili: return "play.tv.fill"
        case .youtube: return "play.rectangle.fill"
        case .local: return "music.note.list"
        }
    }
}

struct LocalPlaylist: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var name: String
    var tracks: [Track]
    var createdAt: Date
    var remoteSourceRaw: String?
    var remoteID: String?
    var lastSyncedAt: Date?
    var artworkURL: URL?

    var platform: PlaylistPlatform {
        if id.hasPrefix("plugin:netease:") || remoteSourceRaw == "netease" { return .netease }
        if id.hasPrefix("plugin:qq:") || remoteSourceRaw == "qq" { return .qqMusic }
        if id.hasPrefix("plugin:qishui:") || remoteSourceRaw == "qishui" { return .qishui }
        if id.hasPrefix("plugin:spotify:") || remoteSourceRaw == "spotify" { return .spotify }
        if id.hasPrefix("plugin:bilibili:") || remoteSourceRaw == "bilibili" { return .bilibili }
        if id.hasPrefix("plugin:youtube:") || remoteSourceRaw == "youtube" { return .youtube }
        return .local
    }

    var effectiveArtworkURL: URL? {
        artworkURL ?? tracks.first?.artworkURL
    }

    init(
        id: String = UUID().uuidString,
        name: String,
        tracks: [Track] = [],
        createdAt: Date = Date(),
        remoteSourceRaw: String? = nil,
        remoteID: String? = nil,
        lastSyncedAt: Date? = nil,
        artworkURL: URL? = nil
    ) {
        self.id = id
        self.name = name
        self.tracks = tracks
        self.createdAt = createdAt
        self.remoteSourceRaw = remoteSourceRaw
        self.remoteID = remoteID
        self.lastSyncedAt = lastSyncedAt
        self.artworkURL = artworkURL
    }
}

@MainActor
final class LibraryStore: ObservableObject {
    @Published private(set) var likedTracks: [Track] = []
    @Published private(set) var playlists: [LocalPlaylist] = []
    @Published private(set) var recentTracks: [Track] = []
    @Published private(set) var blacklistedTrackIDs: [String] = []
    @Published private(set) var blacklistedArtists: [String] = []

    private struct SavedData: Codable, Sendable {
        var likedTracks: [Track] = []
        var playlists: [LocalPlaylist] = []
        var recentTracks: [Track] = []
        var blacklistedTrackIDs: [String] = []
        var blacklistedArtists: [String] = []
    }

    private var fileURL: URL? {
        guard let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return nil }
        return dir.appendingPathComponent("glassmusic-library.json")
    }

    init() {
        load()
    }

    // MARK: - Persistence

    private func load() {
        guard let url = fileURL,
              let data = try? Data(contentsOf: url),
              let saved = try? JSONDecoder().decode(SavedData.self, from: data) else { return }
        likedTracks = saved.likedTracks
        playlists = saved.playlists
        recentTracks = saved.recentTracks
        blacklistedTrackIDs = saved.blacklistedTrackIDs
        blacklistedArtists = saved.blacklistedArtists
    }

    private let persistenceQueue = DispatchQueue(label: "com.glassmusic.library-store.io", qos: .utility)

    private func save() {
        guard let url = fileURL else { return }
        let saved = SavedData(
            likedTracks: likedTracks,
            playlists: playlists,
            recentTracks: recentTracks,
            blacklistedTrackIDs: blacklistedTrackIDs,
            blacklistedArtists: blacklistedArtists
        )
        persistenceQueue.async {
            if let data = try? JSONEncoder().encode(saved) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    // MARK: - Likes

    func isLiked(_ track: Track) -> Bool {
        likedTracks.contains { $0.id == track.id }
    }

    /// 新增/取消红心时的外部回调（用于把本地点赞双向推送回 Spotify）。
    var onLikeAdded: ((Track) -> Void)?
    var onLikeRemoved: ((Track) -> Void)?

    func toggleLike(_ track: Track) {
        var added = false
        if let index = likedTracks.firstIndex(where: { $0.id == track.id }) {
            likedTracks.remove(at: index)
        } else {
            likedTracks.append(track)
            added = true
        }
        save()
        if added {
            onLikeAdded?(track)
        } else {
            onLikeRemoved?(track)
        }
    }

    /// 把远端（Spotify / 网易云 / QQ音乐 / 汽水等）已点赞歌曲幂等并入本地红心，
    /// 同时按 ID 与标准化「歌名+歌手」跨平台去重，返回新增数量。
    @discardableResult
    func mergeLikedFromRemote(_ tracks: [Track]) -> Int {
        var ids = Set(likedTracks.map(\.id))
        var signatures = Set(likedTracks.map { Self.likeMatchSignature(for: $0) })
        var added = 0
        for t in tracks {
            let sig = Self.likeMatchSignature(for: t)
            guard !ids.contains(t.id), !signatures.contains(sig) else { continue }
            ids.insert(t.id)
            signatures.insert(sig)
            likedTracks.append(t)
            added += 1
        }
        if added > 0 { save() }
        return added
    }

    private static func likeMatchSignature(for track: Track) -> String {
        let normalize: (String) -> String = { raw in
            raw.lowercased()
                .replacingOccurrences(of: #"\s*\([^)]*\)"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"\s*（[^）]*）"#, with: "", options: .regularExpression)
                .components(separatedBy: CharacterSet.alphanumerics.inverted)
                .joined()
        }
        let title = normalize(track.title)
        guard !title.isEmpty else { return "id::\(track.id)" }
        let primaryArtist = track.artist
            .components(separatedBy: CharacterSet(charactersIn: "/,&、"))
            .first
            .map(normalize) ?? normalize(track.artist)
        return "\(title)||\(primaryArtist)"
    }

    // MARK: - Local playlists

    func createPlaylist(name: String) -> LocalPlaylist {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let playlist = LocalPlaylist(name: trimmed.isEmpty ? "新建歌单" : trimmed)
        playlists.append(playlist)
        save()
        return playlist
    }

    @discardableResult
    func importPlaylist(name: String, tracks: [Track]) -> LocalPlaylist {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let playlist = LocalPlaylist(name: trimmed.isEmpty ? "导入歌单" : trimmed, tracks: tracks)
        playlists.insert(playlist, at: 0)
        save()
        return playlist
    }

    /// Upserts a playlist synced from a plugin (e.g. NetEase / Spotify) using a stable external ID
    /// so repeated syncs update tracks in place instead of creating duplicates.
    @discardableResult
    func upsertSyncedPlaylist(id: String, name: String, tracks: [Track]) -> LocalPlaylist {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeName = trimmed.isEmpty ? "同步歌单" : trimmed
        if let idx = playlists.firstIndex(where: { $0.id == id }) {
            playlists[idx].name = safeName
            playlists[idx].tracks = tracks
            playlists[idx].lastSyncedAt = Date()
            if playlists[idx].artworkURL == nil {
                playlists[idx].artworkURL = tracks.first?.artworkURL
            }
            save()
            return playlists[idx]
        }
        let playlist = LocalPlaylist(id: id, name: safeName, tracks: tracks, lastSyncedAt: Date())
        playlists.insert(playlist, at: 0)
        save()
        return playlist
    }

    func renamePlaylist(_ playlist: LocalPlaylist, name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let index = playlists.firstIndex(where: { $0.id == playlist.id }) else { return }
        playlists[index].name = trimmed
        save()
    }

    func deletePlaylist(_ playlist: LocalPlaylist) {
        playlists.removeAll { $0.id == playlist.id }
        save()
    }

    func addToPlaylist(_ track: Track, playlist: LocalPlaylist) {
        guard let index = playlists.firstIndex(where: { $0.id == playlist.id }) else { return }
        guard !playlists[index].tracks.contains(where: { $0.id == track.id }) else { return }
        playlists[index].tracks.append(track)
        save()
    }

    func removeFromPlaylist(_ track: Track, playlist: LocalPlaylist) {
        guard let index = playlists.firstIndex(where: { $0.id == playlist.id }) else { return }
        playlists[index].tracks.removeAll { $0.id == track.id }
        save()
    }

    // MARK: - Recently played (last 20)

    func addRecent(_ track: Track) {
        recentTracks.removeAll { $0.id == track.id }
        recentTracks.insert(track, at: 0)
        if recentTracks.count > 20 {
            recentTracks = Array(recentTracks.prefix(20))
        }
        save()
    }

    func clearRecent() {
        recentTracks = []
        save()
    }

    // MARK: - Blacklist (Spotube has this for tracks and artists)

    func isBlacklisted(_ track: Track) -> Bool {
        if blacklistedTrackIDs.contains(track.id) { return true }
        if !track.artist.isEmpty && blacklistedArtists.contains(track.artist) { return true }
        return track.artistList.contains { blacklistedArtists.contains($0) }
    }

    func isTrackBlacklisted(_ track: Track) -> Bool {
        blacklistedTrackIDs.contains(track.id)
    }

    func isArtistBlacklisted(_ artist: String) -> Bool {
        !artist.isEmpty && blacklistedArtists.contains(artist)
    }

    func toggleBlacklistTrack(_ track: Track) {
        if blacklistedTrackIDs.contains(track.id) {
            blacklistedTrackIDs.removeAll { $0 == track.id }
        } else {
            blacklistedTrackIDs.append(track.id)
        }
        save()
    }

    func toggleBlacklistArtist(_ artist: String) {
        guard !artist.isEmpty else { return }
        if blacklistedArtists.contains(artist) {
            blacklistedArtists.removeAll { $0 == artist }
        } else {
            blacklistedArtists.append(artist)
        }
        save()
    }

    func removeBlacklistedTrack(id: String) {
        blacklistedTrackIDs.removeAll { $0 == id }
        save()
    }

    func removeBlacklistedArtist(_ artist: String) {
        blacklistedArtists.removeAll { $0 == artist }
        save()
    }

    // MARK: - Derived library (Apple Music 资料库：艺人 / 专辑 / 歌曲)

    /// Every track the app knows about: likes + playlists + recents +
    /// downloads are merged by the views; this is the local half.
    var allKnownTracks: [Track] {
        var seen = Set<String>()
        var out: [Track] = []
        for track in likedTracks + playlists.flatMap({ $0.tracks }) + recentTracks {
            if seen.insert(track.id).inserted {
                out.append(track)
            }
        }
        return out
    }

    var artists: [String] {
        let names = allKnownTracks.flatMap { $0.artistList }
        return Array(Set(names)).sorted()
    }

    /// Recently added items for Apple Music-style Library grid (likes + latest playlist tracks + recents).
    var recentlyAddedTracks: [Track] {
        var seen = Set<String>()
        var out: [Track] = []
        let playlistTracks = playlists.sorted(by: { $0.createdAt > $1.createdAt }).flatMap { $0.tracks.prefix(4) }
        for track in likedTracks + playlistTracks + recentTracks {
            if seen.insert(track.id).inserted {
                out.append(track)
            }
            if out.count >= 24 { break }
        }
        return out
    }

    /// Exports full library snapshot as JSON for WebDAV cloud sync or local backup.
    func exportBackupJSON() -> Data? {
        let snap = SavedData(
            likedTracks: likedTracks,
            playlists: playlists,
            recentTracks: recentTracks,
            blacklistedTrackIDs: blacklistedTrackIDs,
            blacklistedArtists: blacklistedArtists
        )
        return try? JSONEncoder().encode(snap)
    }

    /// Merges an imported JSON snapshot (from WebDAV or local backup) without losing existing playlists/likes.
    @discardableResult
    func mergeBackupJSON(_ data: Data) -> Bool {
        guard let snap = try? JSONDecoder().decode(SavedData.self, from: data) else { return false }
        var likedIDs = Set(likedTracks.map(\.id))
        for t in snap.likedTracks where likedIDs.insert(t.id).inserted {
            likedTracks.append(t)
        }
        for pl in snap.playlists {
            if let idx = playlists.firstIndex(where: { $0.id == pl.id }) {
                if pl.tracks.count >= playlists[idx].tracks.count {
                    playlists[idx] = pl
                }
            } else {
                playlists.append(pl)
            }
        }
        var recentIDs = Set(recentTracks.map(\.id))
        for t in snap.recentTracks where recentIDs.insert(t.id).inserted {
            recentTracks.append(t)
        }
        if recentTracks.count > 100 { recentTracks = Array(recentTracks.prefix(100)) }
        blacklistedTrackIDs = Array(Set(blacklistedTrackIDs + snap.blacklistedTrackIDs))
        blacklistedArtists = Array(Set(blacklistedArtists + snap.blacklistedArtists))
        save()
        return true
    }

    var albums: [String] {
        let names = allKnownTracks.map { $0.album }.filter { !$0.isEmpty }
        return Array(Set(names)).sorted()
    }

    func tracks(forArtist artist: String) -> [Track] {
        allKnownTracks.filter { $0.artist == artist || $0.artistList.contains(artist) }
    }

    func tracks(forAlbum album: String) -> [Track] {
        allKnownTracks.filter { $0.album == album }
    }
}
