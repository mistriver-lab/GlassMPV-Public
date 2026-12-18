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

    /// Normalise for comparison: lowercase, drop spaces and punctuation
    /// that differ between YouTube titles and clean track names.
    static func normalised(_ text: String) -> String {
        let lowered = text.lowercased()
        let kept = lowered.unicodeScalars.filter { scalar in
            CharacterSet.alphanumerics.contains(scalar)
        }
        return String(String.UnicodeScalarView(kept))
    }

    /// Spotube's scoring table (see header). All inputs are plain strings;
    /// empty expected values simply score 0 on their lines.
    static func score(
        candidateTitle: String,
        uploader: String,
        duration: TimeInterval?,
        expectedTitle: String,
        expectedArtist: String,
        expectedAlbum: String,
        expectedDuration: TimeInterval?
    ) -> Double {
        var points = 0.0
        let title = normalised(candidateTitle)
        let wantedTitle = normalised(expectedTitle)
        let wantedArtist = normalised(expectedArtist)
        let wantedAlbum = normalised(expectedAlbum)
        let uploaderNorm = normalised(uploader)

        if !wantedTitle.isEmpty, title.contains(wantedTitle) || wantedTitle.contains(title) {
            points += 0.3
        }
        let uploaderIsArtist = !wantedArtist.isEmpty && (uploaderNorm.contains(wantedArtist) || wantedArtist.contains(uploaderNorm))
        if uploaderIsArtist {
            points += 0.3
        }
        if let duration, let expectedDuration {
            let diff = abs(duration - expectedDuration)
            if diff <= 10 {
                points += 0.2
            } else if diff <= 30 {
                points += 0.1
            }
        }
        if !wantedArtist.isEmpty, title.contains(wantedArtist) {
            points += 0.1
        }
        if !wantedAlbum.isEmpty, title.contains(wantedAlbum) {
            points += 0.1
        }
        if uploader.lowercased().contains("- topic"), uploaderIsArtist {
            points += 0.1
        }
        return min(points, 1.0)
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
