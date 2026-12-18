import Foundation

// MARK: - Bilibili Full-Track Audio Resolver (SPI buvid3/4 + Search + Progressive MP4/AAC)
//
// Live-verified 2026-12-18:
//  * /x/frontend/finger/spi issues anonymous buvid3/buvid4 cookies without login.
//  * /x/web-interface/search/type returns full-length music videos (Chinese & English).
//  * /x/player/playurl?fnval=1&platform=html5&high_quality=1 returns a progressive
//    ftypisom MP4/AAC URL (HTTP 206 Range supported) that iOS AVPlayer plays natively.

actor BilibiliCookieStore {
    static let shared = BilibiliCookieStore()
    private var cachedCookie: String?

    func cookieHeader() async -> String {
        if let cachedCookie { return cachedCookie }
        guard let url = URL(string: "https://api.bilibili.com/x/frontend/finger/spi") else {
            return "buvid3=glassmusic0000infoc"
        }
        var req = AudioService.request(url: url, timeout: 6)
        req.setValue(BilibiliAudioResolver.userAgent, forHTTPHeaderField: "User-Agent")
        do {
            let (data, _) = try await URLSession.shared.data(for: req)
            let resp = try JSONDecoder().decode(BiliSPIResponse.self, from: data)
            if let b3 = resp.data?.b_3, !b3.isEmpty {
                let b4 = resp.data?.b_4 ?? ""
                let cookie = b4.isEmpty ? "buvid3=\(b3)" : "buvid3=\(b3); buvid4=\(b4)"
                cachedCookie = cookie
                return cookie
            }
        } catch {
            await AppLogger.shared.log(.audio, "Bilibili SPI failed: \(error.localizedDescription)")
        }
        return "buvid3=glassmusic0000infoc"
    }
}

enum BilibiliAudioResolver {
    static let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
    static let desktopUA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    static func searchCandidates(track: Track, query: String) async -> [AudioService.AudioCandidate] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://api.bilibili.com/x/web-interface/search/type?search_type=video&keyword=\(encoded)&page=1&page_size=6")
        else { return [] }

