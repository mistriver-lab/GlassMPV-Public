import Foundation

// MARK: - Real audio: Piped search + Spotube-style matching + AAC resolve
//
// What Spotube does (studied 2026-12-17, team-spotube/spotube v6.2.0):
//  * Spotify data and audio are separate. Audio = search YouTube, score
//    the candidates, play the best match. Matching scores (out of 1.0):
//    title match +0.3, uploader is the artist +0.3, duration within 10s
//    +0.2 (within 30s +0.1), title contains artist +0.1, title contains
//    album +0.1, uploader is "Artist - Topic" +0.1. Minimum 0.3 to keep,
//    0.6+ counts as a confident match. Search order: ISRC first, then
//    "title artist", then title alone. This file ports that table to Swift.
//
// What was verified from this VM on 2026-12-17 (see STATE.md for the full
// log, do not claim more than this):
//  * Piped SEARCH works on api.piped.private.coffee and pipedapi.ducks.party
//    (HTTP 200, 20 results for "稻香", correct titles/durations).
//    Every other public instance tried was dead (521 / 410 Gone / 502 /
//    connection failure / shutdown). The list below is ordered: verified
//    instances first, dead ones kept as last-resort fallbacks.
//  * Piped /streams is CURRENTLY BROKEN on both working instances:
//    Jay Chou videos return SignInConfirmNotBotException ("Sign in to
//    confirm that you're not a bot", LOGIN_REQUIRED) and other videos
//    return an empty audioStreams array. The code below still tries every
//    instance and records the exact error, so the app can recover the
//    moment an instance works again — but it must NOT pretend playback
//    is proven until a real iPhone actually plays a real song.
//  * YouTube watch pages no longer carry a direct audio URL in
//    ytInitialPlayerResponse (SABR era: adaptiveFormats have no `url`
//    field, only serverAbrStreamingUrl). InnerTube /v1/player returns
//    empty from this VM. yt-dlp CAN still extract itag 140 (AAC, 130k,
//    HEAD 200 audio/mp4, range GET 206, ftypdash) — proof the audio
//    exists — but yt-dlp is a Python binary and cannot run on iOS.
//  * Kugou search works but its play URL is empty (errcode 20028);
//    QQ Music search returned 0 results; Invidious is dead (403 /
//    endpoint disabled). None of those are wired in as resolvers.

enum RealAudioService {
    // MARK: - Query parsing

    /// "稻香 周杰伦" -> ("稻香", "周杰伦"); "稻香" -> ("稻香", "").
    /// Last whitespace-separated token is treated as the artist.
    static func parseQuery(_ query: String) -> (title: String, artist: String) {
        let parts = query.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard parts.count >= 2 else {
            return (query.trimmingCharacters(in: .whitespaces), "")
        }
        let artist = parts.last ?? ""
        let title = parts.dropLast().joined(separator: " ")
        return (title, artist)
    }

    // MARK: - Spotube matching score

    /// Normalise for comparison: convert Traditional Chinese to Simplified Chinese,
    /// lowercase, and drop spaces/punctuation that differ between titles and clean track names.
    static func normalised(_ text: String) -> String {
        let simplified = ArtistNormalizer.toSimplifiedChinese(text)
        let lowered = simplified.lowercased()
        let kept = lowered.unicodeScalars.filter { scalar in
            CharacterSet.alphanumerics.contains(scalar)
        }
        return String(String.UnicodeScalarView(kept))
    }

