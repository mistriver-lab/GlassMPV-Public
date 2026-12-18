import Foundation

// MARK: - App-level track (source-agnostic)
//
// Every field is Optional-or-defaulted. Server JSON must never be able to
// crash the app by returning null for a field we assumed was present.
// (Spotube v6.2.0 lesson: Spotify returned biography.text = null and its
// Kotlin parser threw JsonDecodingException and killed the whole page.)

struct Track: Identifiable, Hashable, Codable, Sendable {
    var id: String
    var title: String
    var artist: String
    var album: String
    var duration: TimeInterval?
    var artworkURL: URL?
    var spotifyID: String?
    var directAudioURL: URL?
    /// YouTube video ID from a scored Piped search (v0.4 real audio).
    var youtubeVideoID: String?
    /// Spotube-style match confidence 0.0–1.0, nil for demo/Spotify tracks.
    var matchConfidence: Double?

    init(
        id: String,
        title: String,
        artist: String,
        album: String = "",
        duration: TimeInterval? = nil,
        artworkURL: URL? = nil,
        spotifyID: String? = nil,
        directAudioURL: URL? = nil,
        youtubeVideoID: String? = nil,
        matchConfidence: Double? = nil
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.artworkURL = artworkURL
        self.spotifyID = spotifyID
        self.directAudioURL = directAudioURL
        self.youtubeVideoID = youtubeVideoID
        self.matchConfidence = matchConfidence
    }

    var displayArtist: String { artist.isEmpty ? "未知艺人" : artist }
    var displayTitle: String { title.isEmpty ? "未知歌曲" : title }
}

// MARK: - Spotify models (all decodeIfPresent, never force-unwrap)

struct SpotifyImage: Decodable {
    var url: String?
    var height: Int?
    var width: Int?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        url = try c.decodeIfPresent(String.self, forKey: .url)
        height = try c.decodeIfPresent(Int.self, forKey: .height)
        width = try c.decodeIfPresent(Int.self, forKey: .width)
    }

    enum CodingKeys: String, CodingKey { case url, height, width }
}

struct SpotifyBiography: Decodable {
    /// Spotify may return `"text": null` for artists without a bio.
    /// This MUST stay Optional — it is the exact field that crashed Spotube.
    var text: String?
    var type: String?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = try c.decodeIfPresent(String.self, forKey: .text)
        type = try c.decodeIfPresent(String.self, forKey: .type)
    }

    enum CodingKeys: String, CodingKey { case text, type }
}

struct SpotifyArtistProfile: Decodable {
    var biography: SpotifyBiography?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        biography = try c.decodeIfPresent(SpotifyBiography.self, forKey: .biography)
    }

    enum CodingKeys: String, CodingKey { case biography }
}

struct SpotifyArtist: Decodable {
    var id: String
    var name: String
    var images: [SpotifyImage]?
    var profile: SpotifyArtistProfile?
    var genres: [String]?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        images = try c.decodeIfPresent([SpotifyImage].self, forKey: .images)
        profile = try c.decodeIfPresent(SpotifyArtistProfile.self, forKey: .profile)
        genres = try c.decodeIfPresent([String].self, forKey: .genres)
    }

    /// The artistUnion wrapper Spotify's internal GraphQL-ish payloads use.
    struct Union: Decodable {
        var profile: SpotifyArtistProfile?
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            profile = try c.decodeIfPresent(SpotifyArtistProfile.self, forKey: .profile)
        }
        enum CodingKeys: String, CodingKey { case profile }
    }

    enum CodingKeys: String, CodingKey { case id, name, images, profile, genres }
}

struct SpotifyAlbum: Decodable {
    var id: String
    var name: String
    var images: [SpotifyImage]?
    var artists: [SpotifyArtist]?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        images = try c.decodeIfPresent([SpotifyImage].self, forKey: .images)
        artists = try c.decodeIfPresent([SpotifyArtist].self, forKey: .artists)
    }

    enum CodingKeys: String, CodingKey { case id, name, images, artists }

    var artworkURL: URL? {
        guard let images else { return nil }
        let sorted = images.compactMap { img -> (Int, URL)? in
            guard let s = img.url, let u = URL(string: s) else { return nil }
            return (img.width ?? 0, u)
        }.sorted { $0.0 > $1.0 }
        return sorted.first?.1
    }
}

struct SpotifyTrack: Decodable {
    var id: String
    var name: String
    var artists: [SpotifyArtist]?
    var album: SpotifyAlbum?
    var durationMs: Int?
    var previewURL: String?
    var explicit: Bool
    var popularity: Int?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        artists = try c.decodeIfPresent([SpotifyArtist].self, forKey: .artists)
        album = try c.decodeIfPresent(SpotifyAlbum.self, forKey: .album)
        durationMs = try c.decodeIfPresent(Int.self, forKey: .durationMs)
        previewURL = try c.decodeIfPresent(String.self, forKey: .previewURL)
        explicit = try c.decodeIfPresent(Bool.self, forKey: .explicit) ?? false
        popularity = try c.decodeIfPresent(Int.self, forKey: .popularity)
    }

    enum CodingKeys: String, CodingKey {
        case id, name, artists, album, popularity, explicit
        case durationMs = "duration_ms"
        case previewURL = "preview_url"
    }

    var artistNames: String {
        guard let artists, !artists.isEmpty else { return "" }
        return artists.map { $0.name }.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    var artworkURL: URL? {
        guard let images = album?.images else { return nil }
        let sorted = images.compactMap { img -> (Int, URL)? in
            guard let s = img.url, let u = URL(string: s) else { return nil }
            return (img.width ?? 0, u)
        }.sorted { $0.0 > $1.0 }
        return sorted.first?.1
    }

    func asTrack() -> Track {
        Track(
            id: "spotify:\(id)",
            title: name,
            artist: artistNames,
            album: album?.name ?? "",
            duration: durationMs.map { TimeInterval($0) / 1000 },
            artworkURL: artworkURL,
            spotifyID: id.isEmpty ? nil : id
        )
    }
}

