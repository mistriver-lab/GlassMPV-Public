import Foundation

// MARK: - App-level track (source-agnostic)
//
// Every field is Optional-or-defaulted. Server JSON must never be able to
// crash the app by returning null for a field we assumed was present.
// (Spotube v6.2.0 lesson: Spotify returned biography.text = null and its
// Kotlin parser threw JsonDecodingException and killed the whole page.)

// MARK: - 繁体转简体显示工具（仅影响展示，不改动原始搜索/匹配词）

enum TextDisplayConverter {
    static let storageKey = "GlassMusic.convertTraditionalToSimplified"

    static var isEnabled: Bool {
        if UserDefaults.standard.object(forKey: storageKey) == nil {
            return true
        }
        return UserDefaults.standard.bool(forKey: storageKey)
    }

    static func display(_ text: String) -> String {
        guard !text.isEmpty, isEnabled else { return text }
        return text.applyingTransform(StringTransform(rawValue: "Hant-Hans"), reverse: false) ?? text
    }
}

struct Track: Identifiable, Hashable, Codable, Sendable {
    var id: String
    var title: String
    var artist: String
    var album: String
    var duration: TimeInterval?
    var artworkURL: URL?
    var spotifyID: String?
    /// Spotify album ID (when the track originated from Spotify), enabling exact album navigation without iTunes mismatch.
    var spotifyAlbumID: String? = nil
    var directAudioURL: URL?
    /// YouTube video ID from a scored Piped search (v0.4 real audio).
    var youtubeVideoID: String?
    /// Spotube-style match confidence 0.0–1.0, nil for demo/Spotify tracks.
    var matchConfidence: Double?
    /// International Standard Recording Code (ISRC) used for iOS Music Haptics (MAMusicHapticsManager / NowPlaying).
    var isrc: String? = nil

    init(
        id: String,
        title: String,
        artist: String,
        album: String = "",
        duration: TimeInterval? = nil,
        artworkURL: URL? = nil,
        spotifyID: String? = nil,
        spotifyAlbumID: String? = nil,
        directAudioURL: URL? = nil,
        youtubeVideoID: String? = nil,
        matchConfidence: Double? = nil,
        isrc: String? = nil
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.artworkURL = artworkURL
        self.spotifyID = spotifyID
        self.spotifyAlbumID = spotifyAlbumID
        self.directAudioURL = directAudioURL
        self.youtubeVideoID = youtubeVideoID
        self.matchConfidence = matchConfidence
        self.isrc = isrc
    }

    var displayArtist: String {
        let normalized = ArtistNormalizer.normalize(artist: artist, title: title)
        let base = normalized.isEmpty ? "未知艺人" : normalized
        return TextDisplayConverter.display(base)
    }
    var displayTitle: String {
        let base = title.isEmpty ? "未知歌曲" : title
        return TextDisplayConverter.display(base)
    }

    /// Human-readable origin platform badge for aggregated search & playlist rows.
    var sourcePlatformLabel: String? {
        let lower = id.lowercased()
        if lower.hasPrefix("ne:") || lower.hasPrefix("netease:") || lower.hasPrefix("netease-") {
            return "网易云"
        }
        if lower.hasPrefix("qq:") || lower.hasPrefix("qqmusic:") || lower.hasPrefix("qq-") {
            return "QQ音乐"
        }
        if lower.hasPrefix("qishui:") || lower.hasPrefix("qs:") {
            return "汽水"
        }
        if lower.hasPrefix("bili:") || lower.hasPrefix("bilibili:") || lower.hasPrefix("bv") {
            return "Bilibili"
        }
        if lower.hasPrefix("yt:") || lower.hasPrefix("ytm:") || lower.hasPrefix("youtube:") || youtubeVideoID != nil {
            return "YouTube"
        }
        if lower.hasPrefix("sp:") || lower.hasPrefix("spotify:") || spotifyID != nil {
            return "Spotify"
        }
        if lower.hasPrefix("itunes:") || lower.hasPrefix("am:") || lower.hasPrefix("apple:") {
            return "Apple Music"
        }
        if lower.hasPrefix("ext:") {
            let parts = id.split(separator: ":")
            if parts.count >= 2 { return String(parts[1]) }
            return "扩展"
        }
        return nil
    }
}

// MARK: - Spotify models (all decodeIfPresent, never force-unwrap)

struct SpotifyImage: Decodable, Sendable {
    var url: String?
    var height: Int?
    var width: Int?

    init(url: String?, height: Int? = nil, width: Int? = nil) {
        self.url = url
        self.height = height
        self.width = width
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        url = try c.decodeIfPresent(String.self, forKey: .url)
        height = try c.decodeIfPresent(Int.self, forKey: .height)
        width = try c.decodeIfPresent(Int.self, forKey: .width)
    }