    /// Spotube + spotDL + UnblockNeteaseMusic hybrid scoring table.
    /// Enforces strict title match (no single-character reverse-contains bug) and artist presence.
    static func score(
        candidateTitle: String,
        uploader: String,
        duration: TimeInterval?,
        expectedTitle: String,
        expectedArtist: String,
        expectedAlbum: String,
        expectedDuration: TimeInterval?
    ) -> Double {
        let title = normalised(candidateTitle)
        let cleanExpectedTitle = ArtistNormalizer.cleanTitleForSearch(expectedTitle)
        let wantedTitle = normalised(cleanExpectedTitle.isEmpty ? expectedTitle : cleanExpectedTitle)
        let strippedCoreRaw = BilibiliAudioResolver.stripParentheticalSubtitle(cleanExpectedTitle.isEmpty ? expectedTitle : cleanExpectedTitle)
        let wantedCoreTitle = normalised(strippedCoreRaw)
        let wantedArtists = ArtistNormalizer.artistMatchAliases(for: expectedArtist)
            .map { normalised($0) }
            .filter { !$0.isEmpty }
        let wantedAlbum = normalised(expectedAlbum)
        let uploaderNorm = normalised(uploader)

        guard !title.isEmpty, !wantedTitle.isEmpty else { return 0.0 }

        // 1. Strict Title Match (max 0.40) — prevents reverse-contains on short garbage titles,
        // while allowing bilingual parenthetical titles like "坠落那夜（Falling）" to match "坠落那夜".
        var titleScore = 0.0
        if title == wantedTitle {
            titleScore = 0.40
        } else if title.contains(wantedTitle) {
            titleScore = 0.35
        } else if !wantedCoreTitle.isEmpty && wantedCoreTitle != wantedTitle && wantedCoreTitle.count >= 2 && (title == wantedCoreTitle || title.contains(wantedCoreTitle)) {
            titleScore = title == wantedCoreTitle ? 0.36 : 0.32
        } else if wantedTitle.count >= 4, title.count >= max(3, Int(Double(wantedTitle.count) * 0.72)), wantedTitle.contains(title) {
            titleScore = 0.25
        } else {
            let effectiveWanted = (!wantedCoreTitle.isEmpty && wantedCoreTitle.count >= 2) ? wantedCoreTitle : wantedTitle
            let overlap = characterOverlapRatio(source: effectiveWanted, target: title)
            if overlap >= 0.75 {
                titleScore = 0.22
            } else {
                // Hard gate: if the candidate title does not even contain the expected track title, reject.
                return 0.0
            }
        }

        var points = titleScore

        // 2. Artist Match (max 0.35) — checks uploader/channel AND candidate title against bidirectional aliases.
        var uploaderIsArtist = false
        var titleHasArtist = false
        if !wantedArtists.isEmpty {
            for artistNorm in wantedArtists {
                let hit = artistAliasMatches(
                    aliasNorm: artistNorm,
                    inTitleRaw: candidateTitle,
                    titleNorm: title,
                    uploaderRaw: uploader,
                    uploaderNorm: uploaderNorm
                )
                if hit.uploaderHit { uploaderIsArtist = true }
                if hit.titleHit { titleHasArtist = true }
            }
            if uploaderIsArtist {
                points += 0.30
                if titleHasArtist { points += 0.05 }
            } else if titleHasArtist {
                points += 0.28
            } else {
                // Expected an artist, but neither the title nor uploader mentions them -> heavy penalty (likely cover or different song).
                points -= 0.25
            }
        }

        // 3. Duration Match (spotDL-style curve, max 0.20, mismatch penalty)
        if let duration, let expectedDuration, expectedDuration >= 30 {
            let diff = abs(duration - expectedDuration)
            if diff <= 5 {
                points += 0.20
            } else if diff <= 12 {
                points += 0.15
            } else if diff <= 22 {
                points += 0.06
            } else if diff > 35 {
                points -= 0.25
            }
        }

        // 4. Album / Official Topic Bonus
        if !wantedAlbum.isEmpty, wantedAlbum.count >= 2, title.contains(wantedAlbum) {
            points += 0.05
        }
        if uploader.lowercased().contains("- topic"), uploaderIsArtist {
            points += 0.10
        }

        return min(max(points, 0.0), 1.0)
    }

    private static func stripOfficialUploaderSuffixes(_ uploader: String) -> String {
        var s = uploader.lowercased()
        for suffix in ["- topic", " topic", " vevo", "vevo", " official"] {
            s = s.replacingOccurrences(of: suffix, with: " ")
        }
        return s
    }

    private static func exactWordMatch(aliasNorm: String, in rawText: String) -> Bool {
        let tokens = rawText.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        return tokens.contains(aliasNorm)
    }

