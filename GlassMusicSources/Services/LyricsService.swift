import Foundation

// MARK: - Lyrics via LRCLIB (https://lrclib.net)
// Synced LRC first, plain lyrics as fallback. A missing lyric is a
// non-event: the player keeps playing and shows "no synced lyrics".

enum LyricsService {
    struct Result {
        var lines: [LyricLine]
        var isSynced: Bool
    }

    static func fetch(for track: Track) async -> Result {
        var components = URLComponents(string: "https://lrclib.net/api/get")
        var items: [URLQueryItem] = [
            URLQueryItem(name: "artist_name", value: track.artist),
            URLQueryItem(name: "track_name", value: track.title),
        ]
        if !track.album.isEmpty {
            items.append(URLQueryItem(name: "album_name", value: track.album))
        }
        if let duration = track.duration {
            items.append(URLQueryItem(name: "duration", value: String(Int(duration))))
        }
        components?.queryItems = items
        guard let url = components?.url else { return Result(lines: [], isSynced: false) }
        do {
            let (data, response) = try await URLSession.shared.data(from: url)
            if let http = response as? HTTPURLResponse, http.statusCode == 404 {
                return Result(lines: [], isSynced: false)
            }
            let decoded = try JSONDecoder().decode(LRCLIBResponse.self, from: data)
            let synced = LyricParser.parse(decoded.syncedLyrics)
            if !synced.isEmpty {
                return Result(lines: synced, isSynced: true)
            }
            let plain = LyricParser.parsePlain(decoded.plainLyrics)
            return Result(lines: plain, isSynced: false)
        } catch {
            return Result(lines: [], isSynced: false)
        }
    }
}
