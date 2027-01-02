import Foundation

// MARK: - Multi-source Lyrics (NetEase bilingual YRC/LRC + LRCLIB + scored matching + T2S)

struct LyricsSearchOption: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let artist: String
    let sourceName: String
    let lines: [LyricLine]
    let isSynced: Bool
    let hasTranslation: Bool
    var duration: TimeInterval? = nil
}

// MARK: - Automatic Lyric Sync & Drift Detection

struct LyricSyncReport: Equatable, Sendable {
    let isSuspicious: Bool
    let driftSeconds: TimeInterval?
    let reason: String?
    var recommendedAutoOffset: TimeInterval? = nil

    static let ok = LyricSyncReport(isSuspicious: false, driftSeconds: nil, reason: nil, recommendedAutoOffset: nil)
}

enum LyricSyncDetector {
    /// Checks whether lyric timing likely drifts from the playing audio using duration & end-timestamp signals.
    /// Allows normal mastering/fade-out/outro differences when all lyric lines still fit inside the audio.
    static func analyze(lines: [LyricLine], audioDuration: TimeInterval?, lyricSourceDuration: TimeInterval?) -> LyricSyncReport {
        guard !lines.isEmpty else { return .ok }
        if let audioDur = audioDuration, audioDur >= 30,
           let lastTime = lines.map(\.time).filter({ $0 >= 0 }).max(),
           lastTime > audioDur + 5.0 {
            let over = lastTime - audioDur
            let overInt = Int(over.rounded())
            let suggested = min(max((over * 2).rounded() / 2.0, 1.0), 12.0)
            return LyricSyncReport(
                isSuspicious: true,
                driftSeconds: -over,
                reason: "歌词末尾超出音频 \(overInt)s，可能匹配到其他版本",
                recommendedAutoOffset: suggested
            )
        }
        if let audioDur = audioDuration, audioDur >= 30,
           let sourceDur = lyricSourceDuration, sourceDur >= 30 {
            let diff = audioDur - sourceDur
            if diff > 20.0 {
                let absSec = Int(abs(diff).rounded())
                let suggested: TimeInterval? = diff <= 28.0
                    ? -min(max((diff * 2).rounded() / 2.0, 1.0), 12.0)
                    : nil
                return LyricSyncReport(
                    isSuspicious: true,
                    driftSeconds: diff,
                    reason: "当前音源比歌词版本长约 \(absSec)s（可能含 MV 前奏/片尾）",
                    recommendedAutoOffset: suggested
                )
            }
            if diff < -30.0 {
                let absSec = Int(abs(diff).rounded())
                return LyricSyncReport(
                    isSuspicious: true,
                    driftSeconds: diff,
                    reason: "当前音源比歌词版本短约 \(absSec)s（可能是剪辑/电台版）",
                    recommendedAutoOffset: nil
                )
            }
        }
        return .ok
    }

    /// Rejects corrupted YRC word-synced payloads whose timestamps are all zero or non-monotonic.
    static func isValidSyncedLines(_ lines: [LyricLine], expectedDuration: TimeInterval?) -> Bool {
        let times = lines.map(\.time).filter { $0 >= 0 }
        guard times.count >= 2 else { return false }
        let uniqueCount = Set(times.map { Int($0 * 10) }).count
        guard uniqueCount >= 2 else { return false }
        if let dur = expectedDuration, dur >= 30, let maxTime = times.max(), maxTime > dur + 30 {
            return false
        }
        return true
    }

    /// Detects mislabeled lyric payloads whose opening header line declares a completely different
    /// "Artist - Title" (e.g. "宇桐非 - 没有你我哪都不想去" returned while playing "淡淡的歌 - 许飞").
    static func isMismatchedHeader(_ lines: [LyricLine], expectedTitle: String, expectedArtist: String) -> Bool {
        let expTitle = ArtistNormalizer.toSimplifiedChinese(ArtistNormalizer.cleanTitleForSearch(expectedTitle))
            .lowercased()
            .filter { $0.isLetter || $0.isNumber }
        let expArtist = ArtistNormalizer.toSimplifiedChinese(ArtistNormalizer.primaryArtist(from: expectedArtist))
            .lowercased()
            .filter { $0.isLetter || $0.isNumber }
        guard !expTitle.isEmpty else { return false }

        let separators = [" - ", " – ", " — ", "－"]
        for line in lines.prefix(3) {
            let trimmed = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.count <= 48 else { continue }
            for sep in separators {
                let parts = trimmed.components(separatedBy: sep)
                guard parts.count == 2 else { continue }
                let left = ArtistNormalizer.toSimplifiedChinese(parts[0]).lowercased().filter { $0.isLetter || $0.isNumber }
                let right = ArtistNormalizer.toSimplifiedChinese(parts[1]).lowercased().filter { $0.isLetter || $0.isNumber }
                guard left.count >= 2, right.count >= 2 else { continue }
                // Skip standard lyric metadata credits.
                if ["作词", "作曲", "编曲", "演唱", "制作", "混音", "歌词", "词", "曲", "by"].contains(where: { left.contains($0) }) {
                    continue
                }
                let titleMatches = left.contains(expTitle) || expTitle.contains(left) || right.contains(expTitle) || expTitle.contains(right)
                let artistMatches = expArtist.isEmpty || left.contains(expArtist) || expArtist.contains(left) || right.contains(expArtist) || expArtist.contains(right)
                if !titleMatches && !artistMatches {
                    return true
                }
            }
        }
        return false
    }
}

/// Remembers the user's manually chosen lyric source per track (capped LRU in UserDefaults)
/// so subsequent plays auto-prefer their verified version without repeating manual searches.
enum PreferredLyricsStore {
    struct Entry: Codable, Equatable, Sendable {
        let sourceName: String
        let duration: TimeInterval?
    }

    private static let storageKey = "GlassMusic.preferredLyricsSourceByTrack"

    nonisolated static func preferredSource(for trackID: String) -> Entry? {
        guard !trackID.isEmpty,
              let data = UserDefaults.standard.data(forKey: storageKey),
              let map = try? JSONDecoder().decode([String: Entry].self, from: data) else {
            return nil
        }
        return map[trackID]
    }

    nonisolated static func remember(sourceName: String, duration: TimeInterval?, for trackID: String) {
        guard !trackID.isEmpty, !sourceName.isEmpty else { return }
        var map: [String: Entry] = {
            guard let data = UserDefaults.standard.data(forKey: storageKey),
                  let decoded = try? JSONDecoder().decode([String: Entry].self, from: data) else {
                return [:]
            }
            return decoded
        }()
        map[trackID] = Entry(sourceName: sourceName, duration: duration)
        if map.count > 240 {
            map = Dictionary(uniqueKeysWithValues: Array(map.suffix(180)))
        }
        if let encoded = try? JSONEncoder().encode(map) {
            UserDefaults.standard.set(encoded, forKey: storageKey)
        }
    }
}

enum LyricsService {
    struct Result: Sendable {
        var lines: [LyricLine]
        var isSynced: Bool
        var sourceName: String = "LRCLIB"
        var hasTranslation: Bool = false
        var sourceDuration: TimeInterval? = nil

        var hasWordTiming: Bool {
            lines.contains { !$0.words.isEmpty }
        }
    }