    private static func artistAliasMatches(
        aliasNorm: String,
        inTitleRaw titleRaw: String,
        titleNorm: String,
        uploaderRaw: String,
        uploaderNorm: String
    ) -> (uploaderHit: Bool, titleHit: Bool) {
        let cleanUploaderRaw = stripOfficialUploaderSuffixes(uploaderRaw)
        let cleanUploaderNorm = normalised(cleanUploaderRaw)
        let isShortASCII = aliasNorm.unicodeScalars.allSatisfy { $0.isASCII } && aliasNorm.count < 4

        let uploaderHit: Bool
        let titleHit: Bool
        if isShortASCII {
            uploaderHit = (!cleanUploaderNorm.isEmpty && cleanUploaderNorm == aliasNorm)
                || (!uploaderNorm.isEmpty && uploaderNorm == aliasNorm)
                || exactWordMatch(aliasNorm: aliasNorm, in: cleanUploaderRaw)
            titleHit = exactWordMatch(aliasNorm: aliasNorm, in: titleRaw)
        } else {
            uploaderHit = !uploaderNorm.isEmpty && (
                cleanUploaderNorm == aliasNorm ||
                uploaderNorm == aliasNorm ||
                uploaderNorm.contains(aliasNorm) ||
                (cleanUploaderNorm.count >= 2 && aliasNorm.count >= 3 && aliasNorm.contains(cleanUploaderNorm) && Double(cleanUploaderNorm.count) / Double(aliasNorm.count) >= 0.6) ||
                (uploaderNorm.count >= 2 && aliasNorm.count >= 3 && aliasNorm.contains(uploaderNorm) && Double(uploaderNorm.count) / Double(aliasNorm.count) >= 0.6)
            )
            titleHit = titleNorm.contains(aliasNorm)
        }
        return (uploaderHit, titleHit)
    }

    /// Checks whether a candidate explicitly matches at least one expected artist in either title or uploader.
    static func matchesExpectedArtist(candidateTitle: String, uploader: String, expectedArtist: String) -> Bool {
        let wantedArtists = ArtistNormalizer.artistMatchAliases(for: expectedArtist)
            .map { normalised($0) }
            .filter { !$0.isEmpty }
        guard !wantedArtists.isEmpty else { return true }
        return matchesAnyExpectedArtist(candidateTitle: candidateTitle, uploader: uploader, expectedArtists: wantedArtists)
    }

    /// Cross-script aware variant: accepts an expanded list of artist aliases (e.g. ["Fei Xu", "许飞", "毛不易", "mao buyi"]).
    static func matchesAnyExpectedArtist(candidateTitle: String, uploader: String, expectedArtists: [String]) -> Bool {
        var expanded: [String] = []
        var seen = Set<String>()
        for raw in expectedArtists {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            for alias in [trimmed] + ArtistNormalizer.artistMatchAliases(for: trimmed) {
                let norm = normalised(alias)
                if !norm.isEmpty, seen.insert(norm).inserted {
                    expanded.append(norm)
                }
            }
        }
        guard !expanded.isEmpty else { return true }
        let titleNorm = normalised(candidateTitle)
        let uploaderNorm = normalised(uploader)
        for artistNorm in expanded {
            let hit = artistAliasMatches(
                aliasNorm: artistNorm,
                inTitleRaw: candidateTitle,
                titleNorm: titleNorm,
                uploaderRaw: uploader,
                uploaderNorm: uploaderNorm
            )
            if hit.uploaderHit || hit.titleHit {
                return true
            }
        }
        return false
    }

    private static func characterOverlapRatio(source: String, target: String) -> Double {
        guard !source.isEmpty else { return 0 }
        let targetChars = Set(target)
        let matched = source.filter { targetChars.contains($0) }.count
        return Double(matched) / Double(source.count)
    }