struct SpotifyPlaylist: Decodable {
    var id: String
    var name: String
    var description: String?
    var images: [SpotifyImage]?
    var trackCount: Int?
    var ownerName: String?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        description = try c.decodeIfPresent(String.self, forKey: .description)
        images = try c.decodeIfPresent([SpotifyImage].self, forKey: .images)
        trackCount = try c.decodeIfPresent(TrackCount.self, forKey: .tracks)?.total
        if let owner = try c.decodeIfPresent(Owner.self, forKey: .owner) {
            ownerName = owner.displayName
        } else {
            ownerName = nil
        }
    }

    struct TrackCount: Decodable {
        var total: Int?
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            total = try c.decodeIfPresent(Int.self, forKey: .total)
        }
        enum CodingKeys: String, CodingKey { case total }
    }

    struct Owner: Decodable {
        var displayName: String?
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            displayName = try c.decodeIfPresent(String.self, forKey: .displayName)
        }
        enum CodingKeys: String, CodingKey { case displayName = "display_name" }
    }

    enum CodingKeys: String, CodingKey {
        case id, name, description, images, tracks, owner
    }

    var artworkURL: URL? {
        guard let images else { return nil }
        let sorted = images.compactMap { img -> (Int, URL)? in
            guard let s = img.url, let u = URL(string: s) else { return nil }
            return (img.width ?? 0, u)
        }.sorted { $0.0 > $1.0 }
        return sorted.first?.1
    }
}

struct SpotifyPaging<T: Decodable>: Decodable {
    var items: [T]?
    var total: Int?
    var next: String?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = try c.decodeIfPresent([T].self, forKey: .items)
        total = try c.decodeIfPresent(Int.self, forKey: .total)
        next = try c.decodeIfPresent(String.self, forKey: .next)
    }

    enum CodingKeys: String, CodingKey { case items, total, next }
}

struct SpotifyPlaylistTrackItem: Decodable {
    var track: SpotifyTrack?
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        track = try c.decodeIfPresent(SpotifyTrack.self, forKey: .track)
    }
    enum CodingKeys: String, CodingKey { case track }
}

struct SpotifySearchResponse: Decodable {
    var tracks: SpotifyPaging<SpotifyTrack>?
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tracks = try c.decodeIfPresent(SpotifyPaging<SpotifyTrack>.self, forKey: .tracks)
    }
    enum CodingKeys: String, CodingKey { case tracks }
}

struct SpotifyUserProfile: Decodable {
    var id: String
    var displayName: String?
    var images: [SpotifyImage]?
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        displayName = try c.decodeIfPresent(String.self, forKey: .displayName)
        images = try c.decodeIfPresent([SpotifyImage].self, forKey: .images)
    }
    enum CodingKeys: String, CodingKey {
        case id, images
        case displayName = "display_name"
    }
}

// MARK: - Demo library (plays with NO login at all)

// 演示曲目时长为 2026-12-17 用 ffprobe 对 SoundHelix MP3 实测值，
// 避免 item.duration 不定值时进度条显示 0:00 / 0:00。
// 2026-12-17 用 curl -I 逐个核过：SoundHelix-Song-1.mp3 到
// SoundHelix-Song-9.mp3 全部返回 200。Song 3–8 未实测时长，留空，
// 播放器会从 AVAsset 读真实时长（assetDuration）兜底。
enum DemoLibrary {
    static let tracks: [Track] = (1...9).map { number in
        let durations: [Int: TimeInterval] = [1: 372.7, 2: 426.0, 9: 389.4]
        return Track(
            id: "demo:\(number)",
            title: "SoundHelix Song \(number)",
            artist: "SoundHelix",
            album: "Demo",
            duration: durations[number],
            directAudioURL: URL(string: "https://www.soundhelix.com/examples/mp3/SoundHelix-Song-\(number).mp3")
        )
    }

    /// Apple Music「浏览」里的热门歌单入口：全部是本地演示曲目，
    /// 不登录也能打开、播放、收藏、加歌单。
    static let featuredPlaylists: [LocalPlaylist] = [
        LocalPlaylist(id: "demo-playlist:hot", name: "今日热门", tracks: tracks),
        LocalPlaylist(id: "demo-playlist:chill", name: "深夜轻音乐", tracks: [tracks[0], tracks[2], tracks[4], tracks[6], tracks[8]]),
    ]
}