    /// Unified multi-source lyric quality scorer inspired by BetterLyrics / AMLL / LDDC / SPlayer:
    /// ranks candidates by sync validity, word-by-word karaoke timing, duration alignment,
    /// translation richness, line density, and user manual preference memory.
    nonisolated static func qualityScore(
        for result: Result,
        expectedDuration: TimeInterval?,
        prefersTranslation: Bool,
        preferredSource: PreferredLyricsStore.Entry? = nil
    ) -> Double {
        guard !result.lines.isEmpty else { return -1_000 }
        var score: Double = result.isSynced ? 40.0 : 5.0

        if result.hasWordTiming {
            score += 24.0
        }
        if result.hasTranslation {
            score += prefersTranslation ? 18.0 : 10.0
        }
        if result.lines.count >= 8 {
            score += 6.0
        } else if result.lines.count < 4 {
            score -= 12.0
        }

        // Duration alignment & overflow penalty
        if let expected = expectedDuration, expected >= 30 {
            if let lastTime = result.lines.map(\.time).filter({ $0 >= 0 }).max(),
               lastTime > expected + 5.0 {
                score -= 32.0
            }
            if let srcDur = result.sourceDuration, srcDur >= 30 {
                let diff = abs(srcDur - expected)
                if diff <= 2.5 {
                    score += 26.0
                } else if diff <= 6.0 {
                    score += 18.0
                } else if diff <= 12.0 {
                    score += 8.0
                } else if diff > 20.0 {
                    score -= 24.0
                }
            }
        }

        // Prefer user's remembered source choice if previously hand-picked for this track
        if let pref = preferredSource {
            let srcLower = result.sourceName.lowercased()
            let prefLower = pref.sourceName.lowercased()
            if srcLower == prefLower || srcLower.contains(prefLower) || prefLower.contains(srcLower) {
                score += 34.0
            }
            if let prefDur = pref.duration, let srcDur = result.sourceDuration, abs(prefDur - srcDur) <= 3.0 {
                score += 8.0
            }
        }

        return score
    }

    /// Selects the highest-scoring lyric candidate and cross-enriches translations when a word-timed
    /// winner lacks translation while another aligned synced candidate carries bilingual lines.
    nonisolated static func selectBestAndEnrich(
        candidates: [Result],
        expectedDuration: TimeInterval?,
        prefersTranslation: Bool,
        preferredSource: PreferredLyricsStore.Entry? = nil
    ) -> Result? {
        let valid = candidates.filter { !$0.lines.isEmpty }
        guard !valid.isEmpty else { return nil }

        let ranked = valid.sorted { lhs, rhs in
            qualityScore(for: lhs, expectedDuration: expectedDuration, prefersTranslation: prefersTranslation, preferredSource: preferredSource)
                > qualityScore(for: rhs, expectedDuration: expectedDuration, prefersTranslation: prefersTranslation, preferredSource: preferredSource)
        }
        var best = ranked[0]

        if best.isSynced, !best.hasTranslation {
            if let donor = ranked.dropFirst().first(where: { cand in
                guard cand.isSynced, cand.hasTranslation else { return false }
                if let bDur = best.sourceDuration, let dDur = cand.sourceDuration, abs(bDur - dDur) > 10.0 {
                    return false
                }
                return true
            }) {
                let merged = mergeTranslations(into: best.lines, from: donor.lines)
                let injectedCount = merged.filter { ($0.translation ?? "").isEmpty == false }.count
                if injectedCount >= max(2, best.lines.count / 6) {
                    best.lines = merged
                    best.hasTranslation = true
                    if !best.sourceName.contains("翻译") {
                        best.sourceName = "\(best.sourceName) + \(donor.sourceName)翻译"
                    }
                }
            }
        }
        return best
    }

    static func fetch(for track: Track) async -> Result {
        let preferredSource = PreferredLyricsStore.preferredSource(for: track.id)

        // 0. Coda-style plugin lyrics@1 priority: query enabled catalog extensions first.
        var collectedCandidates: [Result] = []
        if let extLyric = await GlassExtensionCatalogRegistry.shared.fetchLyrics(track: track) {
            var lines = LyricParser.parse(extLyric.lrc)
            var isSynced = !lines.isEmpty && LyricSyncDetector.isValidSyncedLines(lines, expectedDuration: track.duration)
            if !isSynced {
                lines = LyricParser.parsePlain(extLyric.lrc)
                isSynced = false
            }
            if !lines.isEmpty && !LyricSyncDetector.isMismatchedHeader(lines, expectedTitle: track.title, expectedArtist: track.artist) {
                var hasTranslation = false
                if let transRaw = extLyric.translatedLrc, !transRaw.isEmpty {
                    let transLines = LyricParser.parse(transRaw)
                    if !transLines.isEmpty {
                        lines = mergeTranslations(into: lines, from: transLines)
                        hasTranslation = true
                    }
                }
                let srcLabel = "插件 · \(extLyric.sourceID)"
                let result = Result(
                    lines: lines,
                    isSynced: isSynced,
                    sourceName: srcLabel,
                    hasTranslation: hasTranslation
                )
                if result.hasWordTiming && (hasTranslation || preferredSource == nil) {
                    await AppLogger.shared.log(.lyrics, "Extension word-timed lyric hit [\(srcLabel)] for '\(track.title)' (trans=\(hasTranslation))")
                    return convertForDisplay(result)
                }
                collectedCandidates.append(result)
            }
        }

        let cleanTitle = ArtistNormalizer.toSimplifiedChinese(ArtistNormalizer.cleanTitleForSearch(track.title))
        let primaryArtist = ArtistNormalizer.primaryArtist(from: track.artist)
        let isCJK = containsCJK(cleanTitle) || containsCJK(primaryArtist)
        let prefersTranslation = !isCJK
        let allowOverseas = NetworkRegionDetector.canUseOverseas

        // 1. Concurrent multi-source race & unified quality ranking (AMLL-TTML + NetEase + QQMusic + LRCLIB)
        async let amllTask = fetchFromAMLL(track: track)
        async let neteaseTask = fetchBestFromNetEase(title: cleanTitle, artist: primaryArtist, expectedDuration: track.duration)
        async let qqTask = fetchBestFromQQMusic(title: cleanTitle, artist: primaryArtist, expectedDuration: track.duration)
        async let lrcTask: Result? = allowOverseas
            ? fetchFromLRCLIB(track: track, cleanTitle: cleanTitle, cleanArtist: primaryArtist)
            : nil

        if let amll = await amllTask, !amll.lines.isEmpty {
            collectedCandidates.append(amll)
        }
        if let netease = await neteaseTask, !netease.lines.isEmpty {
            collectedCandidates.append(netease)
        }
        if let qq = await qqTask, !qq.lines.isEmpty {
            collectedCandidates.append(qq)
        }
        if let lrc = await lrcTask, !lrc.lines.isEmpty {
            collectedCandidates.append(lrc)
        }

        if let winner = selectBestAndEnrich(
            candidates: collectedCandidates,
            expectedDuration: track.duration,
            prefersTranslation: prefersTranslation,
            preferredSource: preferredSource
        ) {
            await AppLogger.shared.log(
                .lyrics,
                "Multi-source winner [\(winner.sourceName)] for '\(cleanTitle)' (candidates=\(collectedCandidates.count), word=\(winner.hasWordTiming), trans=\(winner.hasTranslation))"
            )
            return convertForDisplay(winner)
        }

        // 2. Fallback: if title contains subtitle suffix like "来生戏 - 游戏《无间梦境》主题曲", strip suffix and retry concurrently.
        let strippedSubtitle = stripSubtitleSuffix(cleanTitle)
        if !strippedSubtitle.isEmpty, strippedSubtitle.lowercased() != cleanTitle.lowercased() {
            async let strippedNetease = fetchBestFromNetEase(title: strippedSubtitle, artist: primaryArtist, expectedDuration: track.duration)
            async let strippedQQ = fetchBestFromQQMusic(title: strippedSubtitle, artist: primaryArtist, expectedDuration: track.duration)
            async let strippedLrc: Result? = allowOverseas
                ? fetchFromLRCLIB(track: track, cleanTitle: strippedSubtitle, cleanArtist: primaryArtist)
                : nil

            var strippedCandidates: [Result] = []
            if let n = await strippedNetease, !n.lines.isEmpty { strippedCandidates.append(n) }
            if let q = await strippedQQ, !q.lines.isEmpty { strippedCandidates.append(q) }
            if let l = await strippedLrc, !l.lines.isEmpty { strippedCandidates.append(l) }

            if let winner = selectBestAndEnrich(
                candidates: strippedCandidates,
                expectedDuration: track.duration,
                prefersTranslation: prefersTranslation,
                preferredSource: preferredSource
            ) {
                await AppLogger.shared.log(.lyrics, "Stripped-title winner [\(winner.sourceName)] for '\(strippedSubtitle)' (word=\(winner.hasWordTiming), trans=\(winner.hasTranslation))")
                return convertForDisplay(winner)
            }
        }

        await AppLogger.shared.log(.lyrics, "No lyrics found for '\(cleanTitle)'")
        return Result(lines: [], isSynced: false, sourceName: "无", hasTranslation: false)
    }