    /// Handles single-keyword queries ("稻香") and reversed "Artist Title" queries.
    static func scoreQueryMatch(
        candidateTitle: String,
        uploader: String,
        duration: TimeInterval?,
        rawQuery: String,
        expectedDuration: TimeInterval? = nil
    ) -> Double {
        let (title, artist) = parseQuery(rawQuery)
        let forward = score(
            candidateTitle: candidateTitle, uploader: uploader, duration: duration,
            expectedTitle: title, expectedArtist: artist, expectedAlbum: "", expectedDuration: expectedDuration
        )
        if !artist.isEmpty {
            let reversed = score(
                candidateTitle: candidateTitle, uploader: uploader, duration: duration,
                expectedTitle: artist, expectedArtist: title, expectedAlbum: "", expectedDuration: expectedDuration
            )
            return max(forward, reversed)
        }
        let candNorm = normalised(candidateTitle)
        let queryNorm = normalised(title)
        let uploaderNorm = normalised(uploader)
        guard !queryNorm.isEmpty else { return forward }
        var bonus = forward
        if candNorm == queryNorm {
            bonus += 0.35
        } else if candNorm.hasPrefix(queryNorm) || uploaderNorm.contains(queryNorm) {
            bonus += 0.3
        }
        return min(bonus, 1.0)
    }

    // MARK: - Real search (Piped, concurrent racing + scored)

