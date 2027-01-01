import Foundation

// MARK: - Kuwo Official 320k MP3 Audio Resolver (Zero-Login Official CDN Fallback)
//
// Why Kuwo complements Bilibili cleanly:
//  * Bilibili excels at mainstream Mandopop, ACG, live sessions, and popular uploads,
//    but lacks indie/electronic/sped-up studio tracks that were never uploaded to Bilibili.
//  * Kuwo's public search + mobi 320k/128k MP3 endpoints require no login/cookies/WBI,
//    serve full-length official CDN streams over HTTPS with HTTP Range 206 support,
//    and expose explicit bitrate/duration fields so 6s placeholder/trial clips are rejected cleanly.

private actor KuwoSearchCache {
    static let shared = KuwoSearchCache()
    private struct Entry {
        let candidates: [AudioService.AudioCandidate]
        let savedAt: Date
    }
    private var entries: [String: Entry] = [:]
    private let ttl: TimeInterval = 90

    func get(_ key: String) -> [AudioService.AudioCandidate]? {
        guard let entry = entries[key] else { return nil }
        if Date().timeIntervalSince(entry.savedAt) > ttl {
            entries.removeValue(forKey: key)
            return nil
        }
        return entry.candidates
    }

    func set(_ key: String, candidates: [AudioService.AudioCandidate]) {
        if entries.count >= 40 {
            let cutoff = Date().addingTimeInterval(-ttl)
            entries = entries.filter { $0.value.savedAt > cutoff }
        }
        entries[key] = Entry(candidates: candidates, savedAt: Date())
    }
}

enum KuwoAudioResolver {
    static let desktopUA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    struct RawSearchItem: Equatable, Sendable {
        let rid: String
        let title: String
        let artist: String
        let duration: TimeInterval?
    }

    struct PlayURLInfo: Equatable, Sendable {
        let url: URL
        let bitrate: Int
        let duration: TimeInterval
    }

    static func searchCandidates(track: Track, query: String) async -> [AudioService.AudioCandidate] {
        let primaryQuery = ArtistNormalizer.audioSearchQuery(title: track.title, artist: track.artist)
        let effectiveQuery = primaryQuery.isEmpty ? query.trimmingCharacters(in: .whitespacesAndNewlines) : primaryQuery
        guard !effectiveQuery.isEmpty else { return [] }

        let cacheKey = "\(track.id)|\(effectiveQuery.lowercased())"
        if let cached = await KuwoSearchCache.shared.get(cacheKey) {
            return cached
        }

        var candidates = await fetchSearchBatch(track: track, query: effectiveQuery, pageSize: 10)
        let hasOriginal = candidates.contains { !$0.isLikelyNonOriginal && $0.confidence >= 0.55 }
        if !hasOriginal {
            var seen = Set(candidates.map(\.id))
            let fallbackQueries = BilibiliAudioResolver.fallbackSearchQueries(
                title: track.title,
                artist: track.artist,
                primaryQuery: effectiveQuery
            )
            for q in fallbackQueries.prefix(3) {
                if candidates.contains(where: { !$0.isLikelyNonOriginal && $0.confidence >= 0.55 }) {
                    break
                }
                let extra = await fetchSearchBatch(track: track, query: q, pageSize: 8)
                for item in extra where seen.insert(item.id).inserted {
                    candidates.append(item)
                }
            }
        }

        let sorted = candidates.sorted { lhs, rhs in
            if lhs.isLikelyNonOriginal != rhs.isLikelyNonOriginal {
                return !lhs.isLikelyNonOriginal
            }
            return lhs.confidence > rhs.confidence
        }
        if !sorted.isEmpty {
            await KuwoSearchCache.shared.set(cacheKey, candidates: sorted)
        }
        await AppLogger.shared.log(
            .audio,
            "Kuwo search '\(effectiveQuery)' -> \(sorted.count) candidates (originals: \(sorted.filter { !$0.isLikelyNonOriginal }.count))"
        )
        return sorted
    }

    static func resolve(track: Track, query: String) async -> ResolvedAudio? {
        let candidates = await searchCandidates(track: track, query: query)
        let strictOriginals = candidates.filter { cand in
            guard !cand.isLikelyNonOriginal else { return false }
            guard cand.confidence >= 0.52 else { return false }
            if let expected = track.duration, expected >= 60, let dur = cand.duration {
                let expectedLower = track.title.lowercased()
                let isLiveExpected = expectedLower.contains("live") || expectedLower.contains("现场")
                let maxDiff: TimeInterval = isLiveExpected ? 30 : 20
                if abs(dur - expected) > maxDiff { return false }
            }
            return true
        }

        for candidate in strictOriginals.prefix(4) {
            guard let rid = candidate.kuwoRid, !rid.isEmpty else { continue }
            if let audio = await resolveRid(rid, expectedDuration: track.duration ?? candidate.duration) {
                return audio.withCandidateMetadata(candidate)
            }
        }
        return nil
    }

