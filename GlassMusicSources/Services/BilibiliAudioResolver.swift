import Foundation

// MARK: - Bilibili Full-Track Audio Resolver (SPI buvid3/4 + User SESSDATA + DASH M4A + Progressive MP4)
//
// Upgrades:
//  * Merges user-authenticated SESSDATA from Keychain when signed in (unlocks 30280 / Hi-Res streams).
//  * Prefers DASH audio-only M4A/AAC streams (`fnval=16`) — dramatically raises hit rate for songs whose
//    videos no longer expose legacy progressive `durl` MP4 (e.g. Jay Chou tracks like "屋顶").
//  * Falls back seamlessly to progressive HTML5 MP4 (`fnval=1&platform=html5`).
//  * Strictly rejects instrumentals, KTV, covers, and sped-up edits during automatic playback unless
//    explicitly requested by the track title.

/// Persistently stores user-blocked audio candidate IDs (e.g. `bili:BV1xxx`, `yt:xxxx`)
/// so remixed / pitch-shifted / wrong-song uploads are permanently skipped during future playback.
enum BlockedCandidateStore {
    private static let key = "GlassMusic.blockedAudioCandidates.v1"
    private static let maxEntries = 500

    static func all() -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
    }

    static func isBlocked(_ candidateID: String?) -> Bool {
        guard let id = candidateID?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else {
            return false
        }
        return all().contains(id)
    }

    static func block(_ candidateID: String) {
        let trimmed = candidateID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var list = UserDefaults.standard.stringArray(forKey: key) ?? []
        if !list.contains(trimmed) {
            list.append(trimmed)
            if list.count > maxEntries {
                list = Array(list.suffix(maxEntries))
            }
            UserDefaults.standard.set(list, forKey: key)
        }
    }
}

actor BilibiliCookieStore {
    static let shared = BilibiliCookieStore()
    static let sessdataKeychainKey = "GlassMusic.bilibili.sessdata"
    private var cachedAnonCookie: String?

    func invalidate() {
        cachedAnonCookie = nil
    }

    func cookieHeader() async -> String {
        let base = await anonymousCookieHeader()
        if let sess = KeychainStore.read(forKey: Self.sessdataKeychainKey),
           !sess.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let trimmed = sess.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.contains("SESSDATA=") {
                return "\(base); \(trimmed)"
            }
            return "\(base); SESSDATA=\(trimmed)"
        }
        return base
    }

    private func anonymousCookieHeader() async -> String {
        if let cachedAnonCookie { return cachedAnonCookie }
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
                cachedAnonCookie = cookie
                return cookie
            }
        } catch {
            await AppLogger.shared.log(.audio, "Bilibili SPI failed: \(error.localizedDescription)")
        }
        return "buvid3=glassmusic0000infoc"
    }
}