    enum CodingKeys: String, CodingKey { case url, height, width }
}

struct SpotifyBiography: Decodable, Sendable {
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

struct SpotifyArtistProfile: Decodable, Sendable {
    var biography: SpotifyBiography?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        biography = try c.decodeIfPresent(SpotifyBiography.self, forKey: .biography)
    }

    enum CodingKeys: String, CodingKey { case biography }
}

struct SpotifyArtist: Decodable, Sendable {
    var id: String
    var name: String
    var images: [SpotifyImage]?
    var profile: SpotifyArtistProfile?
    var genres: [String]?

    init(
        id: String,
        name: String,
        images: [SpotifyImage]? = nil,
        profile: SpotifyArtistProfile? = nil,
        genres: [String]? = nil
    ) {
        self.id = id
        self.name = name
        self.images = images
        self.profile = profile
        self.genres = genres
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        images = try c.decodeIfPresent([SpotifyImage].self, forKey: .images)
        profile = try c.decodeIfPresent(SpotifyArtistProfile.self, forKey: .profile)
        genres = try c.decodeIfPresent([String].self, forKey: .genres)
    }

    /// The artistUnion wrapper Spotify's internal GraphQL-ish payloads use.
    struct Union: Decodable, Sendable {
        var profile: SpotifyArtistProfile?
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            profile = try c.decodeIfPresent(SpotifyArtistProfile.self, forKey: .profile)
        }
        enum CodingKeys: String, CodingKey { case profile }
    }

    enum CodingKeys: String, CodingKey { case id, name, images, profile, genres }

    var artworkURL: URL? {
        guard let images else { return nil }
        let sorted = images.compactMap { img -> (Int, URL)? in
            guard let s = img.url, let u = URL(string: s) else { return nil }
            return (img.width ?? 0, u)
        }.sorted { $0.0 > $1.0 }
        return sorted.first?.1
    }
}

struct SpotifyAlbum: Decodable, Sendable {
    var id: String
    var name: String
    var images: [SpotifyImage]?
    var artists: [SpotifyArtist]?
    var albumType: String?
    var releaseDate: String?
    var totalTracks: Int?

    init(
        id: String,
        name: String,
        images: [SpotifyImage]? = nil,
        artists: [SpotifyArtist]? = nil,
        albumType: String? = nil,
        releaseDate: String? = nil,
        totalTracks: Int? = nil
    ) {
        self.id = id
        self.name = name
        self.images = images
        self.artists = artists
        self.albumType = albumType
        self.releaseDate = releaseDate
        self.totalTracks = totalTracks
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        images = try c.decodeIfPresent([SpotifyImage].self, forKey: .images)
        artists = try c.decodeIfPresent([SpotifyArtist].self, forKey: .artists)
        albumType = try c.decodeIfPresent(String.self, forKey: .albumType)
        releaseDate = try c.decodeIfPresent(String.self, forKey: .releaseDate)
        totalTracks = try c.decodeIfPresent(Int.self, forKey: .totalTracks)
    }

    enum CodingKeys: String, CodingKey {
        case id, name, images, artists
        case albumType = "album_type"
        case releaseDate = "release_date"
        case totalTracks = "total_tracks"
    }

    var artistNames: String {
        guard let artists, !artists.isEmpty else { return "" }
        return artists.map { $0.name }.filter { !$0.isEmpty }.joined(separator: ", ")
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
        let albumID = (album?.id.isEmpty == false) ? album?.id : nil
        return Track(
            id: "spotify:\(id)",
            title: name,
            artist: artistNames,
            album: album?.name ?? "",
            duration: durationMs.map { TimeInterval($0) / 1000 },
            artworkURL: artworkURL,
            spotifyID: id.isEmpty ? nil : id,
            spotifyAlbumID: albumID
        )
    }
}

struct SpotifyPlaylist: Decodable, Sendable {
    var id: String
    var name: String
    var description: String?
    var images: [SpotifyImage]?
    var trackCount: Int?
    var ownerName: String?

    init(
        id: String,
        name: String,
        description: String? = nil,
        images: [SpotifyImage]? = nil,
        trackCount: Int? = nil,
        ownerName: String? = nil
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.images = images
        self.trackCount = trackCount
        self.ownerName = ownerName
    }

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

extension Track {
    /// Canonical Chinese-normalized artist display string with unified " / " separator.
    var normalizedArtist: String {
        ArtistNormalizer.normalize(artist: artist, title: title)
    }

    /// Individual artist names parsed from `artist` + featured artists in `title`, ready for ArtistDetailView navigation.
    var artistList: [String] {
        ArtistNormalizer.combinedArtists(artist: artist, title: title)
    }
}
