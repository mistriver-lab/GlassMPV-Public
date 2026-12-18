import Foundation

// MARK: - Multi-source Lyrics (LRCLIB + NetEase bilingual LRC + manual search)

struct LyricsSearchOption: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let artist: String
    let sourceName: String
    let lines: [LyricLine]
    let isSynced: Bool
    let hasTranslation: Bool
}

enum LyricsService {
    struct Result: Sendable {
        var lines: [LyricLine]
        var isSynced: Bool
        var sourceName: String = "LRCLIB"
        var hasTranslation: Bool = false
    }

    static func fetch(for track: Track) async -> Result {
        // 1. Try LRCLIB first for clean synced LRC
        if let lrc = await fetchFromLRCLIB(track: track), lrc.isSynced {
            await AppLogger.shared.log(.lyrics, "LRCLIB synced hit for '\(track.title)' (\(lrc.lines.count) lines)")
            // Enrich with NetEase translation if available (for non-Chinese tracks)
            if let netease = await fetchFromNetEase(title: track.title, artist: track.artist), netease.hasTranslation {
                let merged = mergeTranslations(into: lrc.lines, from: netease.lines)
                return Result(lines: merged, isSynced: true, sourceName: "LRCLIB + 网易云翻译", hasTranslation: true)
            }
            return lrc
        }

        // 2. Try NetEase Cloud Music (great for CJK + bilingual translations)
        if let netease = await fetchFromNetEase(title: track.title, artist: track.artist), !netease.lines.isEmpty {
            await AppLogger.shared.log(.lyrics, "NetEase hit for '\(track.title)' (synced=\(netease.isSynced), trans=\(netease.hasTranslation))")
            return netease
        }

        // 3. Fallback to LRCLIB plain lyrics if any
        if let lrc = await fetchFromLRCLIB(track: track), !lrc.lines.isEmpty {
            return lrc
        }

        await AppLogger.shared.log(.lyrics, "No lyrics found for '\(track.title)'")
        return Result(lines: [], isSynced: false, sourceName: "无", hasTranslation: false)
    }