    static func searchReal(query: String, expectedDuration: TimeInterval? = nil) async -> RealSearchResult {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return RealSearchResult(candidates: [], instanceUsed: nil, error: nil) }
        let (title, artist) = parseQuery(trimmed)
        var variants = [trimmed]
        if !title.isEmpty, title != trimmed, !artist.isEmpty { variants.append(title) }
        let instances = await prioritizedInstances()
        let batches = [Array(instances.prefix(4)), Array(instances.dropFirst(4))].filter { !$0.isEmpty }
        var lastError: String?
        for variant in variants {
            for batch in batches {
                let outcome = await raceSearchBatch(variant: variant, rawQuery: trimmed, expectedDuration: expectedDuration, instances: batch)
                if !outcome.candidates.isEmpty {
                    if let inst = outcome.instanceUsed { await AudioDiagnosticsStore.shared.recordInstance(inst) }
                    return outcome
                }
                if let err = outcome.error { lastError = err }
            }
        }
        return RealSearchResult(candidates: [], instanceUsed: nil, error: lastError)
    }

    private static func prioritizedInstances() async -> [String] {
        let snap = await AudioDiagnosticsStore.shared.snapshot()
        guard let last = snap.lastInstanceUsed, AudioService.pipedInstances.contains(last) else {
            return AudioService.pipedInstances
        }
        return [last] + AudioService.pipedInstances.filter { $0 != last }
    }

    private static func raceSearchBatch(
        variant: String,
        rawQuery: String,
        expectedDuration: TimeInterval?,
        instances: [String]
    ) async -> RealSearchResult {
        let encoded = variant.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        return await withTaskGroup(of: RealSearchResult.self) { group in
            for instance in instances {
                group.addTask {
                    guard let url = URL(string: "\(instance)/api/search?q=\(encoded)&filter=music_songs") else {
                        return RealSearchResult(candidates: [], instanceUsed: instance, error: "无效实例地址")
                    }
                    do {
                        let (data, _) = try await URLSession.shared.data(for: AudioService.request(url: url, timeout: 6))
                        let response = try JSONDecoder().decode(PipedSearchResponse.self, from: data)
                        let items = (response.items ?? []).filter { $0.type == "stream" }
                        let scored = items.compactMap { item -> MatchCandidate? in
                            guard let watchURL = item.url else { return nil }
                            let videoID = watchURL.replacingOccurrences(of: "/watch?v=", with: "")
                            guard !videoID.isEmpty else { return nil }
                            let confidence = scoreQueryMatch(
                                candidateTitle: item.title ?? "", uploader: item.uploaderName ?? "",
                                duration: item.duration.map { TimeInterval($0) }, rawQuery: rawQuery, expectedDuration: expectedDuration
                            )
                            guard confidence >= 0.3 else { return nil }
                            let track = Track(
                                id: "piped:\(videoID)", title: item.title ?? "", artist: item.uploaderName ?? "",
                                duration: item.duration.map { TimeInterval($0) }, artworkURL: item.thumbnail.flatMap { URL(string: $0) },
                                youtubeVideoID: videoID, matchConfidence: confidence
                            )
                            return MatchCandidate(track: track, videoID: videoID, confidence: confidence)
                        }.sorted { $0.confidence > $1.confidence }
                        return RealSearchResult(candidates: scored, instanceUsed: instance, error: nil)
                    } catch {
                        return RealSearchResult(candidates: [], instanceUsed: instance, error: error.localizedDescription)
                    }
                }
            }
            var best = RealSearchResult(candidates: [], instanceUsed: nil, error: nil)
            for await result in group {
                if !result.candidates.isEmpty {
                    let topNew = result.candidates.first?.confidence ?? 0
                    let topBest = best.candidates.first?.confidence ?? 0
                    if best.candidates.isEmpty || topNew > topBest { best = result }
                    if topNew >= 0.6 {
                        group.cancelAll()
                        return best
                    }
                } else if best.error == nil, let err = result.error {
                    best.error = err
                }
            }
            return best
        }
    }

    // MARK: - Real resolve (Piped streams -> AAC itag 140, concurrent batch)

    static func resolveReal(track: Track, overrideVideoID: String? = nil) async -> ResolvedAudio? {
        let videoID = overrideVideoID ?? track.youtubeVideoID ?? track.id.replacingOccurrences(of: "piped:", with: "")
        guard !videoID.isEmpty, !videoID.contains(":") else { return nil }
        let instances = await prioritizedInstances()
        let batches = [Array(instances.prefix(4)), Array(instances.dropFirst(4))].filter { !$0.isEmpty }
        for batch in batches {
            let winner = await withTaskGroup(of: (String, URL?, String?).self) { group in
                for instance in batch {
                    group.addTask {
                        guard let url = URL(string: "\(instance)/streams/\(videoID)") else { return (instance, nil, "无效地址") }
                        do {
                            let (data, _) = try await URLSession.shared.data(for: AudioService.request(url: url, timeout: 8))
                            if let errResp = try? JSONDecoder().decode(PipedErrorResponse.self, from: data),
                               let message = errResp.error, !message.isEmpty {
                                return (instance, nil, String(message.prefix(120)))
                            }
                            let streams = try JSONDecoder().decode(PipedStreamsResponse.self, from: data)
                            if let audioURL = AudioService.bestMP4AudioURL(from: streams.audioStreams) {
                                return (instance, audioURL, nil)
                            }
                            return (instance, nil, "返回空音频流")
                        } catch {
                            return (instance, nil, error.localizedDescription)
                        }
                    }
                }
                var firstErr: String?
                for await outcome in group {
                    if let url = outcome.1 {
                        group.cancelAll()
                        return (outcome.0, url as URL?, nil as String?)
                    }
                    if firstErr == nil { firstErr = outcome.2 }
                }
                return ("", nil as URL?, firstErr)
            }
            if let audioURL = winner.1 {
                let host = winner.0.replacingOccurrences(of: "https://", with: "")
                await AudioDiagnosticsStore.shared.recordInstance(winner.0)
                await AudioDiagnosticsStore.shared.recordSuccess(provider: "piped:\(host)")
                return ResolvedAudio(url: audioURL, source: .piped, format: .aacMP4, providerDetail: "piped:\(host)", headers: [:])
            }
            if let err = winner.2 {
                await AudioDiagnosticsStore.shared.recordFailure(provider: "Piped", reason: err)
            }
        }
        return nil
    }
}

// MARK: - Models (all Optional)

struct MatchCandidate: Identifiable, Hashable, Sendable {
    var track: Track
    var videoID: String
    var confidence: Double
    var id: String { videoID }
}

struct RealSearchResult: Sendable {
    var candidates: [MatchCandidate]
    var instanceUsed: String?
    var error: String?
}

struct PipedErrorResponse: Decodable {
    var error: String?
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        error = try c.decodeIfPresent(String.self, forKey: .error)
    }
    enum CodingKeys: String, CodingKey { case error }
}