        let cookie = await BilibiliCookieStore.shared.cookieHeader()
        var req = AudioService.request(url: url, timeout: 8)
        req.setValue(desktopUA, forHTTPHeaderField: "User-Agent")
        req.setValue(cookie, forHTTPHeaderField: "Cookie")
        req.setValue("https://search.bilibili.com/", forHTTPHeaderField: "Referer")

        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                await AudioDiagnosticsStore.shared.recordFailure(provider: "bilibili-search", reason: "HTTP \(http.statusCode)")
                return []
            }
            let decoded = try JSONDecoder().decode(BiliSearchResponse.self, from: data)
            let items = decoded.data?.result ?? []
            var candidates: [AudioService.AudioCandidate] = []
            for item in items {
                guard let bvid = item.bvid, !bvid.isEmpty else { continue }
                let cleanTitle = stripHTMLTags(item.title ?? "")
                let author = item.author ?? ""
                let dur = parseDuration(item.duration)
                // Prefer full-length original songs; strongly penalize covers, instrumentals, reactions, and duration mismatches.
                let nonOrig = AudioService.isLikelyNonOriginal(candidateTitle: cleanTitle, expectedTitle: track.title)
                var conf = RealAudioService.scoreQueryMatch(
                    candidateTitle: cleanTitle,
                    uploader: author,
                    duration: dur,
                    rawQuery: trimmed,
                    expectedDuration: track.duration
                )
                conf += AudioService.originalityAdjustment(candidateTitle: cleanTitle, expectedTitle: track.title)
                if let dur {
                    if let expected = track.duration, expected >= 60 {
                        let diff = abs(dur - expected)
                        if diff <= 12 {
                            conf += 0.18
                        } else if diff > 35 {
                            conf -= 0.25
                        }
                    } else if dur >= 90 && dur <= 480 {
                        conf += 0.12
                    } else if dur < 45 || dur > 900 {
                        conf -= 0.25
                    }
                }
                conf = min(1.0, max(0.05, conf))
                candidates.append(AudioService.AudioCandidate(
                    id: "bili:\(bvid)",
                    title: cleanTitle.isEmpty ? track.title : cleanTitle,
                    artist: author.isEmpty ? track.artist : author,
                    duration: dur,
                    source: .bilibili,
                    confidence: conf,
                    videoID: nil,
                    neteaseSongID: nil,
                    bvid: bvid,
                    isLikelyNonOriginal: nonOrig
                ))
            }
            let sorted = candidates.sorted { lhs, rhs in
                if lhs.isLikelyNonOriginal != rhs.isLikelyNonOriginal {
                    return !lhs.isLikelyNonOriginal
                }
                return lhs.confidence > rhs.confidence
            }
            await AppLogger.shared.log(.audio, "Bilibili search '\(trimmed)' -> \(sorted.count) candidates")
            return sorted
        } catch {
            await AudioDiagnosticsStore.shared.recordFailure(provider: "bilibili-search", reason: error.localizedDescription)
            await AppLogger.shared.log(.audio, "Bilibili search error: \(error.localizedDescription)")
            return []
        }
    }

    static func resolve(track: Track, query: String) async -> ResolvedAudio? {
        let candidates = await searchCandidates(track: track, query: query)
        for candidate in candidates.prefix(4) {
            if let bvid = candidate.bvid, let audio = await resolveBvid(bvid) {
                let verdict = await AudioService.probePlayable(audio, expectedDuration: track.duration)
                if verdict.isValid {
                    return audio
                }
                await AudioDiagnosticsStore.shared.recordFailure(provider: "bilibili:\(bvid)", reason: verdict.reason)
            }
        }
        return nil
    }

    static func resolveBvid(_ bvid: String) async -> ResolvedAudio? {
        let cookie = await BilibiliCookieStore.shared.cookieHeader()
        // Step 1: fetch cid
        guard let viewURL = URL(string: "https://api.bilibili.com/x/web-interface/view?bvid=\(bvid)") else { return nil }
        var viewReq = AudioService.request(url: viewURL, timeout: 8)
        viewReq.setValue(desktopUA, forHTTPHeaderField: "User-Agent")
        viewReq.setValue(cookie, forHTTPHeaderField: "Cookie")

        do {
            let (viewData, _) = try await URLSession.shared.data(for: viewReq)
            let viewResp = try JSONDecoder().decode(BiliViewResponse.self, from: viewData)
            guard let cid = viewResp.data?.cid else {
                await AudioDiagnosticsStore.shared.recordFailure(provider: "bilibili-view", reason: "missing cid for \(bvid)")
                return nil
            }

            // Step 2: fetch progressive HTML5 MP4 stream (AVPlayer native)
            guard let playURL = URL(string: "https://api.bilibili.com/x/player/playurl?bvid=\(bvid)&cid=\(cid)&qn=64&fnval=1&platform=html5&high_quality=1") else {
                return nil
            }
            var playReq = AudioService.request(url: playURL, timeout: 8)
            playReq.setValue(desktopUA, forHTTPHeaderField: "User-Agent")
            playReq.setValue(cookie, forHTTPHeaderField: "Cookie")
            playReq.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")

            let (playData, _) = try await URLSession.shared.data(for: playReq)
            let playResp = try JSONDecoder().decode(BiliPlayURLResponse.self, from: playData)
            guard let streamStr = playResp.data?.durl?.first?.url,
                  let streamURL = URL(string: streamStr)
            else {
                await AudioDiagnosticsStore.shared.recordFailure(provider: "bilibili-playurl", reason: "empty durl for \(bvid)")
                return nil
            }

            let detail = "bili:\(bvid)"
            await AudioDiagnosticsStore.shared.recordSuccess(provider: detail)
            await AppLogger.shared.log(.audio, "Bilibili resolved \(detail)")
            return ResolvedAudio(
                url: streamURL,
                source: .bilibili,
                format: .aacMP4,
                providerDetail: detail,
                headers: [
                    "Referer": "https://www.bilibili.com/",
                    "User-Agent": userAgent,
                ]
            )
        } catch {
            await AudioDiagnosticsStore.shared.recordFailure(provider: "bilibili", reason: error.localizedDescription)
            await AppLogger.shared.log(.audio, "Bilibili resolve \(bvid) failed: \(error.localizedDescription)")
            return nil
        }
    }

    private static func stripHTMLTags(_ text: String) -> String {
        text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Parses "4:05" or "1:02:10" into seconds.
    private static func parseDuration(_ raw: String?) -> TimeInterval? {
        guard let raw, !raw.isEmpty else { return nil }
        let parts = raw.split(separator: ":").compactMap { Double($0) }
        if parts.count == 2 { return parts[0] * 60 + parts[1] }
        if parts.count == 3 { return parts[0] * 3600 + parts[1] * 60 + parts[2] }
        return nil
    }
}

private struct BiliSPIResponse: Decodable {
    struct DataObj: Decodable {
        var b_3: String?
        var b_4: String?
    }
    var data: DataObj?
}

private struct BiliSearchResponse: Decodable {
    struct DataObj: Decodable {
        var result: [BiliSearchItem]?
    }
    var data: DataObj?
}

private struct BiliSearchItem: Decodable {
    var bvid: String?
    var title: String?
    var author: String?
    var duration: String?
}

private struct BiliViewResponse: Decodable {
    struct DataObj: Decodable {
        var cid: Int?
    }
    var data: DataObj?
}

private struct BiliPlayURLResponse: Decodable {
    struct DurlItem: Decodable {
        var url: String?
    }
    struct DataObj: Decodable {
        var durl: [DurlItem]?
    }
    var data: DataObj?
}