    private static func stripSubtitleSuffix(_ title: String) -> String {
        var s = title
        for sep in [" - ", " – ", " — ", "－", " (", "（", "《"] {
            if let range = s.range(of: sep), range.lowerBound > s.startIndex {
                let candidate = String(s[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                if candidate.count >= 2 {
                    s = candidate
                }
            }
        }
        return s
    }

    /// Manual search for user-triggered lyrics switching (NetEase + QQ Music + LRCLIB, ranked by title relevance).
    static func searchOptions(query: String) async -> [LyricsSearchOption] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let allowOverseas = NetworkRegionDetector.canUseOverseas
        if allowOverseas {
            async let neOptions = searchNetEaseOptions(query: trimmed)
            async let qqOptions = searchQQMusicOptions(query: trimmed)
            async let lrcOptions = searchLRCLIB(query: trimmed)
            let (ne, qq, lrc) = await (neOptions, qqOptions, lrcOptions)
            return rankSearchOptions(ne + qq + lrc, query: trimmed).map(convertOptionForDisplay)
        } else {
            async let neOptions = searchNetEaseOptions(query: trimmed)
            async let qqOptions = searchQQMusicOptions(query: trimmed)
            let (ne, qq) = await (neOptions, qqOptions)
            return rankSearchOptions(ne + qq, query: trimmed).map(convertOptionForDisplay)
        }
    }

    /// Ranks manual lyrics search candidates so exact/partial title hits surface above unrelated same-artist songs.
    nonisolated static func rankSearchOptions(_ options: [LyricsSearchOption], query: String) -> [LyricsSearchOption] {
        let normalizedQuery = ArtistNormalizer.toSimplifiedChinese(query)
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedQuery.isEmpty else { return options }
        let tokens = normalizedQuery
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
            .filter { !$0.isEmpty }
        let primaryToken = tokens.first ?? normalizedQuery

        func relevanceScore(_ option: LyricsSearchOption) -> Int {
            let normTitle = ArtistNormalizer.toSimplifiedChinese(option.title).lowercased()
            let normArtist = ArtistNormalizer.toSimplifiedChinese(option.artist).lowercased()
            var score = 0
            if normTitle == normalizedQuery || normTitle == primaryToken {
                score += 100
            } else if normTitle.contains(primaryToken) || primaryToken.contains(normTitle) && normTitle.count >= 2 {
                score += 60
            } else if tokens.count > 1, tokens.dropFirst().contains(where: { normTitle.contains($0) }) {
                score += 30
            } else {
                // Penalize unrelated songs by the same artist (e.g. searching "里斯本 火晚晴" returning other songs by 火晚晴).
                score -= 40
            }
            if tokens.count > 1 {
                let artistTokensMatched = tokens.dropFirst().filter { normArtist.contains($0) }.count
                score += artistTokensMatched * 18
            } else if normArtist.contains(normalizedQuery) {
                score += 10
            }
            if option.isSynced { score += 12 }
            if option.hasTranslation { score += 4 }
            return score
        }

        return options.enumerated().sorted { lhs, rhs in
            let sl = relevanceScore(lhs.element)
            let sr = relevanceScore(rhs.element)
            if sl != sr { return sl > sr }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    // MARK: - Candidate Matching Score & Version Tags

    /// Canonical version/language tags extracted from track titles (e.g. "(英文版)", "(English Ver.)", "(Live)").
    enum VersionTag: String, CaseIterable, Hashable {
        case english
        case japanese
        case cantonese
        case korean
        case chinese
        case live
        case acoustic
        case remix
        case dj
        case piano
        case instrumental
        case cover
        case spedUp
        case slowed

        private static let rules: [(tag: VersionTag, substrings: [String], wordTokens: [String])] = [
            (.english, ["英文版", "英语版", "英文", "english version", "english ver", "eng ver", "en ver"], ["english", "eng"]),
            (.japanese, ["日文版", "日语版", "日文", "japanese version", "japanese ver", "jp ver", "jpn ver"], ["japanese", "jpn"]),
            (.cantonese, ["粤语版", "广东话版", "粤语", "cantonese version", "cantonese ver"], ["cantonese"]),
            (.korean, ["韩文版", "韩语版", "韩文", "korean version", "korean ver", "kr ver", "kor ver"], ["korean", "kor"]),
            (.chinese, ["中文版", "国语版", "汉语版", "中文", "mandarin version", "chinese version", "chinese ver", "cn ver"], ["mandarin", "chinese"]),
            (.live, ["现场版", "现场"], ["live"]),
            (.acoustic, ["不插电", "unplugged", "acoustic"], []),
            (.remix, ["混音版", "混音"], ["remix"]),
            (.dj, ["慢摇"], ["dj"]),
            (.piano, ["钢琴版", "钢琴"], ["piano"]),
            (.instrumental, ["伴奏", "instrumental", "karaoke", "ktv", "纯音乐"], []),
            (.cover, ["翻唱"], ["cover"]),
            (.spedUp, ["sped up", "sped-up", "nightcore", "加速版"], []),
            (.slowed, ["slowed", "降速版"], []),
        ]

        static func extract(from rawTitle: String) -> Set<VersionTag> {
            let lower = ArtistNormalizer.toSimplifiedChinese(rawTitle).lowercased()
            let tokens = Set(lower.split { !$0.isLetter && !$0.isNumber }.map(String.init))
            var tags = Set<VersionTag>()
            for rule in rules {
                if rule.substrings.contains(where: { lower.contains($0) }) ||
                    rule.wordTokens.contains(where: { tokens.contains($0) }) {
                    tags.insert(rule.tag)
                }
            }
            return tags
        }
    }

    /// Splits a track title into its bare base title (for broad search recall) and canonical version tags (for strict scoring).
    static func parseTitleAndTags(_ rawTitle: String) -> (baseTitle: String, tags: Set<VersionTag>) {
        let cleaned = ArtistNormalizer.toSimplifiedChinese(ArtistNormalizer.cleanTitleForSearch(rawTitle))
        let tags = VersionTag.extract(from: cleaned)
        var base = cleaned
        let tagSuffixPatterns = [
            #"\s*[\(\[（【][^\]）】\)]*(?:英文|英语|english|eng\b|日文|日语|japanese|jp\b|粤语|广东话|cantonese|韩文|韩语|korean|kr\b|中文|国语|mandarin|chinese|live|现场|acoustic|不插电|unplugged|remix|混音|dj\b|piano|钢琴|伴奏|instrumental|karaoke|ktv|纯音乐|cover|翻唱|sped[\s-]?up|nightcore|加速|slowed|reverb|降速|ver\.?|version|版)[^\]）】\)]*[\)\]）】]"#,
            #"\s*-\s*(?:english|japanese|cantonese|korean|mandarin|chinese|live|acoustic|remix|instrumental|cover|sped[\s-]?up|slowed|英文版|日文版|粤语版|韩文版|中文版|国语版|现场版|伴奏).*$"#,
        ]
        for pattern in tagSuffixPatterns {
            base = base.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
        }
        base = base.trimmingCharacters(in: .whitespacesAndNewlines)
        return (base.isEmpty ? cleaned : base, tags)
    }

    static func scoreCandidate(
        candidateTitle: String,
        candidateArtist: String,
        candidateDuration: TimeInterval?,
        expectedTitle: String,
        expectedArtist: String,
        expectedDuration: TimeInterval?,
        isSynced: Bool
    ) -> Double {
        let candParsed = parseTitleAndTags(candidateTitle)
        let expParsed = parseTitleAndTags(expectedTitle)
        let cTitle = normalizeForMatch(candParsed.baseTitle)
        let eTitle = normalizeForMatch(expParsed.baseTitle)
        let cArtist = normalizeForMatch(candidateArtist)
        let eArtist = normalizeForMatch(expectedArtist)

        guard !cTitle.isEmpty, !eTitle.isEmpty else { return 0 }

        var score = 0.0

        // 1. Base title match (tag differences are handled symmetrically in step 4)
        if cTitle == eTitle {
            score += 0.45
        } else if cTitle.contains(eTitle) || (eTitle.count >= 3 && eTitle.contains(cTitle)) {
            score += 0.30
        } else {
            return 0 // Reject unrelated titles immediately
        }

        // 2. Artist match (supports multi-artist order-independent intersection via RecordingMatcher)
        if !eArtist.isEmpty {
            let matchEval = RecordingMatcher.score(
                targetTitle: expectedTitle,
                targetArtist: expectedArtist,
                targetDuration: expectedDuration,
                candidateTitle: candidateTitle,
                candidateArtist: candidateArtist,
                candidateDuration: candidateDuration,
                policy: .lyrics
            )
            if cArtist == eArtist || cArtist.contains(eArtist) || (cArtist.count >= 2 && eArtist.contains(cArtist)) || matchEval.artistOverlap >= 0.5 {
                score += 0.30
            } else if matchEval.artistOverlap > 0 {
                score += 0.12
            } else {
                score -= 0.45
            }
        }

        // 3. Duration match (critical to avoid lyric drift/delay!)
        if let cd = candidateDuration, let ed = expectedDuration, ed > 20, cd > 20 {
            let diff = abs(cd - ed)
            if diff <= 3 {
                score += 0.25
            } else if diff <= 8 {
                score += 0.15
            } else if diff <= 15 {
                score += 0.04
            } else if diff > 25 {
                score -= 0.30
            }
        }

        // 4. Symmetric version/language tag alignment:
        //    - Tagged track (e.g. "(英文版)", "(Live)") rewards matching tags and penalizes untagged/mismatched versions.
        //    - Untagged track penalizes unwanted Live/Cover/Remix/Language-variant/Instrumental versions.
        let expTags = expParsed.tags
        let candTags = candParsed.tags
        if !expTags.isEmpty {
            let extraTags = candTags.subtracting(expTags)
            if expTags.isSubset(of: candTags) {
                score += extraTags.isEmpty ? 0.35 : 0.15
            } else if !candTags.intersection(expTags).isEmpty {
                score += 0.05
                score -= 0.20 * Double(extraTags.count)
            } else if extraTags.isEmpty {
                // Candidate is untagged original when user asked for a specific variant (e.g. English Ver.)
                score -= 0.38
            } else {
                // Candidate has a conflicting tag (e.g. Japanese Ver. when expecting English Ver.)
                score -= 0.45
            }
        } else if !candTags.isEmpty {
            let hardConflictTags: Set<VersionTag> = [.instrumental, .english, .japanese, .cantonese, .korean]
            let softVariantTags: Set<VersionTag> = [.dj, .remix, .live, .spedUp, .slowed, .acoustic, .cover]
            if !candTags.intersection(hardConflictTags).isEmpty {
                score -= 0.45
            } else if candTags.isSubset(of: softVariantTags) {
                // Keep original strongly preferred, while allowing DJ/Remix/Live lyrics when no untagged original exists.
                score -= 0.20
            } else {
                score -= 0.35
            }
        }

        // 5. Prefer synced lyrics over plain text
        if isSynced {
            score += 0.08
        }

        return score
    }

    private static func normalizeForMatch(_ text: String) -> String {
        let simplified = ArtistNormalizer.toSimplifiedChinese(ArtistNormalizer.cleanTitleForSearch(text)).lowercased()
        let kept = simplified.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
        return String(String.UnicodeScalarView(kept))
    }

    private static func containsCJK(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            (0x4E00...0x9FFF).contains(scalar.value)
                || (0x3040...0x30FF).contains(scalar.value)
                || (0xAC00...0xD7AF).contains(scalar.value)
        }
    }

    /// Avoids applying Hant-Hans conversion to Japanese (kana) or Korean (hangul) lines,
    /// which would otherwise corrupt kanji like 駅 / 桜 / 涙.
    private static func convertLineText(_ text: String) -> String {
        let isJapaneseOrKorean = text.unicodeScalars.contains { scalar in
            (0x3040...0x30FF).contains(scalar.value) || (0xAC00...0xD7AF).contains(scalar.value)
        }
        return isJapaneseOrKorean ? text : TextDisplayConverter.display(text)
    }

    private static func convertForDisplay(_ result: Result) -> Result {
        let baseLines = result.isSynced ? LyricParser.stripMetadataCredits(result.lines) : result.lines
        guard TextDisplayConverter.isEnabled else {
            return Result(
                lines: baseLines,
                isSynced: result.isSynced,
                sourceName: result.sourceName,
                hasTranslation: result.hasTranslation,
                sourceDuration: result.sourceDuration
            )
        }
        let converted = baseLines.map { line in
            LyricLine(
                index: line.index,
                time: line.time,
                text: convertLineText(line.text),
                translation: line.translation.map { convertLineText($0) },
                romanization: line.romanization,
                backgroundText: line.backgroundText.map { convertLineText($0) },
                isDuetRight: line.isDuetRight,
                words: line.words.map { w in
                    LyricWord(startTime: w.startTime, duration: w.duration, text: convertLineText(w.text))
                }
            )
        }
        return Result(lines: converted, isSynced: result.isSynced, sourceName: result.sourceName, hasTranslation: result.hasTranslation, sourceDuration: result.sourceDuration)
    }

    private static func convertOptionForDisplay(_ option: LyricsSearchOption) -> LyricsSearchOption {
        let baseLines = option.isSynced ? LyricParser.stripMetadataCredits(option.lines) : option.lines
        guard TextDisplayConverter.isEnabled else {
            return LyricsSearchOption(
                id: option.id,
                title: option.title,
                artist: option.artist,
                sourceName: option.sourceName,
                lines: baseLines,
                isSynced: option.isSynced,
                hasTranslation: option.hasTranslation,
                duration: option.duration
            )
        }
        let converted = baseLines.map { line in
            LyricLine(
                index: line.index,
                time: line.time,
                text: convertLineText(line.text),
                translation: line.translation.map { convertLineText($0) },
                romanization: line.romanization,
                backgroundText: line.backgroundText.map { convertLineText($0) },
                isDuetRight: line.isDuetRight,
                words: line.words.map { w in
                    LyricWord(startTime: w.startTime, duration: w.duration, text: convertLineText(w.text))
                }
            )
        }
        return LyricsSearchOption(
            id: option.id,
            title: TextDisplayConverter.display(option.title),
            artist: TextDisplayConverter.display(option.artist),
            sourceName: option.sourceName,
            lines: converted,
            isSynced: option.isSynced,
            hasTranslation: option.hasTranslation,
            duration: option.duration
        )
    }

    // MARK: - LRCLIB

    private static func fetchFromLRCLIB(track: Track, cleanTitle: String, cleanArtist: String) async -> Result? {
        var components = URLComponents(string: "https://lrclib.net/api/get")
        var items: [URLQueryItem] = [
            URLQueryItem(name: "artist_name", value: cleanArtist.isEmpty ? track.artist : cleanArtist),
            URLQueryItem(name: "track_name", value: cleanTitle.isEmpty ? track.title : cleanTitle),
        ]
        if !track.album.isEmpty {
            items.append(URLQueryItem(name: "album_name", value: track.album))
        }
        if let duration = track.duration, duration > 0 {
            items.append(URLQueryItem(name: "duration", value: String(Int(duration))))
        }
        components?.queryItems = items
        guard let url = components?.url else { return await searchBestLRCLIB(cleanTitle: cleanTitle, cleanArtist: cleanArtist, expectedDuration: track.duration) }
        do {
            let (data, response) = try await URLSession.shared.data(for: AudioService.request(url: url, timeout: 6))
            if let http = response as? HTTPURLResponse, http.statusCode == 404 {
                return await searchBestLRCLIB(cleanTitle: cleanTitle, cleanArtist: cleanArtist, expectedDuration: track.duration)
            }
            let decoded = try JSONDecoder().decode(LRCLIBResponse.self, from: data)
            let resolvedDuration = decoded.duration ?? track.duration
            let durationMismatched: Bool = {
                guard let lrclibDur = decoded.duration, let expected = track.duration, expected > 30, lrclibDur > 20 else {
                    return false
                }
                return abs(lrclibDur - expected) > 15
            }()
            if !durationMismatched {
                let synced = LyricParser.parse(decoded.syncedLyrics)
                if !synced.isEmpty,
                   LyricSyncDetector.isValidSyncedLines(synced, expectedDuration: track.duration),
                   !LyricSyncDetector.isMismatchedHeader(synced, expectedTitle: cleanTitle, expectedArtist: cleanArtist) {
                    return Result(lines: synced, isSynced: true, sourceName: "LRCLIB", sourceDuration: resolvedDuration)
                }
                let plain = LyricParser.parsePlain(decoded.plainLyrics)
                if !plain.isEmpty,
                   !LyricSyncDetector.isMismatchedHeader(plain, expectedTitle: cleanTitle, expectedArtist: cleanArtist) {
                    return Result(lines: plain, isSynced: false, sourceName: "LRCLIB (纯文本)", sourceDuration: resolvedDuration)
                }
            }
            return await searchBestLRCLIB(cleanTitle: cleanTitle, cleanArtist: cleanArtist, expectedDuration: track.duration)
        } catch {
            return await searchBestLRCLIB(cleanTitle: cleanTitle, cleanArtist: cleanArtist, expectedDuration: track.duration)
        }
    }

    private static func searchBestLRCLIB(cleanTitle: String, cleanArtist: String, expectedDuration: TimeInterval?) async -> Result? {
        let parsed = parseTitleAndTags(cleanTitle)
        let query = "\(cleanTitle) \(cleanArtist)".trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return nil }
        var pool = await searchLRCLIB(query: query)
        // Broad recall pass using bare baseTitle when the title carries version tags (e.g. "(English Ver.)" / "(英文版)")
        if !parsed.tags.isEmpty && parsed.baseTitle != cleanTitle {
            let baseQuery = "\(parsed.baseTitle) \(cleanArtist)".trimmingCharacters(in: .whitespacesAndNewlines)
            let baseHits = await searchLRCLIB(query: baseQuery)
            let seen = Set(pool.map(\.id))
            pool.append(contentsOf: baseHits.filter { !seen.contains($0.id) })
        }
        if pool.isEmpty && !cleanArtist.isEmpty {
            pool = await searchLRCLIB(query: parsed.baseTitle)
        }
        let ranked = pool.map { opt -> (LyricsSearchOption, Double) in
            let s = scoreCandidate(
                candidateTitle: opt.title,
                candidateArtist: opt.artist,
                candidateDuration: opt.duration,
                expectedTitle: cleanTitle,
                expectedArtist: cleanArtist,
                expectedDuration: expectedDuration,
                isSynced: opt.isSynced
            )
            return (opt, s)
        }
        .filter { $0.1 >= 0.25 }
        .sorted { $0.1 > $1.1 }
        guard let best = ranked.first?.0 else { return nil }
        return Result(
            lines: best.lines,
            isSynced: best.isSynced,
            sourceName: best.sourceName,
            hasTranslation: best.hasTranslation,
            sourceDuration: best.duration
        )
    }

    private static func searchLRCLIB(query: String) async -> [LyricsSearchOption] {
        var components = URLComponents(string: "https://lrclib.net/api/search")
        components?.queryItems = [URLQueryItem(name: "q", value: query)]
        guard let url = components?.url else { return [] }
        do {
            let (data, _) = try await URLSession.shared.data(for: AudioService.request(url: url, timeout: 6))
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
                    hasTranslation: false,
                    duration: item.duration
                )
            }
        } catch {
            return []
        }
    }

    // MARK: - NetEase Cloud Music Lyrics

    private static func fetchBestFromNetEase(title: String, artist: String, expectedDuration: TimeInterval?) async -> Result? {
        let parsed = parseTitleAndTags(title)
        let query = "\(title) \(artist)".trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return nil }
        var candidates = await searchNetEaseSongCandidates(query: query, limit: 12)
        // Two-stage recall: search by bare baseTitle too when the title contains version tags, then score strictly by tag alignment.
        if !parsed.tags.isEmpty && parsed.baseTitle != title {
            let baseQuery = "\(parsed.baseTitle) \(artist)".trimmingCharacters(in: .whitespaces)
            let baseHits = await searchNetEaseSongCandidates(query: baseQuery, limit: 12)
            let seen = Set(candidates.compactMap(\.id))
            candidates.append(contentsOf: baseHits.filter { $0.id.map { !seen.contains($0) } ?? true })
        }
        if candidates.isEmpty && !artist.isEmpty {
            candidates = await searchNetEaseSongCandidates(query: parsed.baseTitle, limit: 12)
        }
        guard !candidates.isEmpty else { return nil }

        let pickBest: ([NetEaseLyricsSong], Double) -> [(NetEaseLyricsSong, Double)] = { pool, minScore in
            pool.map { song -> (NetEaseLyricsSong, Double) in
                let sTitle = song.name ?? ""
                let sArtist = song.artists?.map { $0.name ?? "" }.joined(separator: " ") ?? ""
                let sDur = song.duration.map { TimeInterval($0) / 1000.0 }
                let s = scoreCandidate(
                    candidateTitle: sTitle,
                    candidateArtist: sArtist,
                    candidateDuration: sDur,
                    expectedTitle: title,
                    expectedArtist: artist,
                    expectedDuration: expectedDuration,
                    isSynced: true
                )
                return (song, s)
            }
            .filter { $0.1 >= minScore }
            .sorted { $0.1 > $1.1 }
        }

        // Strict pass first; if nothing clears 0.35, allow a soft fallback for same-title & same-artist
        // DJ/Remix/Live variants (excluding instrumental/foreign-language mismatches) so songs whose
        // NetEase catalog only carries a "(DJ版)" lyric never show "暂无同步歌词".
        var ranked = pickBest(candidates, 0.35)
        if ranked.isEmpty && !artist.isEmpty {
            let titleOnly = await searchNetEaseSongCandidates(query: title, limit: 12)
            ranked = pickBest(titleOnly, 0.35)
            if ranked.isEmpty {
                let mergedPool = candidates + titleOnly
                ranked = pickSoftVariantFallback(pool: mergedPool, expectedTitle: title, expectedArtist: artist)
            }
        } else if ranked.isEmpty {
            ranked = pickSoftVariantFallback(pool: candidates, expectedTitle: title, expectedArtist: artist)
        }

        var syncedFallback: Result?
        var plainFallback: Result?
        let topScore = ranked.first?.1 ?? 0
        for (idx, (song, score)) in ranked.prefix(5).enumerated() {
            // Once we already have a line-synced result, only inspect one additional near-top candidate
            // to look for word-timed YRC/AMLL lyrics so latency stays tight.
            if syncedFallback != nil && (idx >= 2 || (topScore - score) > 0.15) {
                break
            }
            guard let songID = song.id else { continue }
            if let option = await fetchNetEaseSongLyric(
                id: songID,
                title: song.name ?? title,
                artist: song.artists?.first?.name ?? artist,
                duration: song.duration.map { TimeInterval($0) / 1000.0 }
            ), !option.lines.isEmpty,
               !LyricSyncDetector.isMismatchedHeader(option.lines, expectedTitle: title, expectedArtist: artist) {
                let candidateResult = Result(
                    lines: option.lines,
                    isSynced: option.isSynced,
                    sourceName: option.sourceName,
                    hasTranslation: option.hasTranslation,
                    sourceDuration: option.duration
                )
                let hasWords = option.lines.contains { !$0.words.isEmpty }
                if option.isSynced && hasWords {
                    return candidateResult
                }
                if option.isSynced && syncedFallback == nil {
                    syncedFallback = candidateResult
                } else if plainFallback == nil {
                    plainFallback = candidateResult
                }
            }
        }
        return syncedFallback ?? plainFallback
    }

    /// Fallback matcher for tracks where NetEase only hosts a DJ / Remix / Live variant with lyrics.
    /// Strictly enforces base-title + artist agreement and rejects instrumentals / foreign-language versions.
    private static func pickSoftVariantFallback(
        pool: [NetEaseLyricsSong],
        expectedTitle: String,
        expectedArtist: String
    ) -> [(NetEaseLyricsSong, Double)] {
        let expParsed = parseTitleAndTags(expectedTitle)
        let eTitle = normalizeForMatch(expParsed.baseTitle)
        let eArtist = normalizeForMatch(expectedArtist)
        guard !eTitle.isEmpty else { return [] }
        let blockedTags: Set<VersionTag> = [.instrumental, .english, .japanese, .cantonese, .korean]

        var seen = Set<Int>()
        var results: [(NetEaseLyricsSong, Double)] = []
        for song in pool {
            guard let id = song.id, seen.insert(id).inserted else { continue }
            let sTitle = song.name ?? ""
            let sArtist = song.artists?.map { $0.name ?? "" }.joined(separator: " ") ?? ""
            let candParsed = parseTitleAndTags(sTitle)
            if !candParsed.tags.intersection(blockedTags).isEmpty { continue }
            let cTitle = normalizeForMatch(candParsed.baseTitle)
            let cArtist = normalizeForMatch(sArtist)
            let titleMatches = (cTitle == eTitle) || (eTitle.count >= 2 && (cTitle.contains(eTitle) || eTitle.contains(cTitle)))
            let artistMatches = eArtist.isEmpty || cArtist == eArtist || cArtist.contains(eArtist) || (cArtist.count >= 2 && eArtist.contains(cArtist))
            guard titleMatches && artistMatches else { continue }
            let bonus = (cTitle == eTitle ? 0.2 : 0.1) + (candParsed.tags.isEmpty ? 0.1 : 0.0)
            results.append((song, bonus))
        }
        return results.sorted { $0.1 > $1.1 }
    }

    private static func searchNetEaseSongCandidates(query: String, limit: Int) async -> [NetEaseLyricsSong] {
        var components = URLComponents(string: "https://music.163.com/api/search/get/web")
        components?.queryItems = [
            URLQueryItem(name: "s", value: query),
            URLQueryItem(name: "type", value: "1"),
            URLQueryItem(name: "limit", value: String(limit)),
        ]
        guard let url = components?.url else { return [] }
        var req = AudioService.request(url: url, timeout: 7)
        req.setValue("https://music.163.com", forHTTPHeaderField: "Referer")
        do {
            let (data, _) = try await URLSession.shared.data(for: req)
            let search = try JSONDecoder().decode(NetEaseLyricsSearchResp.self, from: data)
            return search.result?.songs ?? []
        } catch {
            return []
        }
    }

    private static func searchNetEaseOptions(query: String, limit: Int = 5) async -> [LyricsSearchOption] {
        let songs = await searchNetEaseSongCandidates(query: query, limit: limit)
        var results: [LyricsSearchOption] = []
        for song in songs.prefix(limit) {
            guard let songID = song.id else { continue }
            if let option = await fetchNetEaseSongLyric(
                id: songID,
                title: song.name ?? query,
                artist: song.artists?.first?.name ?? "",
                duration: song.duration.map { TimeInterval($0) / 1000.0 }
            ) {
                results.append(option)
            }
        }
        return results
    }

    private static func fetchNetEaseSongLyric(id: Int, title: String, artist: String, duration: TimeInterval?) async -> LyricsSearchOption? {
        guard let url = URL(string: "https://music.163.com/api/song/lyric?id=\(id)&lv=1&tv=1&yv=1") else { return nil }
        var req = AudioService.request(url: url, timeout: 7)
        req.setValue("https://music.163.com", forHTTPHeaderField: "Referer")
        do {
            let (data, _) = try await URLSession.shared.data(for: req)
            let resp = try JSONDecoder().decode(NetEaseLyricPayload.self, from: data)
            let rawYrc = LyricParser.parseNetEaseYRC(resp.yrc?.lyric)
            let yrcValid = LyricSyncDetector.isValidSyncedLines(rawYrc, expectedDuration: duration)
            let yrc = yrcValid ? rawYrc : []
            let trans = LyricParser.parse(resp.tlyric?.lyric)

            // When NetEase only has line-level LRC (no word-timed YRC), try upgrading via AMLL-TTML-DB `ncm-lyrics/<id>.ttml`.
            if yrc.isEmpty, let amllLines = await fetchAMLLByNetEaseID(id: id, title: title, artist: artist, expectedDuration: duration) {
                let amllHasTrans = amllLines.contains { !($0.translation ?? "").isEmpty }
                let merged = (!amllHasTrans && !trans.isEmpty) ? mergeTranslations(into: amllLines, from: trans) : amllLines
                let hasTrans = merged.contains { !($0.translation ?? "").isEmpty }
                return LyricsSearchOption(
                    id: "amll:ncm:\(id)",
                    title: title,
                    artist: artist,
                    sourceName: hasTrans ? "AMLL 逐字双语" : "AMLL 逐字",
                    lines: merged,
                    isSynced: true,
                    hasTranslation: hasTrans,
                    duration: duration
                )
            }

            let parsedLrc = LyricParser.parse(resp.lrc?.lyric)
            let validLrc = LyricSyncDetector.isValidSyncedLines(parsedLrc, expectedDuration: duration) ? parsedLrc : []
            let orig = yrc.isEmpty ? validLrc : yrc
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
                    hasTranslation: hasTrans,
                    duration: duration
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
                hasTranslation: false,
                duration: duration
            )
        } catch {
            return nil
        }
    }

    // MARK: - AMLL-TTML-DB (Curated Word-Timed TTML Lyrics)

    private static let amllMirrors = [
        "https://amlldb.bikonoo.com/",
        "https://cdn.jsdelivr.net/gh/amll-dev/amll-ttml-db@main/"
    ]

    /// Extracts `(folder, platformID)` lookup candidates for AMLL-TTML-DB from a `Track`.
    static func amllCandidates(for track: Track) -> [(folder: String, id: String)] {
        var candidates: [(String, String)] = []
        let rawID = track.id.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = rawID.lowercased()

        // 1. NetEase Cloud Music ID (`netease-12345`, `ncm-12345`, `netease:12345`)
        for prefix in ["netease-", "netease:", "ncm-", "ncm:"] where lower.hasPrefix(prefix) {
            let id = String(rawID.dropFirst(prefix.count))
            if !id.isEmpty, id.allSatisfy(\.isNumber) {
                candidates.append(("ncm-lyrics", id))
            }
        }

        // 2. QQ Music ID (`qq-12345`, `qqmusic-12345`, `qq:12345`)
        for prefix in ["qq-", "qq:", "qqmusic-", "qqmusic:"] where lower.hasPrefix(prefix) {
            let id = String(rawID.dropFirst(prefix.count))
            if !id.isEmpty {
                candidates.append(("qq-lyrics", id))
            }
        }

        // 3. Spotify ID (`track.spotifyID` or `spotify-<id>` / `spotify:track:<id>`)
        if let sid = track.spotifyID?.trimmingCharacters(in: .whitespacesAndNewlines), !sid.isEmpty {
            candidates.append(("spotify-lyrics", sid))
        } else {
            for prefix in ["spotify:track:", "spotify-", "spotify:"] where lower.hasPrefix(prefix) {
                let id = String(rawID.dropFirst(prefix.count))
                if !id.isEmpty {
                    candidates.append(("spotify-lyrics", id))
                }
            }
        }

        // Deduplicate while preserving priority order.
        var seen: Set<String> = []
        return candidates.filter { seen.insert("\($0.0)/\($0.1)").inserted }
    }

    private static func fetchFromAMLL(track: Track) async -> Result? {
        let candidates = amllCandidates(for: track)
        guard !candidates.isEmpty else { return nil }

        for candidate in candidates {
            guard let safeID = candidate.id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else {
                continue
            }
            for base in amllMirrors {
                guard let url = URL(string: "\(base)\(candidate.folder)/\(safeID).ttml") else { continue }
                var req = URLRequest(url: url, timeoutInterval: 3.0)
                req.setValue("GlassMusic/0.5 (iOS)", forHTTPHeaderField: "User-Agent")
                do {
                    let (data, resp) = try await URLSession.shared.data(for: req)
                    guard let http = resp as? HTTPURLResponse else { continue }
                    if http.statusCode == 404 {
                        // File does not exist in DB; skip remaining mirrors for this ID immediately.
                        break
                    }
                    guard (200...299).contains(http.statusCode),
                          let xml = String(data: data, encoding: .utf8),
                          !xml.isEmpty else { continue }

                    let lines = LyricParser.parseTTML(xml)
                    guard !lines.isEmpty,
                          LyricSyncDetector.isValidSyncedLines(lines, expectedDuration: track.duration),
                          !LyricSyncDetector.isMismatchedHeader(lines, expectedTitle: track.title, expectedArtist: track.artist)
                    else { break }

                    let hasTrans = lines.contains { !($0.translation ?? "").isEmpty }
                    let hasWordTiming = lines.contains { !$0.words.isEmpty }
                    return Result(
                        lines: lines,
                        isSynced: true,
                        sourceName: hasWordTiming ? "AMLL 逐字" : "AMLL",
                        hasTranslation: hasTrans
                    )
                } catch {
                    // Network error on this mirror -> try next mirror.
                    continue
                }
            }
        }
        return nil
    }

    /// Upgrades line-level NetEase matches to syllable-synced Apple Music-style TTML via AMLL-TTML-DB `ncm-lyrics/<id>.ttml`.
    private static func fetchAMLLByNetEaseID(
        id: Int,
        title: String,
        artist: String,
        expectedDuration: TimeInterval?
    ) async -> [LyricLine]? {
        await fetchAMLLByPlatformID(
            folder: "ncm-lyrics",
            platformID: String(id),
            title: title,
            artist: artist,
            expectedDuration: expectedDuration
        )
    }

    /// Upgrades line-level QQ Music matches to syllable-synced Apple Music-style TTML via AMLL-TTML-DB `qq-lyrics/<songid>.ttml`.
    private static func fetchAMLLByQQID(
        id: Int,
        title: String,
        artist: String,
        expectedDuration: TimeInterval?
    ) async -> [LyricLine]? {
        await fetchAMLLByPlatformID(
            folder: "qq-lyrics",
            platformID: String(id),
            title: title,
            artist: artist,
            expectedDuration: expectedDuration
        )
    }

    private static func fetchAMLLByPlatformID(
        folder: String,
        platformID: String,
        title: String,
        artist: String,
        expectedDuration: TimeInterval?
    ) async -> [LyricLine]? {
        for base in amllMirrors {
            guard let url = URL(string: "\(base)\(folder)/\(platformID).ttml") else { continue }
            var req = URLRequest(url: url, timeoutInterval: 2.8)
            req.setValue("GlassMusic/0.5 (iOS)", forHTTPHeaderField: "User-Agent")
            do {
                let (data, resp) = try await URLSession.shared.data(for: req)
                guard let http = resp as? HTTPURLResponse else { continue }
                if http.statusCode == 404 { break }
                guard (200...299).contains(http.statusCode),
                      let xml = String(data: data, encoding: .utf8),
                      !xml.isEmpty else { continue }
                let lines = LyricParser.parseTTML(xml)
                let hasWords = lines.contains { !$0.words.isEmpty }
                guard hasWords,
                      LyricSyncDetector.isValidSyncedLines(lines, expectedDuration: expectedDuration),
                      !LyricSyncDetector.isMismatchedHeader(lines, expectedTitle: title, expectedArtist: artist)
                else { break }
                return lines
            } catch {
                continue
            }
        }
        return nil
    }

    private static func mergeTranslations(into original: [LyricLine], from translations: [LyricLine]) -> [LyricLine] {
        guard !translations.isEmpty else { return original }
        return original.map { line in
            var copy = line
            if line.time >= 0,
               let match = translations.min(by: { abs($0.time - line.time) < abs($1.time - line.time) }),
               abs(match.time - line.time) <= 0.8 {
                let candidateText: String?
                if let explicitTrans = match.translation?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !explicitTrans.isEmpty {
                    candidateText = explicitTrans
                } else if match.text != line.text {
                    candidateText = match.text
                } else {
                    candidateText = nil
                }
                if let candidateText, !candidateText.isEmpty, candidateText != line.text {
                    copy.translation = candidateText
                }
            }
            return copy
        }
    }

    // MARK: - QQ Music Lyrics Source

    private struct QQMusicLyricsSong: Sendable {
        let mid: String
        let songID: Int?
        let title: String
        let artist: String
        let duration: TimeInterval?
    }

    /// Minimum normalized `scoreCandidate` threshold for QQ Music lyrics (same 0.0...1.38 scale as NetEase).
    nonisolated static let qqMusicMinCandidateScore: Double = 0.35

    private static func fetchBestFromQQMusic(
        title: String,
        artist: String,
        expectedDuration: TimeInterval?
    ) async -> Result? {
        let parsed = parseTitleAndTags(title)
        let query = artist.isEmpty ? title : "\(title) \(artist)"
        var candidates = await searchQQMusicSongs(query: query, limit: 8)
        if !parsed.tags.isEmpty && parsed.baseTitle != title {
            let baseQuery = artist.isEmpty ? parsed.baseTitle : "\(parsed.baseTitle) \(artist)"
            let baseHits = await searchQQMusicSongs(query: baseQuery, limit: 8)
            let seen = Set(candidates.map(\.mid))
            candidates.append(contentsOf: baseHits.filter { !seen.contains($0.mid) })
        }
        if candidates.isEmpty && !artist.isEmpty {
            candidates = await searchQQMusicSongs(query: parsed.baseTitle, limit: 8)
        }
        guard !candidates.isEmpty else { return nil }

        let scored: [(song: QQMusicLyricsSong, score: Double)] = candidates.map { song in
            let score = scoreCandidate(
                candidateTitle: song.title,
                candidateArtist: song.artist,
                candidateDuration: song.duration,
                expectedTitle: title,
                expectedArtist: artist,
                expectedDuration: expectedDuration,
                isSynced: true
            )
            return (song, score)
        }
        .filter { $0.score >= qqMusicMinCandidateScore }
        .sorted { $0.score > $1.score }

        var syncedFallback: Result?
        var plainFallback: Result?
        let topScore = scored.first?.score ?? 0
        for (idx, entry) in scored.prefix(5).enumerated() {
            if syncedFallback != nil && (idx >= 2 || (topScore - entry.score) > 0.15) {
                break
            }
            if let option = await fetchQQMusicSongLyric(
                mid: entry.song.mid,
                songID: entry.song.songID,
                title: entry.song.title,
                artist: entry.song.artist,
                duration: entry.song.duration
            ), !option.lines.isEmpty,
               !LyricSyncDetector.isMismatchedHeader(option.lines, expectedTitle: title, expectedArtist: artist) {
                let candidateResult = Result(
                    lines: option.lines,
                    isSynced: option.isSynced,
                    sourceName: option.sourceName,
                    hasTranslation: option.hasTranslation,
                    sourceDuration: entry.song.duration
                )
                let hasWords = option.lines.contains { !$0.words.isEmpty }
                if option.isSynced && hasWords {
                    return candidateResult
                }
                if option.isSynced && syncedFallback == nil {
                    syncedFallback = candidateResult
                } else if plainFallback == nil {
                    plainFallback = candidateResult
                }
            }
        }
        return syncedFallback ?? plainFallback
    }

    private static func searchQQMusicOptions(query: String, limit: Int = 5) async -> [LyricsSearchOption] {
        let songs = await searchQQMusicSongs(query: query, limit: limit)
        var results: [LyricsSearchOption] = []
        for song in songs.prefix(limit) {
            if let option = await fetchQQMusicSongLyric(
                mid: song.mid,
                songID: song.songID,
                title: song.title,
                artist: song.artist,
                duration: song.duration
            ) {
                results.append(option)
            }
        }
        return results
    }

    private static func searchQQMusicSongs(query: String, limit: Int) async -> [QQMusicLyricsSong] {
        // Primary: QQ Music desktop search CGI (musicu.fcg)
        if let url = URL(string: "https://u.y.qq.com/cgi-bin/musicu.fcg") {
            let payload: [String: Any] = [
                "comm": ["ct": "19", "cv": "1859", "uin": "0"],
                "req": [
                    "method": "DoSearchForQQMusicDesktop",
                    "module": "music.search.SearchCgiService",
                    "param": [
                        "grp": 1,
                        "num_per_page": limit,
                        "page_num": 1,
                        "query": query,
                        "search_type": 0,
                    ],
                ],
            ]
            if let body = try? JSONSerialization.data(withJSONObject: payload) {
                var req = AudioService.request(url: url, timeout: 6)
                req.httpMethod = "POST"
                req.httpBody = body
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
                if let (data, _) = try? await URLSession.shared.data(for: req),
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let reqObj = json["req"] as? [String: Any],
                   let dataObj = reqObj["data"] as? [String: Any],
                   let bodyObj = dataObj["body"] as? [String: Any],
                   let songObj = bodyObj["song"] as? [String: Any],
                   let list = songObj["list"] as? [[String: Any]] {
                    let parsed = list.compactMap { item -> QQMusicLyricsSong? in
                        guard let mid = item["mid"] as? String, !mid.isEmpty else { return nil }
                        let title = QQMusicSyncPlugin.decodeHTMLEntities((item["name"] as? String) ?? (item["title"] as? String) ?? "")
                        let singers = (item["singer"] as? [[String: Any]] ?? [])
                            .compactMap { $0["name"] as? String }
                            .joined(separator: " / ")
                        let numericID = (item["id"] as? NSNumber)?.intValue
                        let interval = (item["interval"] as? NSNumber)?.doubleValue
                        return QQMusicLyricsSong(
                            mid: mid,
                            songID: (numericID ?? 0) > 0 ? numericID : nil,
                            title: title,
                            artist: QQMusicSyncPlugin.decodeHTMLEntities(singers),
                            duration: (interval ?? 0) > 0 ? interval : nil
                        )
                    }
                    if !parsed.isEmpty { return parsed }
                }
            }
        }
        return []
    }

    private static func fetchQQMusicSongLyric(
        mid: String,
        songID: Int? = nil,
        title: String,
        artist: String,
        duration: TimeInterval?
    ) async -> LyricsSearchOption? {
        guard let encodedMid = mid.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://c.y.qq.com/lyric/fcgi-bin/fcg_query_lyric_new.fcg?songmid=\(encodedMid)&format=json&nobase64=1") else {
            return nil
        }
        var req = AudioService.request(url: url, timeout: 7)
        req.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
        do {
            let (data, _) = try await URLSession.shared.data(for: req)
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            let rawLyric = decodeQQMusicLyricField(json["lyric"] as? String)
            let rawTrans = decodeQQMusicLyricField(json["trans"] as? String)
            let trans = rawTrans.isEmpty ? [] : LyricParser.parse(rawTrans)

            // Upgrade line-level QQ Music lyrics to word-timed TTML via AMLL-TTML-DB `qq-lyrics/<songid>.ttml`.
            if let qid = songID,
               let amllLines = await fetchAMLLByQQID(id: qid, title: title, artist: artist, expectedDuration: duration) {
                let amllHasTrans = amllLines.contains { !($0.translation ?? "").isEmpty }
                let merged = (!amllHasTrans && !trans.isEmpty) ? mergeTranslations(into: amllLines, from: trans) : amllLines
                let hasTrans = merged.contains { !($0.translation ?? "").isEmpty }
                return LyricsSearchOption(
                    id: "amll:qq:\(qid)",
                    title: title,
                    artist: artist,
                    sourceName: hasTrans ? "AMLL 逐字双语" : "AMLL 逐字",
                    lines: merged,
                    isSynced: true,
                    hasTranslation: hasTrans,
                    duration: duration
                )
            }

            guard !rawLyric.isEmpty else { return nil }

            let orig = LyricParser.parse(rawLyric)
            if !orig.isEmpty, LyricSyncDetector.isValidSyncedLines(orig, expectedDuration: duration) {
                let merged = trans.isEmpty ? orig : mergeTranslations(into: orig, from: trans)
                let hasTrans = merged.contains { $0.translation != nil }
                return LyricsSearchOption(
                    id: "qq:\(mid)",
                    title: title,
                    artist: artist,
                    sourceName: hasTrans ? "QQ音乐 双语同步" : "QQ音乐 同步",
                    lines: merged,
                    isSynced: true,
                    hasTranslation: hasTrans,
                    duration: duration
                )
            }
            let plain = LyricParser.parsePlain(rawLyric)
            guard !plain.isEmpty else { return nil }
            return LyricsSearchOption(
                id: "qq:\(mid)",
                title: title,
                artist: artist,
                sourceName: "QQ音乐 纯文本",
                lines: plain,
                isSynced: false,
                hasTranslation: false,
                duration: duration
            )
        } catch {
            return nil
        }
    }

    nonisolated static func decodeQQMusicLyricField(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty else { return "" }
        var text = raw
        if !text.contains("["), let decodedData = Data(base64Encoded: text, options: .ignoreUnknownCharacters),
           let decodedStr = String(data: decodedData, encoding: .utf8), !decodedStr.isEmpty {
            text = decodedStr
        }
        return QQMusicSyncPlugin.decodeHTMLEntities(text)
    }
}

private struct LRCLIBSearchRecord: Decodable {
    var id: Int?
    var trackName: String?
    var artistName: String?
    var syncedLyrics: String?
    var plainLyrics: String?
    var duration: Double?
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
    var duration: Int?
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