private actor BilibiliSearchCache {
    static let shared = BilibiliSearchCache()
    private struct Entry {
        let candidates: [AudioService.AudioCandidate]
        let savedAt: Date
    }
    private var entries: [String: Entry] = [:]
    private let ttl: TimeInterval = 60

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

enum BilibiliAudioResolver {
    static let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
    static let desktopUA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    static func searchCandidates(track: Track, query: String) async -> [AudioService.AudioCandidate] {
        let primaryQuery = ArtistNormalizer.audioSearchQuery(title: track.title, artist: track.artist)
        let effectiveQuery = primaryQuery.isEmpty ? query.trimmingCharacters(in: .whitespacesAndNewlines) : primaryQuery
        let cacheKey = "\(track.id)|\(effectiveQuery.lowercased())"
        if let cached = await BilibiliSearchCache.shared.get(cacheKey) {
            return cached
        }
        var candidates = await fetchSearchBatch(track: track, query: effectiveQuery, pageSize: 12)

        // If first pass returned no clean original candidates, try progressive fallback queries:
        // strip parenthetical aliases in both title and artist, split CJK/Latin mixed artist names,
        // and extract core song title after artist-prefixed dashes (e.g. "A/B-病变Remix (X)" -> "病变Remix").
        let hasOriginal = candidates.contains { !$0.isLikelyNonOriginal && $0.confidence >= 0.50 }
        if !hasOriginal {
            var seen = Set(candidates.map(\.id))
            let fallbackQueries = Self.fallbackSearchQueries(
                title: track.title,
                artist: track.artist,
                primaryQuery: effectiveQuery
            )
            for q in fallbackQueries {
                if candidates.contains(where: { !$0.isLikelyNonOriginal && $0.confidence >= 0.50 }) {
                    break
                }
                let extra = await fetchSearchBatch(track: track, query: q, pageSize: 12)
                for item in extra where seen.insert(item.id).inserted {
                    candidates.append(item)
                }
            }
            if !candidates.contains(where: { !$0.isLikelyNonOriginal && $0.confidence >= 0.50 }) {
                let fallbackQuery = "\(effectiveQuery) 原唱"
                let extra = await fetchSearchBatch(track: track, query: fallbackQuery, pageSize: 10)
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
            await BilibiliSearchCache.shared.set(cacheKey, candidates: sorted)
        }
        await AppLogger.shared.log(.audio, "Bilibili search '\(effectiveQuery)' -> \(sorted.count) candidates (originals: \(sorted.filter { !$0.isLikelyNonOriginal }.count))")
        return sorted
    }

    /// Strips parenthetical subtitle/translation annotations such as "リセット (重启)" -> "リセット"
    /// for fallback search when the full title yields no clean original hits on Bilibili.
    nonisolated static func stripParentheticalSubtitle(_ title: String) -> String {
        let stripped = title.replacingOccurrences(
            of: #"\s*[\(\[（【][^\)\]）】]{1,40}[\)\]）】]"#,
            with: "",
            options: .regularExpression
        )
        return stripped.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Cleans noisy artist aliases for fallback search:
    /// - "EGOIST (エゴイスト)" -> "EGOIST"
    /// - "Nicholas Teo张栋梁" -> "张栋梁" (prefer trailing CJK stage name for Bilibili)
    nonisolated static func cleanArtistForFallbackSearch(_ artist: String) -> String {
        let primary = stripParentheticalSubtitle(ArtistNormalizer.primaryArtist(from: artist))
        guard !primary.isEmpty, primary != "未知艺人" else { return "" }
        // If mixed Latin + CJK (e.g. "Nicholas Teo张栋梁"), extract the CJK portion for Bilibili search.
        let cjkParts = primary.unicodeScalars.filter {
            (0x4E00...0x9FFF).contains($0.value) || (0x3400...0x4DBF).contains($0.value)
        }
        let latinParts = primary.unicodeScalars.filter {
            ($0.value >= 0x41 && $0.value <= 0x5A) || ($0.value >= 0x61 && $0.value <= 0x7A)
        }
        if cjkParts.count >= 2 && !latinParts.isEmpty {
            return String(String.UnicodeScalarView(cjkParts))
        }
        return primary
    }

    /// Generates deduplicated progressive fallback search queries when the first exact query returns 0 hits.
    nonisolated static func fallbackSearchQueries(
        title: String,
        artist: String,
        primaryQuery: String
    ) -> [String] {
        var result: [String] = []
        var seen = Set<String>([primaryQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()])
        func appendIfNew(_ q: String) {
            let trimmed = q.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed.lowercased()).inserted else { return }
            result.append(trimmed)
        }

        let cleanTitle = ArtistNormalizer.cleanTitleForSearch(title)
        let strippedTitle = stripParentheticalSubtitle(cleanTitle)
        let cleanArtist = cleanArtistForFallbackSearch(artist)
        let rawPrimary = ArtistNormalizer.primaryArtist(from: artist)

        // 1. Stripped title + cleaned artist (e.g. "永远 EGOIST", "当你孤单你会想起谁 张栋梁")
        if !strippedTitle.isEmpty {
            if !cleanArtist.isEmpty {
                appendIfNew("\(strippedTitle) \(cleanArtist)")
            }
            if !rawPrimary.isEmpty && rawPrimary != "未知艺人" {
                appendIfNew("\(strippedTitle) \(rawPrimary)")
            }
        }

        // 2. If title has a '-' separator:
        //    - Version/variant suffixes (e.g. "为你心动 - 加速版", "Hours - 氛围版", "Butterflies. - Sped Up")
        //      put the real song title BEFORE the dash -> extract head first.
        //    - Artist-prefixed uploads (e.g. "Cubi/Fi9江澈/Younglife-病变Remix")
        //      put the song title AFTER the dash -> extract tail as secondary fallback.
        if let dashRange = strippedTitle.range(of: "-", options: .backwards) {
            let head = String(strippedTitle[..<dashRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let tail = String(strippedTitle[dashRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if head.count >= 2 {
                if !cleanArtist.isEmpty {
                    appendIfNew("\(head) \(cleanArtist)")
                }
                if !rawPrimary.isEmpty && rawPrimary != "未知艺人" {
                    appendIfNew("\(head) \(rawPrimary)")
                }
            }
            if tail.count >= 2 {
                let tailLower = tail.lowercased()
                let isPureVariantTag = ["加速版", "氛围版", "降调版", "升调版", "完整版", "原版", "live", "sped up", "speed up", "slowed", "remix", "dj版", "中英文版"].contains(where: { tailLower == $0 })
                if !isPureVariantTag {
                    if !cleanArtist.isEmpty {
                        appendIfNew("\(tail) \(cleanArtist)")
                    }
                    appendIfNew(tail)
                }
            }
        }

        // 3. Raw clean title + raw primary artist
        if !cleanTitle.isEmpty && !rawPrimary.isEmpty && rawPrimary != "未知艺人" {
            appendIfNew("\(cleanTitle) \(rawPrimary)")
        }

        // 4. Title-only last resort (for obscure artist aliases like "Fleeting Girl ミセカイ")
        if strippedTitle.count >= 2 {
            appendIfNew(strippedTitle)
        }
        return Array(result.prefix(4))
    }

    private static func fetchSearchBatch(track: Track, query: String, pageSize: Int, allowRetry: Bool = true) async -> [AudioService.AudioCandidate] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://api.bilibili.com/x/web-interface/search/type?search_type=video&keyword=\(encoded)&page=1&page_size=\(pageSize)")
        else { return [] }

        let cookie = await BilibiliCookieStore.shared.cookieHeader()
        var req = AudioService.request(url: url, timeout: 8)
        req.setValue(desktopUA, forHTTPHeaderField: "User-Agent")
        req.setValue(cookie, forHTTPHeaderField: "Cookie")
        req.setValue("https://search.bilibili.com/", forHTTPHeaderField: "Referer")

        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                if allowRetry && (http.statusCode == 412 || http.statusCode == 403) {
                    await BilibiliCookieStore.shared.invalidate()
                    return await fetchSearchBatch(track: track, query: query, pageSize: pageSize, allowRetry: false)
                }
                await AudioDiagnosticsStore.shared.recordFailure(provider: "bilibili-search", reason: "HTTP \(http.statusCode)")
                return []
            }
            let decoded = parseSearchResponse(from: data)
            if let code = decoded.code, code != 0, allowRetry {
                await BilibiliCookieStore.shared.invalidate()
                return await fetchSearchBatch(track: track, query: query, pageSize: pageSize, allowRetry: false)
            }
            let items = decoded.items
            var candidates: [AudioService.AudioCandidate] = []
            for item in items {
                guard let bvid = item.bvid, !bvid.isEmpty else { continue }
                if BlockedCandidateStore.isBlocked("bili:\(bvid)") {
                    continue
                }
                let cleanTitle = stripHTMLTags(item.title ?? "")
                let cleanDesc = stripHTMLTags(item.description ?? "")
                let cleanTag = stripHTMLTags(item.tag ?? "")
                let author = item.author ?? ""
                let dur = parseDuration(item.duration?.stringValue)
                // Filter out obviously unusable Bilibili videos (ultra-short clips, hour-long compilations/streams, paid/preview junk).
                if let dur {
                    let expectedMax = max((track.duration ?? 360) + 120, 660)
                    if dur < 45 || dur > expectedMax {
                        continue
                    }
                }
                if (item.is_pay?.boolValue ?? false) || (item.is_charge_video?.boolValue ?? false) {
                    continue
                }
                let keywordNonOrig = AudioService.isLikelyNonOriginal(candidateTitle: cleanTitle, expectedTitle: track.title)
                    || Self.isRemixedOrAlteredMetadata(
                        title: cleanTitle,
                        description: cleanDesc,
                        tag: cleanTag,
                        expectedTitle: track.title
                    )
                let artistMatched = RealAudioService.matchesExpectedArtist(
                    candidateTitle: cleanTitle,
                    uploader: author,
                    expectedArtist: track.artist
                )
                // On Bilibili (UGC platform), if the track has a known artist but neither the video title nor the uploader
                // mentions that artist, it is almost certainly an amateur cover or unrelated video.
                let nonOrig = keywordNonOrig || (!track.artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !artistMatched)
                var conf = RealAudioService.score(
                    candidateTitle: cleanTitle,
                    uploader: author,
                    duration: dur,
                    expectedTitle: track.title,
                    expectedArtist: track.artist,
                    expectedAlbum: track.album,
                    expectedDuration: track.duration
                )
                conf += AudioService.originalityAdjustment(candidateTitle: cleanTitle, expectedTitle: track.title)
                if nonOrig && !keywordNonOrig {
                    conf -= 0.30
                }
                if let dur {
                    if let expected = track.duration, expected >= 60 {
                        let diff = abs(dur - expected)
                        if diff <= 5 && !nonOrig {
                            conf += 0.12
                        } else if diff > 25 {
                            conf -= 0.38
                        } else if diff > 15 {
                            conf -= 0.25
                        } else if diff > 10 {
                            conf -= 0.14
                        }
                    } else if dur >= 105 && dur <= 450 {
                        conf += nonOrig ? 0.0 : 0.08
                    } else if dur < 50 || dur > 720 {
                        conf -= 0.28
                    }
                }
                // Hard-cap non-original/stem/surround uploads so Hi-Res/FLAC tags can never inflate them to 100%.
                if nonOrig {
                    conf = min(conf, 0.45)
                }
                conf = min(1.0, max(0.0, conf))
                guard conf >= 0.15 else { continue }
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
            return candidates
        } catch {
            await AudioDiagnosticsStore.shared.recordFailure(provider: "bilibili-search", reason: error.localizedDescription)
            await AppLogger.shared.log(.audio, "Bilibili search error: \(error.localizedDescription)")
            return []
        }
    }

    static func resolve(track: Track, query: String) async -> ResolvedAudio? {
        let candidates = await searchCandidates(track: track, query: query)
        // Hard-block instrumentals / KTV / covers / pitch-shifted remixes / low-confidence mismatches / wrong-duration compilations.
        let strictOriginals = candidates.filter { cand in
            guard !cand.isLikelyNonOriginal else { return false }
            guard cand.confidence >= 0.58 else { return false }
            if let expected = track.duration, expected >= 60, let dur = cand.duration {
                let expectedLower = track.title.lowercased()
                let isLiveExpected = expectedLower.contains("live") || expectedLower.contains("现场")
                let maxDiff: TimeInterval = isLiveExpected ? 30 : 18
                if abs(dur - expected) > maxDiff { return false }
            }
            return true
        }
        for candidate in strictOriginals.prefix(5) {
            if let bvid = candidate.bvid, let audio = await resolveBvid(bvid) {
                // resolveBvid already validated stream playability internally; skip redundant second Range GET probe.
                return audio.withCandidateMetadata(candidate)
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
            if let code = viewResp.code, code != 0 {
                await AudioDiagnosticsStore.shared.recordFailure(provider: "bilibili-view", reason: "视频不可用(\(code))")
                return nil
            }
            if viewResp.data?.rights?.pay == 1 || viewResp.data?.is_charge_video?.boolValue == true || (viewResp.data?.state ?? 0) < 0 {
                await AudioDiagnosticsStore.shared.recordFailure(provider: "bilibili-view", reason: "充电/付费或下架视频已跳过(\(bvid))")
                return nil
            }
            guard let cid = viewResp.data?.cid else {
                await AudioDiagnosticsStore.shared.recordFailure(provider: "bilibili-view", reason: "missing cid for \(bvid)")
                return nil
            }

            // Step 2A: Prefer progressive HTML5 MP4 stream (`durl`) first — 100% native AVPlayer direct stream
            // with zero proxy overhead and instant seek.
            if let progressiveAudio = await fetchProgressiveAudio(bvid: bvid, cid: cid, cookie: cookie) {
                return progressiveAudio
            }

            // Step 2B: Fallback to DASH pure audio stream (M4A/AAC, 30280=192kbps -> 30232=132kbps -> 30216=64kbps),
            // played via `BilibiliDashAssetLoader` (`AVAssetResourceLoaderDelegate`) so AVPlayer accepts `.m4s` natively.
            if let dashAudio = await fetchDashAudio(bvid: bvid, cid: cid, cookie: cookie) {
                return dashAudio
            }

            await AudioDiagnosticsStore.shared.recordFailure(provider: "bilibili-playurl", reason: "empty durl & dash for \(bvid)")
            return nil
        } catch {
            await AudioDiagnosticsStore.shared.recordFailure(provider: "bilibili", reason: error.localizedDescription)
            await AppLogger.shared.log(.audio, "Bilibili resolve \(bvid) failed: \(error.localizedDescription)")
            return nil
        }
    }

    private static func fetchProgressiveAudio(bvid: String, cid: Int, cookie: String) async -> ResolvedAudio? {
        guard let playURL = URL(string: "https://api.bilibili.com/x/player/playurl?bvid=\(bvid)&cid=\(cid)&qn=64&fnval=1&platform=html5&high_quality=1") else {
            return nil
        }
        var playReq = AudioService.request(url: playURL, timeout: 8)
        playReq.setValue(desktopUA, forHTTPHeaderField: "User-Agent")
        playReq.setValue(cookie, forHTTPHeaderField: "Cookie")
        playReq.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")

        do {
            let (playData, _) = try await URLSession.shared.data(for: playReq)
            let playResp = try JSONDecoder().decode(BiliPlayURLResponse.self, from: playData)
            if playResp.data?.is_preview == 1 {
                await AudioDiagnosticsStore.shared.recordFailure(provider: "bilibili-playurl", reason: "试听片段已跳过(\(bvid))")
                return nil
            }
            guard let streamStr = playResp.data?.durl?.first?.url,
                  let streamURL = URL(string: streamStr) else {
                return nil
            }
            let detail = "bili:\(bvid)"
            let resolved = ResolvedAudio(
                url: streamURL,
                source: .bilibili,
                format: .aacMP4,
                providerDetail: detail,
                headers: [
                    "Referer": "https://www.bilibili.com/",
                    "User-Agent": userAgent,
                ]
            )
            let verdict = await AudioService.probePlayable(resolved, expectedDuration: nil)
            if verdict.isValid {
                await AudioDiagnosticsStore.shared.recordSuccess(provider: detail)
                await AppLogger.shared.log(.audio, "Bilibili resolved progressive \(detail)")
                return resolved
            }
        } catch {
            await AppLogger.shared.log(.audio, "Bilibili progressive fetch \(bvid) failed: \(error.localizedDescription)")
        }
        return nil
    }

    private static func fetchDashAudio(bvid: String, cid: Int, cookie: String) async -> ResolvedAudio? {
        guard let url = URL(string: "https://api.bilibili.com/x/player/playurl?bvid=\(bvid)&cid=\(cid)&qn=80&fnval=16&fnver=0&fourk=1") else {
            return nil
        }
        var req = AudioService.request(url: url, timeout: 8)
        req.setValue(desktopUA, forHTTPHeaderField: "User-Agent")
        req.setValue(cookie, forHTTPHeaderField: "Cookie")
        req.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")

        do {
            let (data, _) = try await URLSession.shared.data(for: req)
            let resp = try JSONDecoder().decode(BiliPlayURLResponse.self, from: data)
            if resp.data?.is_preview == 1 {
                return nil
            }
            let audios = resp.data?.dash?.audio ?? []
            // Strictly prefer native AVPlayer-playable AAC/MP4A streams (30280 / 30232 / 30216),
            // excluding Dolby EC-3 (30250) and FLAC (30251) which can play silently or fail on AVPlayer.
            let standardAACIDs: Set<Int> = [30280, 30232, 30216]
            let playable = audios
                .filter { item in
                    let id = item.id ?? 0
                    if id == 30250 || id == 30251 { return false }
                    let codecs = (item.codecs ?? "").lowercased()
                    if !codecs.isEmpty {
                        return codecs.contains("mp4a")
                    }
                    let mime = (item.mimeType ?? "").lowercased()
                    return standardAACIDs.contains(id) || mime.contains("audio/mp4")
                }
                .sorted { lhs, rhs in
                    let lStd = standardAACIDs.contains(lhs.id ?? 0)
                    let rStd = standardAACIDs.contains(rhs.id ?? 0)
                    if lStd != rStd { return lStd }
                    return (lhs.bandwidth ?? lhs.id ?? 0) > (rhs.bandwidth ?? rhs.id ?? 0)
                }

            for item in playable {
                let candidateURLs = ([item.baseUrl, item.base_url] + (item.backupUrl ?? []) + (item.backup_url ?? []))
                    .compactMap { $0 }
                    .compactMap { URL(string: $0) }
                for urlCandidate in candidateURLs.prefix(3) {
                    let detail = "bili-dash:\(bvid)"
                    let resolved = ResolvedAudio(
                        url: urlCandidate,
                        source: .bilibili,
                        format: .aacMP4,
                        providerDetail: detail,
                        headers: [
                            "Referer": "https://www.bilibili.com/",
                            "User-Agent": desktopUA,
                        ]
                    )
                    let verdict = await AudioService.probePlayable(resolved, expectedDuration: nil)
                    if verdict.isValid {
                        await AudioDiagnosticsStore.shared.recordSuccess(provider: detail)
                        await AppLogger.shared.log(.audio, "Bilibili resolved DASH audio \(detail) id=\(item.id ?? 0)")
                        return resolved
                    }
                }
            }
        } catch {
            await AppLogger.shared.log(.audio, "Bilibili DASH fetch \(bvid) failed: \(error.localizedDescription)")
        }
        return nil
    }

    private static func parseSearchResponse(from data: Data) -> (code: Int?, items: [BiliSearchItem]) {
        if let decoded = try? JSONDecoder().decode(BiliSearchResponse.self, from: data) {
            return (decoded.code, decoded.data?.result ?? [])
        }
        // Fault-tolerant fallback when Bilibili returns non-standard field types or `data: null / []` under risk control.
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return (nil, [])
        }
        let code = root["code"] as? Int
        guard let dataDict = root["data"] as? [String: Any],
              let rawResults = dataDict["result"] as? [[String: Any]] else {
            return (code, [])
        }
        let items: [BiliSearchItem] = rawResults.compactMap { dict in
            guard let bvid = dict["bvid"] as? String, !bvid.isEmpty else { return nil }
            let title = dict["title"] as? String
            let author = dict["author"] as? String
            let description = dict["description"] as? String
            let tag = dict["tag"] as? String
            let durStr: String? = (dict["duration"] as? String) ?? (dict["duration"] as? Int).map { String($0) }
            let payVal = (dict["is_pay"] as? Int) ?? ((dict["is_pay"] as? Bool) == true ? 1 : 0)
            let chargeVal = (dict["is_charge_video"] as? Bool) ?? ((dict["is_charge_video"] as? Int) == 1)
            return BiliSearchItem(
                bvid: bvid,
                title: title,
                author: author,
                description: description,
                tag: tag,
                duration: durStr.map { FlexibleString(stringValue: $0) },
                is_pay: FlexibleBool(boolValue: payVal != 0),
                is_charge_video: FlexibleBool(boolValue: chargeVal)
            )
        }
        return (code, items)
    }

    /// Detects Bilibili UGC pitch-shifted / speed-altered / reverb / DJ / remix / AI cover uploads
    /// by inspecting both title and video description/tags (unless the expected track title itself asks for that variant).
    nonisolated static func isRemixedOrAlteredMetadata(
        title: String,
        description: String,
        tag: String,
        expectedTitle: String
    ) -> Bool {
        let expectedLower = expectedTitle.lowercased()
        let combined = "\(title) \(description) \(tag)".lowercased()
        let remixKeywords = [
            "升调", "降调", "升key", "降key", "变速", "加速版", "减速版",
            "0.8x", "0.85x", "0.9x", "1.1x", "1.2x", "1.25x", "1.5x",
            "sped up", "speed up", "slowed", "reverb", "nightcore",
            "3d环绕", "8d环绕", "8d音频", "全景环绕", "dj版", "dj热播",
            "混剪", "踩点", "鬼畜", "ai翻唱", "ai演唱", "电音版", "慢摇"
        ]
        for kw in remixKeywords {
            if combined.contains(kw) && !expectedLower.contains(kw) {
                return true
            }
        }
        return false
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
    var code: Int?
    var data: DataObj?
}

private struct FlexibleBool: Decodable {
    let boolValue: Bool
    init(boolValue: Bool) {
        self.boolValue = boolValue
    }
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let b = try? container.decode(Bool.self) {
            self.boolValue = b
        } else if let i = try? container.decode(Int.self) {
            self.boolValue = i != 0
        } else if let s = try? container.decode(String.self) {
            self.boolValue = s == "1" || s.lowercased() == "true"
        } else {
            self.boolValue = false
        }
    }
}

private struct FlexibleString: Decodable {
    let stringValue: String
    init(stringValue: String) {
        self.stringValue = stringValue
    }
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let s = try? container.decode(String.self) {
            self.stringValue = s
        } else if let i = try? container.decode(Int.self) {
            self.stringValue = String(i)
        } else if let d = try? container.decode(Double.self) {
            self.stringValue = String(Int(d))
        } else {
            self.stringValue = ""
        }
    }
}

private struct BiliSearchItem: Decodable {
    var bvid: String?
    var title: String?
    var author: String?
    var description: String?
    var tag: String?
    var duration: FlexibleString?
    var is_pay: FlexibleBool?
    var is_charge_video: FlexibleBool?
}

private struct BiliViewResponse: Decodable {
    struct RightsObj: Decodable {
        var pay: Int?
    }
    struct DataObj: Decodable {
        var cid: Int?
        var state: Int?
        var is_charge_video: FlexibleBool?
        var rights: RightsObj?
    }
    var code: Int?
    var data: DataObj?
}

private struct BiliPlayURLResponse: Decodable {
    struct DurlItem: Decodable {
        var url: String?
    }
    struct DashAudioItem: Decodable {
        var id: Int?
        var baseUrl: String?
        var base_url: String?
        var backupUrl: [String]?
        var backup_url: [String]?
        var bandwidth: Int?
        var mimeType: String?
        var codecs: String?
    }
    struct DashObj: Decodable {
        var audio: [DashAudioItem]?
    }
    struct DataObj: Decodable {
        var is_preview: Int?
        var durl: [DurlItem]?
        var dash: DashObj?
    }
    var code: Int?
    var data: DataObj?
}