    static func resolveRid(_ rid: String, expectedDuration: TimeInterval? = nil) async -> ResolvedAudio? {
        let cleanRid = rid.replacingOccurrences(of: "MUSIC_", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanRid.isEmpty else { return nil }

        for br in ["320kmp3", "128kmp3"] {
            guard let info = await fetchPlayURL(rid: cleanRid, bitrateParam: br) else { continue }
            guard isValidFullTrack(info, expectedDuration: expectedDuration) else {
                await AudioDiagnosticsStore.shared.recordFailure(
                    provider: "kuwo-playurl",
                    reason: "拦截酷我试听/占位流(\(cleanRid), br=\(info.bitrate)k, dur=\(Int(info.duration))s)"
                )
                continue
            }

            // Prefer HTTPS upgrade (verified HTTP 206 Range support on kw-er.kuwo.cn), fallback to original URL.
            var candidateURLs: [URL] = []
            if info.url.scheme?.lowercased() == "http",
               var comps = URLComponents(url: info.url, resolvingAgainstBaseURL: false) {
                comps.scheme = "https"
                if let httpsURL = comps.url {
                    candidateURLs.append(httpsURL)
                }
            }
            candidateURLs.append(info.url)

            for streamURL in candidateURLs {
                let detail = "kuwo:\(cleanRid)@\(info.bitrate)k"
                let resolved = ResolvedAudio(
                    url: streamURL,
                    source: .kuwo,
                    format: .mp3,
                    providerDetail: detail,
                    headers: ["User-Agent": desktopUA],
                    candidateID: "kuwo:\(cleanRid)"
                )
                let verdict = await AudioService.probePlayable(resolved, expectedDuration: expectedDuration)
                if verdict.isValid {
                    await AudioDiagnosticsStore.shared.recordSuccess(provider: detail)
                    await AppLogger.shared.log(.audio, "Kuwo resolved \(detail) dur=\(Int(info.duration))s")
                    return resolved
                }
            }
        }
        return nil
    }

    // MARK: - Testable Parsing & Validation Helpers

    /// Rejects Kuwo 6-second / 1kbps anti-hotlink placeholder clips and 30s VIP trial snippets.
    nonisolated static func isValidFullTrack(_ info: PlayURLInfo, expectedDuration: TimeInterval?) -> Bool {
        guard info.bitrate >= 64 else { return false }
        guard info.duration >= 30 else { return false }
        if let expected = expectedDuration, expected >= 60 {
            if info.duration < expected * 0.65 {
                return false
            }
        }
        return true
    }

    nonisolated static func parseSearchResponse(from data: Data) -> [RawSearchItem] {
        guard let root = decodeJSONObject(from: data),
              let list = root["abslist"] as? [[String: Any]] else {
            return []
        }
        return list.compactMap { item in
            let rawRid = (item["MUSICRID"] as? String) ?? (item["DC_TARGETID"] as? String) ?? ""
            let rid = rawRid.replacingOccurrences(of: "MUSIC_", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rid.isEmpty else { return nil }
            let rawTitle = (item["SONGNAME"] as? String) ?? (item["NAME"] as? String) ?? ""
            let title = decodeHTMLEntities(rawTitle)
            guard !title.isEmpty else { return nil }
            let rawArtist = (item["ARTIST"] as? String) ?? (item["AARTIST"] as? String) ?? ""
            let artist = decodeHTMLEntities(rawArtist).replacingOccurrences(of: "&", with: " / ")
            let dur: TimeInterval? = {
                if let s = item["DURATION"] as? String, let v = Double(s), v > 0 { return v }
                if let n = item["DURATION"] as? NSNumber, n.doubleValue > 0 { return n.doubleValue }
                return nil
            }()
            return RawSearchItem(rid: rid, title: title, artist: artist, duration: dur)
        }
    }

    nonisolated static func parsePlayURLResponse(from data: Data) -> PlayURLInfo? {
        guard let root = decodeJSONObject(from: data),
              let payload = root["data"] as? [String: Any],
              let urlStr = payload["url"] as? String,
              let url = URL(string: urlStr.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return nil
        }
        let bitrate: Int = {
            if let n = payload["bitrate"] as? NSNumber { return n.intValue }
            if let s = payload["bitrate"] as? String, let v = Int(s) { return v }
            return 0
        }()
        let duration: TimeInterval = {
            if let n = payload["duration"] as? NSNumber { return n.doubleValue }
            if let s = payload["duration"] as? String, let v = Double(s) { return v }
            return 0
        }()
        return PlayURLInfo(url: url, bitrate: bitrate, duration: duration)
    }

    nonisolated static func decodeHTMLEntities(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private nonisolated static func decodeJSONObject(from data: Data) -> [String: Any]? {
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return obj
        }
        // Kuwo occasionally emits single-quoted JSON keys/values on legacy endpoints.
        guard let raw = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              raw.hasPrefix("{") else { return nil }
        // Escape stray control characters inside strings and retry.
        let cleaned = raw.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
        guard let retryData = cleaned.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: retryData) as? [String: Any]
    }

    // MARK: - Network Requests

    private static func fetchSearchBatch(track: Track, query: String, pageSize: Int) async -> [AudioService.AudioCandidate] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://search.kuwo.cn/r.s?client=kt&all=\(encoded)&pn=0&rn=\(pageSize)&uid=794762570&ver=kwplayer_ar_9.2.2.1&vipver=1&show_copyright_off=1&newver=1&ft=music&cluster=0&strategy=2012&encoding=utf8&rformat=json&vermerge=1&mobi=1&issubtitle=1")
        else { return [] }

        var req = AudioService.request(url: url, timeout: 6)
        req.setValue(desktopUA, forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                await AudioDiagnosticsStore.shared.recordFailure(provider: "kuwo-search", reason: "HTTP \(http.statusCode)")
                return []
            }
            let items = parseSearchResponse(from: data)
            var candidates: [AudioService.AudioCandidate] = []
            for item in items {
                let candidateID = "kuwo:\(item.rid)"
                if BlockedCandidateStore.isBlocked(candidateID) { continue }
                if let dur = item.duration, dur < 30 || dur > 900 { continue }

                let keywordNonOrig = AudioService.isLikelyNonOriginal(
                    candidateTitle: item.title,
                    expectedTitle: track.title
                )
                let artistMatched = RealAudioService.matchesExpectedArtist(
                    candidateTitle: item.title,
                    uploader: item.artist,
                    expectedArtist: track.artist
                )
                let nonOrig = keywordNonOrig || (!track.artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !artistMatched)
                var conf = RealAudioService.score(
                    candidateTitle: item.title,
                    uploader: item.artist,
                    duration: item.duration,
                    expectedTitle: track.title,
                    expectedArtist: track.artist,
                    expectedAlbum: track.album,
                    expectedDuration: track.duration
                )
                conf += AudioService.originalityAdjustment(candidateTitle: item.title, expectedTitle: track.title)
                if nonOrig && !keywordNonOrig {
                    conf -= 0.30
                }
                if nonOrig {
                    conf = min(conf, 0.45)
                }
                conf = min(1.0, max(0.0, conf))
                guard conf >= 0.18 else { continue }
                candidates.append(AudioService.AudioCandidate(
                    id: candidateID,
                    title: item.title,
                    artist: item.artist.isEmpty ? track.artist : item.artist,
                    duration: item.duration,
                    source: .kuwo,
                    confidence: conf,
                    videoID: nil,
                    neteaseSongID: nil,
                    bvid: nil,
                    kuwoRid: item.rid,
                    isLikelyNonOriginal: nonOrig
                ))
            }
            return candidates
        } catch {
            await AudioDiagnosticsStore.shared.recordFailure(provider: "kuwo-search", reason: error.localizedDescription)
            await AppLogger.shared.log(.audio, "Kuwo search error: \(error.localizedDescription)")
            return []
        }
    }

    private static func fetchPlayURL(rid: String, bitrateParam: String) async -> PlayURLInfo? {
        guard let url = URL(string: "https://mobi.kuwo.cn/mobi.s?f=web&user=0&source=kwplayer_ar_5.1.0.0_B_jiakong_vh.apk&type=convert_url_with_sign&rid=\(rid)&br=\(bitrateParam)") else {
            return nil
        }
        var req = AudioService.request(url: url, timeout: 6)
        req.setValue(desktopUA, forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                return nil
            }
            return parsePlayURLResponse(from: data)
        } catch {
            await AppLogger.shared.log(.audio, "Kuwo playurl \(rid) (\(bitrateParam)) failed: \(error.localizedDescription)")
            return nil
        }
    }
}
