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
    case spotify = "Spotify"
    case youtube = "YouTube"
    case local = "本地"

    var id: String { rawValue }

    var systemIcon: String {
        switch self {
        case .all: return "square.grid.2x2"
        case .netease: return "cloud.fill"
        case .qqMusic: return "music.quarternote.3"
        case .spotify: return "dot.radiowaves.left.and.right"
        case .youtube: return "play.rectangle.fill"
        case .local: return "music.note.list"
        }
    }
}

struct LocalPlaylist: Identifiable, Codable, Hashable {
    var id: String
    var name: String
    var tracks: [Track]
    var createdAt: Date

    var platform: PlaylistPlatform {
        if id.hasPrefix("plugin:netease:") { return .netease }
        if id.hasPrefix("plugin:qq:") { return .qqMusic }
        if id.hasPrefix("plugin:spotify:") { return .spotify }
        if id.hasPrefix("plugin:youtube:") { return .youtube }
        return .local
    }

    init(id: String = UUID().uuidString, name: String, tracks: [Track] = [], createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.tracks = tracks
        self.createdAt = createdAt
    }
}

@MainActor
final class LibraryStore: ObservableObject {
    @Published private(set) var likedTracks: [Track] = []
    @Published private(set) var playlists: [LocalPlaylist] = []
    @Published private(set) var recentTracks: [Track] = []
    @Published private(set) var blacklistedTrackIDs: [String] = []
    @Published private(set) var blacklistedArtists: [String] = []

    private struct SavedData: Codable {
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

    private func save() {
        guard let url = fileURL else { return }
        let saved = SavedData(
            likedTracks: likedTracks,
            playlists: playlists,
            recentTracks: recentTracks,
            blacklistedTrackIDs: blacklistedTrackIDs,
            blacklistedArtists: blacklistedArtists
        )
        if let data = try? JSONEncoder().encode(saved) {
            try? data.write(to: url, options: .atomic)
        }
    }

    // MARK: - Likes

    func isLiked(_ track: Track) -> Bool {
        likedTracks.contains { $0.id == track.id }
    }

    func toggleLike(_ track: Track) {
        if let index = likedTracks.firstIndex(where: { $0.id == track.id }) {
            likedTracks.remove(at: index)
        } else {
            likedTracks.append(track)
        }
        save()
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
            save()
            return playlists[idx]
        }
        let playlist = LocalPlaylist(id: id, name: safeName, tracks: tracks)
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
        blacklistedTrackIDs.contains(track.id)
            || (!track.artist.isEmpty && blacklistedArtists.contains(track.artist))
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
        for track in likedTracks + playlists.flatMap({ $0.tracks }) + recentTracks + DemoLibrary.tracks {
            if seen.insert(track.id).inserted {
                out.append(track)
            }
        }
        return out
    }

    var artists: [String] {
        let names = allKnownTracks.map { $0.displayArtist }.filter { $0 != "未知艺人" }
        return Array(Set(names)).sorted()
    }

    var albums: [String] {
        let names = allKnownTracks.map { $0.album }.filter { !$0.isEmpty }
        return Array(Set(names)).sorted()
    }

    func tracks(forArtist artist: String) -> [Track] {
        allKnownTracks.filter { $0.artist == artist }
    }

    func tracks(forAlbum album: String) -> [Track] {
        allKnownTracks.filter { $0.album == album }
    }
}