    /// Manual search for user-triggered lyrics switching (Spotube-style).
    static func searchOptions(query: String) async -> [LyricsSearchOption] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        async let lrcOptions = searchLRCLIB(query: trimmed)
        async let neOptions = searchNetEaseOptions(query: trimmed)
        return await lrcOptions + neOptions
    }

    // MARK: - LRCLIB

    private static func fetchFromLRCLIB(track: Track) async -> Result? {
        var components = URLComponents(string: "https://lrclib.net/api/get")
        var items: [URLQueryItem] = [
            URLQueryItem(name: "artist_name", value: track.artist),
            URLQueryItem(name: "track_name", value: track.title),
        ]
        if !track.album.isEmpty {
            items.append(URLQueryItem(name: "album_name", value: track.album))
        }
        if let duration = track.duration, duration > 0 {
            items.append(URLQueryItem(name: "duration", value: String(Int(duration))))
        }
        components?.queryItems = items
        guard let url = components?.url else { return nil }
        do {
            let (data, response) = try await URLSession.shared.data(for: AudioService.request(url: url, timeout: 8))
            if let http = response as? HTTPURLResponse, http.statusCode == 404 {
                return nil
            }
            let decoded = try JSONDecoder().decode(LRCLIBResponse.self, from: data)
            let synced = LyricParser.parse(decoded.syncedLyrics)
            if !synced.isEmpty {
                return Result(lines: synced, isSynced: true, sourceName: "LRCLIB")
            }
            let plain = LyricParser.parsePlain(decoded.plainLyrics)
            if !plain.isEmpty {
                return Result(lines: plain, isSynced: false, sourceName: "LRCLIB (纯文本)")
            }
            return nil
        } catch {
            return nil
        }
    }

    private static func searchLRCLIB(query: String) async -> [LyricsSearchOption] {
        var components = URLComponents(string: "https://lrclib.net/api/search")
        components?.queryItems = [URLQueryItem(name: "q", value: query)]
        guard let url = components?.url else { return [] }
        do {
            let (data, _) = try await URLSession.shared.data(for: AudioService.request(url: url, timeout: 8))
            let items = try JSONDecoder().decode([LRCLIBSearchRecord].self, from: data)
            return items.prefix(6).compactMap { item in
                let synced = LyricParser.parse(item.syncedLyrics)
                let lines = synced.isEmpty ? LyricParser.parsePlain(item.plainLyrics) : synced
                guard !lines.isEmpty else { return nil }
                return LyricsSearchOption(
                    id: "lrclib:\(item.id ?? Int.random(in: 1...999999))",
                    title: item.trackName ?? query,
                    artist: item.artistName ?? "",
                    sourceName: synced.isEmpty ? "LRCLIB 纯文本" : "LRCLIB 同步",
                    lines: lines,
                    isSynced: !synced.isEmpty,
                    hasTranslation: false
                )
            }
        } catch {
            return []
        }
    }

    // MARK: - NetEase Cloud Music Lyrics

    private static func fetchFromNetEase(title: String, artist: String) async -> Result? {
        let query = "\(title) \(artist)".trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return nil }
        let options = await searchNetEaseOptions(query: query, limit: 1)
        guard let first = options.first else { return nil }
        return Result(
            lines: first.lines,
            isSynced: first.isSynced,
            sourceName: first.sourceName,
            hasTranslation: first.hasTranslation
        )
    }

    private static func searchNetEaseOptions(query: String, limit: Int = 5) async -> [LyricsSearchOption] {
        var components = URLComponents(string: "https://music.163.com/api/search/get/web")
        components?.queryItems = [
            URLQueryItem(name: "s", value: query),
            URLQueryItem(name: "type", value: "1"),
            URLQueryItem(name: "limit", value: String(limit)),
        ]
        guard let url = components?.url else { return [] }
        var req = AudioService.request(url: url, timeout: 8)
        req.setValue("https://music.163.com", forHTTPHeaderField: "Referer")
        do {
            let (data, _) = try await URLSession.shared.data(for: req)
            let search = try JSONDecoder().decode(NetEaseLyricsSearchResp.self, from: data)
            let songs = search.result?.songs ?? []
            var results: [LyricsSearchOption] = []
            for song in songs.prefix(limit) {
                guard let songID = song.id else { continue }
                if let option = await fetchNetEaseSongLyric(
                    id: songID,
                    title: song.name ?? query,
                    artist: song.artists?.first?.name ?? ""
                ) {
                    results.append(option)
                }
            }
            return results
        } catch {
            return []
        }
    }

    private static func fetchNetEaseSongLyric(id: Int, title: String, artist: String) async -> LyricsSearchOption? {
        guard let url = URL(string: "https://music.163.com/api/song/lyric?id=\(id)&lv=1&tv=1&yv=1") else { return nil }
        var req = AudioService.request(url: url, timeout: 8)
        req.setValue("https://music.163.com", forHTTPHeaderField: "Referer")
        do {
            let (data, _) = try await URLSession.shared.data(for: req)
            let resp = try JSONDecoder().decode(NetEaseLyricPayload.self, from: data)
            let yrc = LyricParser.parseNetEaseYRC(resp.yrc?.lyric)
            let orig = yrc.isEmpty ? LyricParser.parse(resp.lrc?.lyric) : yrc
            let trans = LyricParser.parse(resp.tlyric?.lyric)
            if !orig.isEmpty {
                let merged = trans.isEmpty ? orig : mergeTranslations(into: orig, from: trans)
                let hasTrans = merged.contains { $0.translation != nil }
                let isWordSynced = !yrc.isEmpty
                let sourceLabel: String
                if isWordSynced {
                    sourceLabel = hasTrans ? "网易云 逐字双语" : "网易云 逐字同步"
                } else {
                    sourceLabel = hasTrans ? "网易云 双语同步" : "网易云 同步"
                }
                return LyricsSearchOption(
                    id: "ne:\(id)",
                    title: title,
                    artist: artist,
                    sourceName: sourceLabel,
                    lines: merged,
                    isSynced: true,
                    hasTranslation: hasTrans
                )
            }
            let plain = LyricParser.parsePlain(resp.lrc?.lyric)
            guard !plain.isEmpty else { return nil }
            return LyricsSearchOption(
                id: "ne:\(id)",
                title: title,
                artist: artist,
                sourceName: "网易云 纯文本",
                lines: plain,
                isSynced: false,
                hasTranslation: false
            )
        } catch {
            return nil
        }
    }

    private static func mergeTranslations(into original: [LyricLine], from translations: [LyricLine]) -> [LyricLine] {
        guard !translations.isEmpty else { return original }
        return original.map { line in
            var copy = line
            if line.time >= 0,
               let match = translations.min(by: { abs($0.time - line.time) < abs($1.time - line.time) }),
               abs(match.time - line.time) <= 0.8,
               match.text != line.text {
                copy.translation = match.text
            }
            return copy
        }
    }
}

private struct LRCLIBSearchRecord: Decodable {
    var id: Int?
    var trackName: String?
    var artistName: String?
    var syncedLyrics: String?
    var plainLyrics: String?
}

private struct NetEaseLyricsSearchResp: Decodable {
    var result: NetEaseLyricsSearchResult?
}

private struct NetEaseLyricsSearchResult: Decodable {
    var songs: [NetEaseLyricsSong]?
}

private struct NetEaseLyricsSong: Decodable {
    var id: Int?
    var name: String?
    var artists: [NetEaseLyricsArtist]?
}

private struct NetEaseLyricsArtist: Decodable {
    var name: String?
}

private struct NetEaseLyricPayload: Decodable {
    var lrc: NetEaseLyricText?
    var tlyric: NetEaseLyricText?
    var yrc: NetEaseLyricText?
}

private struct NetEaseLyricText: Decodable {
    var lyric: String?
}
