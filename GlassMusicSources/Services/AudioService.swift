import Foundation

// MARK: - Audio resolution: Piped first, YouTube InnerTube second, NetEase last
//
// Spotube's idea, hardened:
//  * All requests go through URLSession's default configuration, which
//    honours the system proxy — in China that is what makes YouTube /
//    Piped reachable at all (via Loon). No hard-coded IPs.
//  * iOS AVPlayer CANNOT play Opus/WebM. Piped/YouTube return opus/webm
//    streams first, so we must explicitly prefer MP4/M4A (AAC) streams.
//    Returning an opus URL to AVPlayer fails silently — the exact
//    "stuck at 00:00" symptom the user saw in Spotube v6.2.0.
//  * Every JSON field is Optional (decodeIfPresent). A null anywhere must
//    degrade to the next fallback, never crash.

enum AudioService {
    /// Ordered by live verification from this VM on 2026-12-17:
    /// the first two return HTTP 200 search results for "稻香" (20 items);
    /// the rest were dead that day (521 / 410 Gone / 502 / no route) and
    /// are kept only as last-resort fallbacks. The app tries them in
    /// order at runtime and uses the first one that answers — never a
    /// single hard-coded instance.
    static let pipedInstances = [
        "https://api.piped.private.coffee",
        "https://pipedapi.ducks.party",
        "https://pipedapi.kavin.rocks",
        "https://pipedapi.adminforge.de",
        "https://pipedapi.leptons.xyz",
        "https://pipedapi.drgns.space",
        "https://pipedapi.reallyaweso.me",
        "https://pipedapi.owo.si",
        "https://pipedapi.orangenet.cc",
    ]

    /// URLSession.shared honours the system proxy (Loon in China).
    /// A dedicated session instance would be a non-Sendable static under
    /// Swift 6 strict concurrency, so per-request timeouts are set instead.
    static func request(url: URL, timeout: TimeInterval = 12) -> URLRequest {
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        return request
    }

    enum ResolvedSource: String, Hashable, Sendable {
        case audioExtension, custom, demo, bilibili, kuwo, piped, youtube, netease, meting, local

        var label: String {
            switch self {
            case .audioExtension: return "扩展播放音源"
            case .custom: return "自建解析器"
            case .demo: return "演示直链"
            case .bilibili: return "Bilibili"
            case .kuwo: return "酷我音乐"
            case .piped: return "Piped"
            case .youtube: return "YouTube"
            case .netease: return "NetEase"
            case .meting: return "Meting 聚合"
            case .local: return "本地已下载"
            }
        }
    }

    /// Resolves playable audio via:
    /// 1) User-pinned source (Spotube-style remembered alternative source)
    /// 2) User-ordered extension execution slots from `GlassExtensionAudioRegistry` (pure-shell gate)
    /// Every remote stream passes HTTP Range validation & strict anti-instrumental filtering.
    static func resolve(
        _ track: Track,
        excludingSources: Set<ResolvedSource> = [],
        excludingExtensionChannels: Set<String> = [],
        isPrewarm: Bool = false
    ) async -> ResolvedAudio? {
        if let direct = track.directAudioURL, !excludingSources.contains(.custom) {
            await AudioDiagnosticsStore.shared.recordSuccess(provider: "direct")
            return ResolvedAudio(url: direct, source: .custom, format: .mp3, providerDetail: "direct", headers: [:])
        }

        let installedSlots = await GlassExtensionAudioRegistry.shared.orderedExecutionSlots()
        let installedAudioSet = Set(installedSlots.map(\.resolvedSource))

        // Step 1: Try user-pinned source first (pure-shell: only honor installed audio extensions or custom resolver)
        if let pinned = PinnedSourceStore.pinned(for: track),
           let pinnedSource = ResolvedSource(rawValue: pinned.sourceRaw),
           !excludingSources.contains(pinnedSource),
           (pinnedSource == .custom && CustomResolverConfig.isConfigured) || installedAudioSet.contains(pinnedSource) {
            let pinnedID: String = {
                if let vid = pinned.videoID, !vid.isEmpty { return "yt:\(vid)" }
                if let bvid = pinned.bvid, !bvid.isEmpty { return "bili:\(bvid)" }
                if let krid = pinned.kuwoRid, !krid.isEmpty { return "kuwo:\(krid)" }
                if let sid = pinned.neteaseSongID { return "ne:\(sid)" }
                return "pinned:\(pinned.sourceRaw)"
            }()
            let candidate = AudioCandidate(
                id: pinnedID,
                title: pinned.title,
                artist: pinned.artist,
                duration: track.duration,
                source: pinnedSource,
                confidence: 1.0,
                videoID: pinned.videoID,
                neteaseSongID: pinned.neteaseSongID,
                bvid: pinned.bvid,
                kuwoRid: pinned.kuwoRid,
                isLikelyNonOriginal: false
            )
            // resolveCandidate already runs probePlayable internally — avoid double network probing.
            if let pinnedAudio = await resolveCandidate(candidate, expectedDuration: track.duration).audio {
                await AppLogger.shared.log(.audio, "Hit pinned audio source: \(pinnedAudio.providerDetail)")
                return pinnedAudio.withCandidateMetadata(candidate)
            }
        }

        let query = ArtistNormalizer.audioSearchQuery(title: track.title, artist: track.artist)
        let resolvedVideoID: String?
        if let known = track.youtubeVideoID {
            resolvedVideoID = known
        } else if track.id.hasPrefix("piped:") {
            resolvedVideoID = String(track.id.dropFirst("piped:".count))
        } else {
            resolvedVideoID = nil
        }

        // Pure-shell playback gate: ZERO built-in audio sources run unless the user explicitly installs
        // and enables the corresponding standalone audio extension (native-backed or JS/Coda) or custom resolver.
        let allowOverseas = NetworkRegionDetector.canUseOverseas
        var effectiveSlots = installedSlots
        if YouTubeStreamCircuitBreaker.shared.isDemoted(),
           let ytIdx = effectiveSlots.firstIndex(of: .native(.youtube)),
           effectiveSlots.count > 1 {
            let ytSlot = effectiveSlots.remove(at: ytIdx)
            effectiveSlots.append(ytSlot)
        }
        var eligibleSlots = effectiveSlots.filter { slot in
            let source = slot.resolvedSource
            if excludingSources.contains(source) { return false }
            if !allowOverseas && (source == .youtube || source == .piped) { return false }
            if source == .demo || source == .local { return false }
            return true
        }
        if CustomResolverConfig.isConfigured,
           !excludingSources.contains(.custom),
           !eligibleSlots.contains(.native(.custom)) {
            eligibleSlots.append(.native(.custom))
        }
        guard !eligibleSlots.isEmpty else {
            if installedSlots.isEmpty && !CustomResolverConfig.isConfigured {
                await AudioDiagnosticsStore.shared.recordFailure(
                    provider: "纯空壳模式",
                    reason: "尚未安装播放音源扩展，请前往「扩展中心」安装后再播放"
                )
            }
            return nil
        }

        // Strictly honor the user's configured priority order (slot 0 always stays first).
        // BestSourceMemory is no longer allowed to promote a lower-priority source (e.g. Bilibili)
        // ahead of the user's explicit #1 source (e.g. YouTube).
        let orderedSlots: [AudioExecutionSlot] = eligibleSlots

        let startClock = ContinuousClock.now
        let primaryIsYouTube = orderedSlots.first == .native(.youtube)

        // Staggered Hedged Parallel Racing:
        // When YouTube is explicitly #1, give it a full 5.5s head-start window so WebKit extraction
        // (typically 2.2-4.5s) finishes cleanly without being preempted by a faster #2 Bilibili hedge.
        // Only if the primary fails or exceeds the head-start window do we launch the fallback slot.
        return await withTaskGroup(of: ResolvedAudio?.self) { group in
            for (index, slot) in orderedSlots.enumerated() {
                let delaySeconds: Double
                switch index {
                case 0: delaySeconds = 0.0
                case 1: delaySeconds = primaryIsYouTube ? 5.5 : 2.2
                case 2: delaySeconds = primaryIsYouTube ? 8.0 : 4.2
                default: delaySeconds = (primaryIsYouTube ? 8.0 : 4.2) + Double(index - 2) * 2.0
                }
                group.addTask {
                    if delaySeconds > 0 {
                        try? await Task.sleep(nanoseconds: UInt64(delaySeconds * 1_000_000_000))
                        if Task.isCancelled { return nil }
                    }
                    switch slot {
                    case .native(let source):
                        return await resolveSingleSource(
                            source,
                            track: track,
                            query: query,
                            resolvedVideoID: resolvedVideoID,
                            excludingExtensionChannels: excludingExtensionChannels,
                            isPrewarm: isPrewarm
                        )
                    case .jsExtension(let extID):
                        return await withTimeout(seconds: 18.0, operation: {
                            await GlassExtensionAudioRegistry.shared.resolveAudio(
                                extensionID: extID,
                                track: track,
                                excludedChannels: excludingExtensionChannels
                            )
                        }) ?? nil
                    }
                }
            }
            for await candidate in group {
                if let winner = candidate {
                    group.cancelAll()
                    let elapsed = ContinuousClock.now - startClock
                    let latencyMs = Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
                    await BestSourceMemory.shared.recordWin(track: track, source: winner.source, latencyMs: latencyMs)
                    return winner
                }
            }
            return nil
        }
    }

    private static func resolveSingleSource(
        _ source: ResolvedSource,
        track: Track,
        query: String,
        resolvedVideoID: String?,
        excludingExtensionChannels: Set<String> = [],
        isPrewarm: Bool = false
    ) async -> ResolvedAudio? {
        switch source {
        case .audioExtension:
            return await withTimeout(seconds: 18.0, operation: {
                await GlassExtensionAudioRegistry.shared.resolveAudio(
                    track: track,
                    excludedChannels: excludingExtensionChannels
                )
            }) ?? nil

        case .custom:
            guard CustomResolverConfig.isConfigured else { return nil }
            let custom = CustomResolverProvider()
            switch await custom.resolve(track: track, videoID: resolvedVideoID) {
            case .success(let audio):
                let verdict = await probePlayable(audio, expectedDuration: track.duration)
                if verdict.isValid {
                    await AudioDiagnosticsStore.shared.recordSuccess(provider: audio.providerDetail)
                    return audio
                }
                await AudioDiagnosticsStore.shared.recordFailure(provider: custom.displayName, reason: "流无效：\(verdict.reason)")
            case .failure(let err):
                await AudioDiagnosticsStore.shared.recordFailure(provider: custom.displayName, reason: err.message)
            }
            return nil

        case .bilibili:
            guard !query.isEmpty else { return nil }
            return await withTimeout(seconds: 10.0, operation: {
                await BilibiliAudioResolver.resolve(track: track, query: query)
            }) ?? nil

        case .kuwo:
            guard !query.isEmpty else { return nil }
            return await withTimeout(seconds: 9.0, operation: {
                await KuwoAudioResolver.resolve(track: track, query: query)
            }) ?? nil

        case .netease:
            guard !query.isEmpty else { return nil }
            if let netease = await resolveViaNetEase(track: track, query: query) {
                let verdict = await probePlayable(netease, expectedDuration: track.duration)
                if verdict.isValid {
                    return netease
                }
                await AudioDiagnosticsStore.shared.recordFailure(provider: "NetEase", reason: "探活未通过：\(verdict.reason)")
            }
            return nil

        case .meting:
            guard !query.isEmpty else { return nil }
            if let meting = await withTimeout(seconds: 6.5, operation: {
                await resolveViaMeting(track: track, query: query)
            }) ?? nil {
                let verdict = await probePlayable(meting, expectedDuration: track.duration)
                if verdict.isValid {
                    return meting
                }
                await AudioDiagnosticsStore.shared.recordFailure(provider: "Meting", reason: "探活未通过：\(verdict.reason)")
            }
            return nil

        case .youtube:
            return await withTimeout(seconds: 14.0, operation: {
                await resolveViaInnerTube(
                    query: query,
                    expectedTitle: track.title,
                    expectedArtist: track.artist,
                    expectedDuration: track.duration,
                    knownVideoID: resolvedVideoID,
                    isPrewarm: isPrewarm
                )
            }) ?? nil

        case .piped:
            if let piped = await withTimeout(seconds: 6.0, operation: { () -> ResolvedAudio? in
                var vid = resolvedVideoID
                if vid == nil, !query.isEmpty {
                    let scored = await RealAudioService.searchReal(query: query, expectedDuration: track.duration)
                    let clean = scored.candidates.first { cand in
                        guard !isLikelyNonOriginal(candidateTitle: cand.track.title, expectedTitle: track.title) else { return false }
                        if cand.confidence < 0.50 { return false }
                        return RealAudioService.matchesExpectedArtist(
                            candidateTitle: cand.track.title,
                            uploader: cand.track.artist,
                            expectedArtist: track.artist
                        )
                    }
                    vid = clean?.videoID
                }
                guard vid != nil else { return nil }
                return await RealAudioService.resolveReal(track: track, overrideVideoID: vid)
            }) ?? nil {
                let verdict = await probePlayable(piped, expectedDuration: track.duration)
                if verdict.isValid {
                    return piped
                }
                await AudioDiagnosticsStore.shared.recordFailure(provider: "Piped", reason: "探活未通过：\(verdict.reason)")
            }
            return nil

        case .demo, .local:
            return nil
        }
    }

    /// Search used by SearchView when the user is not logged into Spotify.
    /// v0.4: scored Piped search (Spotube table) — results carry a
    /// confidence value and a YouTube video ID, sorted best match first.
    static func searchTracks(_ query: String) async -> [Track] {
        let result = await RealAudioService.searchReal(query: query)
        return result.candidates.map { $0.track }
    }

    // MARK: - Active Audio Source Health Check (Diagnostics Panel)

    struct AudioSourceHealthCheckResult: Identifiable, Equatable, Sendable {
        enum Status: String, Equatable, Sendable {
            case healthy
            case degraded
            case failed
            case skipped
        }

        let id: String
        let name: String
        let status: Status
        let latencyMs: Int
        let detail: String
    }

    /// Runs a live concurrent connectivity & stream-resolution probe across every enabled audio source
    /// (native resolvers, JS extensions, and optional custom resolver) using a well-known reference track.
    static func runSourceHealthCheck(probeTrack: Track? = nil) async -> [AudioSourceHealthCheckResult] {
        let target = probeTrack ?? Track(
            id: "health-probe-qingtian",
            title: "晴天",
            artist: "周杰伦",
            album: "叶惠美",
            duration: 269
        )
        let query = ArtistNormalizer.audioSearchQuery(title: target.title, artist: target.artist)
        let allowOverseas = NetworkRegionDetector.canUseOverseas
        let installedSlots = await GlassExtensionAudioRegistry.shared.orderedExecutionSlots()

        var slotsToProbe: [(id: String, name: String, slot: AudioExecutionSlot)] = []
        for slot in installedSlots {
            switch slot {
            case .native(let source):
                slotsToProbe.append((id: "native:\(source.rawValue)", name: source.label, slot: slot))
            case .jsExtension(let extID):
                let displayName = await MainActor.run {
                    GlassExtensionManager.shared.extensions.first(where: { $0.id == extID })?.manifest.displayName ?? extID
                }
                slotsToProbe.append((id: "ext:\(extID)", name: displayName, slot: slot))
            }
        }
        if CustomResolverConfig.isConfigured,
           !slotsToProbe.contains(where: { $0.slot == .native(.custom) }) {
            slotsToProbe.append((id: "native:custom", name: "自建解析器", slot: .native(.custom)))
        }
        guard !slotsToProbe.isEmpty else {
            return [
                AudioSourceHealthCheckResult(
                    id: "empty",
                    name: "未启用音源扩展",
                    status: .skipped,
                    latencyMs: 0,
                    detail: "请先在「扩展中心」安装并启用 B站 / 酷我 320K 等音源扩展"
                )
            ]
        }

        let orderedResults: [AudioSourceHealthCheckResult] = await withTaskGroup(
            of: (Int, AudioSourceHealthCheckResult).self
        ) { group in
            for (index, item) in slotsToProbe.enumerated() {
                group.addTask {
                    let source = item.slot.resolvedSource
                    if !allowOverseas && (source == .youtube || source == .piped) {
                        return (
                            index,
                            AudioSourceHealthCheckResult(
                                id: item.id,
                                name: item.name,
                                status: .skipped,
                                latencyMs: 0,
                                detail: "当前为国内直连，已自动跳过海外音源"
                            )
                        )
                    }

                    let start = ContinuousClock.now
                    let resolved: ResolvedAudio?
                    switch item.slot {
                    case .native(let nativeSource):
                        resolved = await resolveSingleSource(
                            nativeSource,
                            track: target,
                            query: query,
                            resolvedVideoID: nil,
                            isPrewarm: false
                        )
                    case .jsExtension(let extID):
                        resolved = await withTimeout(seconds: 12.0, operation: {
                            await GlassExtensionAudioRegistry.shared.resolveAudio(
                                extensionID: extID,
                                track: target,
                                excludedChannels: []
                            )
                        }) ?? nil
                    }
                    let elapsed = ContinuousClock.now - start
                    let ms = max(1, Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000))

                    if let audio = resolved {
                        let status: AudioSourceHealthCheckResult.Status = {
                            if source == .youtube && YouTubeStreamCircuitBreaker.shared.isDemoted() {
                                return .degraded
                            }
                            return ms > 6000 ? .degraded : .healthy
                        }()
                        let extra: String
                        if source == .youtube, YouTubeStreamCircuitBreaker.shared.isDemoted() {
                            let rem = YouTubeStreamCircuitBreaker.shared.remainingCooldownSeconds()
                            extra = "（熔断冷却剩余 \(rem)s）"
                        } else {
                            extra = ""
                        }
                        return (
                            index,
                            AudioSourceHealthCheckResult(
                                id: item.id,
                                name: item.name,
                                status: status,
                                latencyMs: ms,
                                detail: "可用 · \(audio.providerDetail)\(extra)"
                            )
                        )
                    } else {
                        let reason: String
                        if source == .youtube && YouTubeStreamCircuitBreaker.shared.isDemoted() {
                            let rem = YouTubeStreamCircuitBreaker.shared.remainingCooldownSeconds()
                            reason = "解析失败或超时（YouTube 熔断降级中，剩余 \(rem)s）"
                        } else {
                            reason = "未解析出可用音频流（耗时 \(ms)ms）"
                        }
                        return (
                            index,
                            AudioSourceHealthCheckResult(
                                id: item.id,
                                name: item.name,
                                status: .failed,
                                latencyMs: ms,
                                detail: reason
                            )
                        )
                    }
                }
            }

            var collected: [(Int, AudioSourceHealthCheckResult)] = []
            for await entry in group {
                collected.append(entry)
            }
            return collected.sorted { $0.0 < $1.0 }.map(\.1)
        }

        let summary = orderedResults
            .map { "\($0.name)=\($0.status.rawValue)(\($0.latencyMs)ms)" }
            .joined(separator: ", ")
        await AppLogger.shared.log(
            .audio,
            "Source health check (probe='\(target.displayTitle)'): \(summary)"
        )
        return orderedResults
    }

    // MARK: - 4-Layer Audio Quality & Validity Verification

    struct StreamValidationVerdict: Sendable {
        let isValid: Bool
        let reason: String
        let contentLength: Int64?

        static func valid(contentLength: Int64? = nil) -> StreamValidationVerdict {
            StreamValidationVerdict(isValid: true, reason: "ok", contentLength: contentLength)
        }

        static func invalid(_ reason: String) -> StreamValidationVerdict {
            StreamValidationVerdict(isValid: false, reason: reason, contentLength: nil)
        }
    }

    private static let nonOriginalKeywords: [String] = [
        "翻唱", "翻唱版", "ai翻唱", "翻自", "翻拍", "翻弹", "翻录", "完整翻唱", "cover by", "伴奏", "纯伴奏", "和声伴奏", "消音", "无人声",
        "伴唱", "纯音乐", "乐器版", "器乐版", "钢琴版", "钢琴曲", "钢琴谱", "吉他谱", "吉他弹唱", "弹唱", "清唱", "吉他版", "指弹", "简谱", "乐谱",
        "口琴", "笛子", "小提琴版", "教学", "reaction", "反应", "解说", "讲解", "鬼畜", "翻跳", "混剪", "二创", "填词", "改词",
        "合集", "串烧", "1小时", "一小时", "循环版", "助眠", "盘点", "歌单", "采访", "访谈", "录屏", "切片",
        "女生版", "男生版", "女声版", "男声版", "烟嗓", "戏腔", "粤语版", "英文版", "日文版", "国语版", "合唱版", "治愈版", "温柔版",
        "天赐的声音", "声生不息", "中国好声音", "中国新歌声", "蒙面唱将", "我是歌手", "音综", "演唱会", "巡演", "音乐节", "街头", "路演", "驻唱", "纯享",
        "手书", "宅舞", "编舞", "练习室", "直拍", "fancam", "高燃", "踩点", "剪辑", "amv", "mad",
        "dj版", "慢摇", "mashup", "bootleg", "加速版", "变速", "0.8x", "0.9x", "1.2x", "1.5x", "2.0x", "降调", "升调", "现场版",
        "sped up", "sped-up", "slowed", "reverb", "8d", "3d环绕", "nightcore", "instrumental", "off vocal", "karaoke", "ktv", "ktv版", "vocal only",
        "人声版", "人声提取", "纯人声", "去人声", "提取人声", "分离人声", "干声", "无伴奏",
        "5.1声道", "7.1声道", "5.1", "7.1", "杜比", "dolby", "atmos", "dts", "全景声", "环绕声", "环绕音", "空间音频", "试音频", "发烧试音", "音质测试", "无损试音",
        "dance performance", "dance practice", "choreography", "performance video", "打歌", "舞台", "编舞版",
        "livehouse", "巡回", "音乐会", "跨年", "晚会", "春晚", "翻配", "混音版", "电音版", "摇滚版", "民谣版", "交响版", "抒情版", "慢速", "倍速", "卡点", "bgm版", "剪辑版",
        "试听", "片段", "预告", "花絮", "铃声", "snippet", "teaser", "preview", "type beat",
        "高潮版", "高潮片段", "30秒", "60秒", "ringtone", "demo版", "试音版", "短版",
        "八音盒", "唢呐", "二胡版", "古筝版", "acapella", "acappella", "unplugged", "acoustic", "洛天依", "初音", "utau", "synthv", "svc", "rvc", "vits",
        "翻奏", "ai版", "饭拍", "live版", "一镜到底"
    ]

    /// Standalone word-boundary tokens that indicate covers/edits without false-matching inside normal words like "Alive", "Deliver", "Discover", or "Rain".
    private static let nonOriginalWordBoundaryTokens: [String] = [
        "ai", "dj", "by", "bgm", "1h", "10h", "loop", "live", "cover", "remix", "inst"
    ]

    private static let originalBonusKeywords: [String] = [
        "官方", "official", "mv", "hi-res", "hires", "flac", "无损", "动态歌词", "歌词版", "audio"
    ]

    /// Returns a human-readable category when a candidate title indicates a non-original/stem/test upload.
    static func nonOriginalReason(candidateTitle: String, expectedTitle: String) -> String? {
        let cand = ArtistNormalizer.toSimplifiedChinese(candidateTitle).lowercased()
        let exp = ArtistNormalizer.toSimplifiedChinese(expectedTitle).lowercased()
        let categories: [(label: String, keywords: [String])] = [
            ("纯人声/干声", ["纯人声", "人声版", "人声提取", "提取人声", "分离人声", "干声", "清唱", "vocal only", "acapella", "acappella", "无伴奏"]),
            ("5.1/杜比试音", ["5.1声道", "7.1声道", "5.1", "7.1", "杜比", "dolby", "atmos", "dts", "全景声", "环绕声", "环绕音", "3d环绕", "空间音频", "试音频", "发烧试音", "音质测试", "无损试音"]),
            ("舞蹈/舞台", ["dance performance", "dance practice", "choreography", "performance video", "打歌", "舞台", "直拍", "fancam", "练习室", "编舞", "宅舞", "翻跳"]),
            ("伴奏/纯音乐", ["伴奏", "纯伴奏", "和声伴奏", "消音", "无人声", "去人声", "伴唱", "纯音乐", "乐器版", "器乐版", "instrumental", "off vocal", "karaoke", "ktv", "ktv版"]),
            ("翻唱/二创", ["翻唱", "翻唱版", "ai翻唱", "翻自", "翻弹", "翻奏", "翻录", "完整翻唱", "cover by", "二创", "翻配", "ai版", "填词", "改词"]),
            ("现场/演出", ["现场版", "live版", "演唱会", "巡演", "巡回", "音乐节", "音乐会", "livehouse", "跨年", "晚会", "春晚", "音综", "纯享", "街头", "路演", "驻唱", "饭拍"]),
            ("变速/Remix", ["dj版", "慢摇", "mashup", "bootleg", "加速版", "变速", "慢速", "倍速", "降调", "升调", "sped up", "sped-up", "slowed", "nightcore", "0.8x", "0.9x", "1.2x", "1.5x", "2.0x"])
        ]
        for cat in categories {
            for kw in cat.keywords where cand.contains(kw) && !exp.contains(kw) {
                return cat.label
            }
        }
        return isLikelyNonOriginal(candidateTitle: candidateTitle, expectedTitle: expectedTitle) ? "非原唱版本" : nil
    }

    /// Detects covers, instrumentals, tutorials, reactions, and sped-up edits unless the expected title itself asks for them.
    static func isLikelyNonOriginal(candidateTitle: String, expectedTitle: String) -> Bool {
        let cand = ArtistNormalizer.toSimplifiedChinese(candidateTitle).lowercased()
        let exp = ArtistNormalizer.toSimplifiedChinese(expectedTitle).lowercased()
        for kw in nonOriginalKeywords {
            if cand.contains(kw) && !exp.contains(kw) {
                return true
            }
        }
        let candTokens = cand.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        let expTokens = Set(exp.split { !$0.isLetter && !$0.isNumber }.map(String.init))
        for token in nonOriginalWordBoundaryTokens {
            if candTokens.contains(token) && !expTokens.contains(token) {
                return true
            }
        }
        return false
    }

    /// Returns a score adjustment: negative penalty for covers/instrumentals/version mismatches, small positive bonus for official/lossless tags.
    static func originalityAdjustment(candidateTitle: String, expectedTitle: String) -> Double {
        if isLikelyNonOriginal(candidateTitle: candidateTitle, expectedTitle: expectedTitle) {
            return -0.45
        }
        let parsedCand = RecordingTitle.parse(candidateTitle)
        let parsedExp = RecordingTitle.parse(expectedTitle)
        let unexpectedDeriv = parsedCand.qualifiers.filter(\.isDerivativeVersion)
            .subtracting(parsedExp.qualifiers.filter(\.isDerivativeVersion))
        if !unexpectedDeriv.isEmpty {
            return -0.42
        }
        let cand = candidateTitle.lowercased()
        for kw in originalBonusKeywords where cand.contains(kw) {
            return 0.12
        }
        return 0.0
    }

    /// Lightweight HTTP Range probe (`bytes=0-1023`) to verify a stream URL is actually playable before handing it to AVPlayer.
    /// Identifies transient connection resets / timeouts (e.g. `-1005 NSURLErrorNetworkConnectionLost`)
    /// commonly triggered by proxy keep-alive socket drops against `googlevideo.com`.
    static func isTransientNetworkError(_ error: Error?) -> Bool {
        guard let error else { return false }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain {
            switch ns.code {
            case NSURLErrorNetworkConnectionLost, NSURLErrorTimedOut, NSURLErrorCannotConnectToHost, NSURLErrorNotConnectedToInternet:
                return true
            default:
                break
            }
        }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? Error {
            return isTransientNetworkError(underlying)
        }
        return false
    }

    /// WebKit `<video>` `video-src` streams are already live-selected by YouTube's player inside WKWebView;
    /// re-probing them with a separate Range GET adds 1~3s latency and risks googlevideo connection resets.
    static func shouldSkipStreamProbe(for audio: ResolvedAudio) -> Bool {
        if audio.source == .local || audio.source == .demo {
            return true
        }
        if audio.source == .youtube && audio.providerDetail.hasPrefix("yt-webkit:video-src") {
            return true
        }
        return false
    }

    static func probePlayable(_ audio: ResolvedAudio, expectedDuration: TimeInterval? = nil) async -> StreamValidationVerdict {
        if shouldSkipStreamProbe(for: audio) {
            return .valid()
        }
        var req = request(url: audio.url, timeout: 4.5)
        req.httpMethod = "GET"
        if audio.format != .hls {
            req.setValue("bytes=0-1023", forHTTPHeaderField: "Range")
        }
        for (k, v) in audio.headers {
            req.setValue(v, forHTTPHeaderField: k)
        }
        for attempt in 0..<2 {
            let session: URLSession
            let shouldInvalidate: Bool
            if attempt == 0 {
                session = .shared
                shouldInvalidate = false
            } else {
                let cfg = URLSessionConfiguration.ephemeral
                cfg.timeoutIntervalForRequest = 4.5
                cfg.timeoutIntervalForResource = 6.0
                cfg.httpShouldUsePipelining = false
                session = URLSession(configuration: cfg)
                shouldInvalidate = true
            }
            defer {
                if shouldInvalidate {
                    session.finishTasksAndInvalidate()
                }
            }
            do {
                let (data, response) = try await session.data(for: req)
                guard let http = response as? HTTPURLResponse else {
                    return .invalid("非 HTTP 响应")
                }
                guard http.statusCode == 200 || http.statusCode == 206 else {
                    return .invalid("HTTP \(http.statusCode)")
                }
                let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
                if contentType.contains("text/html") || contentType.contains("application/json") {
                    return .invalid("返回了错误页(\(contentType))")
                }
                if audio.format == .hls {
                    let prefix = String(data: data.prefix(64), encoding: .utf8) ?? ""
                    if !prefix.contains("#EXTM3U") && !contentType.contains("mpegurl") {
                        return .invalid("无效的 HLS 索引")
                    }
                    return .valid()
                }
                if data.isEmpty {
                    return .invalid("空音频流")
                }
                let totalBytes = parseTotalLength(from: http)
                let expectedSec = expectedDuration ?? 180
                let isLongSong = expectedSec >= 75
                // 30s VIP preview MP3 @ 128kbps is ~480KB; require at least ~48kbps * expectedDuration (min 600KB)
                // so legal 64kbps AAC (Bilibili 30216) passes while 30s previews are still rejected.
                let minFullBytes = max(Int64(600_000), Int64(expectedSec * 6_000))
                if isLongSong, let totalBytes, totalBytes > 0, totalBytes < minFullBytes {
                    return .invalid("疑似 VIP 试听片段（仅 \(totalBytes / 1024) KB）")
                }
                return .valid(contentLength: totalBytes)
            } catch {
                if attempt == 0 && isTransientNetworkError(error) {
                    try? await Task.sleep(nanoseconds: 150_000_000)
                    continue
                }
                return .invalid(error.localizedDescription)
            }
        }
        return .invalid("探测失败")
    }

    private static func parseTotalLength(from http: HTTPURLResponse) -> Int64? {
        if let range = http.value(forHTTPHeaderField: "Content-Range"),
           let slash = range.lastIndex(of: "/") {
            let totalStr = String(range[range.index(after: slash)...]).trimmingCharacters(in: .whitespaces)
            if let total = Int64(totalStr) {
                return total
            }
        }
        if http.statusCode == 200,
           let lenStr = http.value(forHTTPHeaderField: "Content-Length"),
           let len = Int64(lenStr) {
            return len
        }
        return nil
    }

    /// Executes an async operation with a hard timeout; returns nil if timed out so dead instances never block the UI.
    static func withTimeout<T: Sendable>(
        seconds: TimeInterval,
        operation: @escaping @Sendable () async -> T
    ) async -> T? {
        await withTaskGroup(of: T?.self) { group in
            group.addTask {
                await operation()
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(max(seconds, 0.2) * 1_000_000_000))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    struct AudioCandidate: Identifiable, Hashable, Sendable {
        let id: String
        let title: String
        let artist: String
        let duration: TimeInterval?
        let source: ResolvedSource
        let confidence: Double
        let videoID: String?
        let neteaseSongID: Int?
        let bvid: String?
        let kuwoRid: String?
        let isLikelyNonOriginal: Bool
        let isYouTubeMusicSong: Bool

        init(
            id: String,
            title: String,
            artist: String,
            duration: TimeInterval?,
            source: ResolvedSource,
            confidence: Double,
            videoID: String?,
            neteaseSongID: Int?,
            bvid: String? = nil,
            kuwoRid: String? = nil,
            isLikelyNonOriginal: Bool = false,
            isYouTubeMusicSong: Bool = false
        ) {
            self.id = id
            self.title = title
            self.artist = artist
            self.duration = duration
            self.source = source
            self.confidence = confidence
            self.videoID = videoID
            self.neteaseSongID = neteaseSongID
            self.bvid = bvid
            self.kuwoRid = kuwoRid
            self.isLikelyNonOriginal = isLikelyNonOriginal
            self.isYouTubeMusicSong = isYouTubeMusicSong
        }
    }

    /// Streams candidate batches as each provider finishes so the user can manually pick
    /// from all available audio sources (Extension / Custom / Bilibili / NetEase / YouTube).
    static func searchCandidatesStream(for track: Track) -> AsyncStream<[AudioCandidate]> {
        let query = "\(track.title) \(track.artist)".trimmingCharacters(in: .whitespaces)
        return AsyncStream { continuation in
            guard !query.isEmpty else {
                continuation.finish()
                return
            }
            let producer = Task {
                let enabledNativeSources = Set(await GlassExtensionAudioRegistry.shared.enabledNativeAudioSources())
                let hasJSAudio = await GlassExtensionAudioRegistry.shared.hasActiveJSAudioExtensions()
                await withTaskGroup(of: [AudioCandidate].self) { group in
                    if hasJSAudio {
                        group.addTask {
                            [AudioCandidate(
                                id: "ext:\(track.id)",
                                title: track.displayTitle,
                                artist: track.displayArtist,
                                duration: track.duration,
                                source: .audioExtension,
                                confidence: 0.99,
                                videoID: track.youtubeVideoID,
                                neteaseSongID: nil,
                                bvid: nil,
                                isLikelyNonOriginal: false
                            )]
                        }
                    }
                    if CustomResolverConfig.isConfigured {
                        group.addTask {
                            [AudioCandidate(
                                id: "custom:\(track.id)",
                                title: track.displayTitle,
                                artist: track.displayArtist,
                                duration: track.duration,
                                source: .custom,
                                confidence: 0.98,
                                videoID: track.youtubeVideoID,
                                neteaseSongID: nil,
                                bvid: nil,
                                isLikelyNonOriginal: false
                            )]
                        }
                    }
                    if enabledNativeSources.contains(.bilibili) {
                        group.addTask {
                            await withTimeout(seconds: 9.0) {
                                await BilibiliAudioResolver.searchCandidates(track: track, query: query)
                            } ?? []
                        }
                    }
                    if enabledNativeSources.contains(.kuwo) {
                        group.addTask {
                            await withTimeout(seconds: 7.5) {
                                await KuwoAudioResolver.searchCandidates(track: track, query: query)
                            } ?? []
                        }
                    }
                    if enabledNativeSources.contains(.netease) {
                        group.addTask {
                            await withTimeout(seconds: 6.5) {
                                await searchNetEaseCandidates(track: track, query: query)
                            } ?? []
                        }
                    }
                    if enabledNativeSources.contains(.youtube) && NetworkRegionDetector.canUseOverseas {
                        group.addTask {
                            await withTimeout(seconds: 7.5) {
                                async let ytmTask = searchYouTubeMusicCandidates(track: track, query: query)
                                async let ytTask = searchInnerTubeCandidates(track: track, query: query)
                                let (ytm, yt) = await (ytmTask, ytTask)
                                var merged: [AudioCandidate] = []
                                var seen = Set<String>()
                                for item in ytm + yt {
                                    let key = item.videoID ?? item.id
                                    if seen.insert(key).inserted {
                                        merged.append(item)
                                    }
                                }
                                return merged
                            } ?? []
                        }
                    }
                    for await batch in group {
                        if !batch.isEmpty {
                            continuation.yield(batch)
                        }
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in
                producer.cancel()
            }
        }
    }

    static func searchCandidates(for track: Track) async -> [AudioCandidate] {
        var all: [AudioCandidate] = []
        var seen = Set<String>()
        for await batch in searchCandidatesStream(for: track) {
            for item in batch where seen.insert(item.id).inserted {
                all.append(item)
            }
        }
        await AppLogger.shared.log(.audio, "searchCandidates '\(track.title)' -> \(all.count) items")
        return all.sorted { lhs, rhs in
            if lhs.isLikelyNonOriginal != rhs.isLikelyNonOriginal {
                return !lhs.isLikelyNonOriginal
            }
            return lhs.confidence > rhs.confidence
        }
    }

    static func resolveCandidate(_ candidate: AudioCandidate, expectedDuration: TimeInterval? = nil) async -> (audio: ResolvedAudio?, failureReason: String?) {
        let resolved: ResolvedAudio?
        switch candidate.source {
        case .custom:
            let dummy = Track(id: candidate.id, title: candidate.title, artist: candidate.artist, duration: candidate.duration, youtubeVideoID: candidate.videoID)
            switch await CustomResolverProvider().resolve(track: dummy, videoID: candidate.videoID) {
            case .success(let audio): resolved = audio
            case .failure(let err): return (nil, err.message)
            }
        case .bilibili:
            guard let bvid = candidate.bvid else { return (nil, "缺少 Bilibili BVID") }
            resolved = await withTimeout(seconds: 6.0) {
                await BilibiliAudioResolver.resolveBvid(bvid)
            } ?? nil
        case .kuwo:
            guard let rid = candidate.kuwoRid else { return (nil, "缺少酷我曲目 ID") }
            resolved = await withTimeout(seconds: 7.0) {
                await KuwoAudioResolver.resolveRid(rid, expectedDuration: expectedDuration ?? candidate.duration)
            } ?? nil
        case .youtube:
            guard let vid = candidate.videoID else { return (nil, "缺少 YouTube 视频 ID") }
            resolved = await withTimeout(seconds: 24.0) {
                await innerTubeAudio(videoID: vid)
            } ?? nil
        case .piped:
            guard let vid = candidate.videoID else { return (nil, "缺少 Piped 视频 ID") }
            let dummy = Track(id: candidate.id, title: candidate.title, artist: candidate.artist, youtubeVideoID: vid)
            resolved = await withTimeout(seconds: 5.0) {
                await RealAudioService.resolveReal(track: dummy, overrideVideoID: vid)
            } ?? nil
        case .netease:
            guard let sid = candidate.neteaseSongID else { return (nil, "缺少网易云歌曲 ID") }
            resolved = await withTimeout(seconds: 6.0) {
                await resolveNetEaseSong(id: sid, fullDurationMs: candidate.duration.map { Int($0 * 1000) })
            } ?? nil
        case .meting:
            guard let sid = candidate.neteaseSongID else { return (nil, "缺少 Meting 曲目 ID") }
            resolved = await withTimeout(seconds: 6.0) {
                await resolveMetingNetEaseSong(id: sid)
            } ?? nil
        case .audioExtension:
            let dummy = Track(id: candidate.id, title: candidate.title, artist: candidate.artist, duration: candidate.duration, youtubeVideoID: candidate.videoID)
            if let extAudio = await withTimeout(seconds: 18.0, operation: {
                await GlassExtensionAudioRegistry.shared.resolveAudio(track: dummy)
            }) ?? nil {
                return (extAudio.withCandidateMetadata(candidate), nil)
            }
            return (nil, "已安装的音源扩展未能解析出有效音频流")
        default:
            return (nil, "不支持的音源类型")
        }

        guard let resolved else {
            return (nil, "该音源未返回可播放地址（可能受 VIP / 版权或网络代理限制）")
        }
        let verdict = await probePlayable(resolved, expectedDuration: expectedDuration ?? candidate.duration)
        if !verdict.isValid {
            await AudioDiagnosticsStore.shared.recordFailure(provider: candidate.source.label, reason: verdict.reason)
            return (nil, "音源无效：\(verdict.reason)")
        }
        return (resolved.withCandidateMetadata(candidate), nil)
    }

    /// Testable parser for YouTube Music (`music.youtube.com/youtubei/v1/search`, WEB_REMIX Songs filter).
    static func parseYouTubeMusicSearchResults(
        from json: [String: Any],
        track: Track,
        query: String,
        limit: Int = 8
    ) -> [AudioCandidate] {
        var results: [AudioCandidate] = []
        var seenVideoIDs = Set<String>()

        func extractVideoID(from renderer: [String: Any]) -> String? {
            if let pid = (renderer["playlistItemData"] as? [String: Any])?["videoId"] as? String, !pid.isEmpty {
                return pid
            }
            if let overlay = renderer["overlay"] as? [String: Any],
               let thumb = overlay["musicItemThumbnailOverlayRenderer"] as? [String: Any],
               let content = thumb["content"] as? [String: Any],
               let btn = content["musicPlayButtonRenderer"] as? [String: Any],
               let nav = btn["playNavigationEndpoint"] as? [String: Any],
               let watch = nav["watchEndpoint"] as? [String: Any],
               let vid = watch["videoId"] as? String, !vid.isEmpty {
                return vid
            }
            if let flexCols = renderer["flexColumns"] as? [[String: Any]],
               let first = flexCols.first?["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any],
               let runs = (first["text"] as? [String: Any])?["runs"] as? [[String: Any]],
               let nav = runs.first?["navigationEndpoint"] as? [String: Any],
               let watch = nav["watchEndpoint"] as? [String: Any],
               let vid = watch["videoId"] as? String, !vid.isEmpty {
                return vid
            }
            return nil
        }

        func isArtistPageRun(_ run: [String: Any]) -> Bool {
            guard let nav = run["navigationEndpoint"] as? [String: Any],
                  let browse = nav["browseEndpoint"] as? [String: Any],
                  let supported = browse["browseEndpointContextSupportedConfigs"] as? [String: Any],
                  let musicConfig = supported["browseEndpointContextMusicConfig"] as? [String: Any],
                  let pageType = musicConfig["pageType"] as? String else {
                return false
            }
            return pageType == "MUSIC_PAGE_TYPE_ARTIST"
        }

        func visit(_ node: Any) {
            guard results.count < limit else { return }
            if let dict = node as? [String: Any] {
                if let renderer = dict["musicResponsiveListItemRenderer"] as? [String: Any],
                   let vid = extractVideoID(from: renderer),
                   seenVideoIDs.insert(vid).inserted {
                    let flexCols = renderer["flexColumns"] as? [[String: Any]] ?? []
                    let titleRuns = ((flexCols.first?["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any])?["text"] as? [String: Any])?["runs"] as? [[String: Any]]
                    let title = titleRuns?.compactMap { $0["text"] as? String }.joined().trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    guard !title.isEmpty else { return }

                    var artistParts: [String] = []
                    var fallbackArtist = ""
                    var dur: TimeInterval? = nil

                    if flexCols.count > 1,
                       let metaRuns = ((flexCols[1]["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any])?["text"] as? [String: Any])?["runs"] as? [[String: Any]] {
                        for run in metaRuns.reversed() {
                            if let txt = run["text"] as? String, let parsed = parseColonDuration(txt.trimmingCharacters(in: .whitespacesAndNewlines)) {
                                dur = parsed
                                break
                            }
                        }
                        let ignoreTokens: Set<String> = ["•", "·", "song", "歌曲", "video", "视频", "single", "单曲", "album", "专辑", "ep"]
                        for run in metaRuns {
                            guard let rawText = run["text"] as? String else { continue }
                            let cleaned = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !cleaned.isEmpty else { continue }
                            if isArtistPageRun(run) {
                                artistParts.append(cleaned)
                                continue
                            }
                            let lower = cleaned.lowercased()
                            if ignoreTokens.contains(lower) || parseColonDuration(cleaned) != nil { continue }
                            if lower.contains("views") || lower.contains("plays") || lower.contains("次播放") || lower.contains("观看") { continue }
                            if fallbackArtist.isEmpty {
                                fallbackArtist = cleaned
                            }
                        }
                    }

                    // Never forge `track.artist` when YTM omits an artist run — fabricating the expected
                    // artist causes unknown/cover tracks to falsely pass original-artist verification.
                    let artist = artistParts.isEmpty ? fallbackArtist : artistParts.joined(separator: " / ")
                    let nonOrig = isLikelyNonOriginal(candidateTitle: title, expectedTitle: track.title)
                    var conf: Double
                    if !track.title.isEmpty {
                        conf = RealAudioService.score(
                            candidateTitle: title,
                            uploader: artist,
                            duration: dur,
                            expectedTitle: track.title,
                            expectedArtist: track.artist,
                            expectedAlbum: track.album,
                            expectedDuration: track.duration
                        )
                    } else {
                        conf = RealAudioService.scoreQueryMatch(
                            candidateTitle: title,
                            uploader: artist,
                            duration: dur,
                            rawQuery: query,
                            expectedDuration: track.duration
                        )
                    }
                    conf += originalityAdjustment(candidateTitle: title, expectedTitle: track.title)
                    let artistMatched = track.artist.isEmpty
                        || RealAudioService.matchesExpectedArtist(candidateTitle: title, uploader: artist, expectedArtist: track.artist)
                    if !nonOrig && artistMatched {
                        conf += 0.08
                    }
                    conf = min(1.0, max(0.05, conf))

                    results.append(AudioCandidate(
                        id: "ytm:\(vid)",
                        title: title,
                        artist: artist,
                        duration: dur,
                        source: .youtube,
                        confidence: conf,
                        videoID: vid,
                        neteaseSongID: nil,
                        bvid: nil,
                        isLikelyNonOriginal: nonOrig,
                        isYouTubeMusicSong: true
                    ))
                    return
                }
                for value in dict.values {
                    visit(value)
                }
            } else if let arr = node as? [Any] {
                for item in arr {
                    visit(item)
                }
            }
        }

        visit(json)
        return results
    }

    private static func searchYouTubeMusicCandidates(track: Track, query: String) async -> [AudioCandidate] {
        guard let url = URL(string: "https://music.youtube.com/youtubei/v1/search?key=\(innerTubeKey)&prettyPrint=false") else { return [] }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 5.0
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(BilibiliAudioResolver.desktopUA, forHTTPHeaderField: "User-Agent")
        req.setValue("https://music.youtube.com", forHTTPHeaderField: "Origin")
        req.setValue("https://music.youtube.com/", forHTTPHeaderField: "Referer")
        req.setValue("67", forHTTPHeaderField: "X-YouTube-Client-Name")
        req.setValue("1.20250501.01.00", forHTTPHeaderField: "X-YouTube-Client-Version")
        if YouTubeAuthHelper.hasCompleteSession() {
            for (k, v) in YouTubeAuthHelper.authHeaders(origin: "https://music.youtube.com") {
                req.setValue(v, forHTTPHeaderField: k)
            }
        }
        let body: [String: Any] = [
            "context": [
                "client": [
                    "clientName": "WEB_REMIX",
                    "clientVersion": "1.20250501.01.00",
                    "hl": "zh-CN",
                    "gl": "US",
                ]
            ],
            "query": query,
            // YouTube Music official "Songs" shelf filter (excludes most music videos / vlogs).
            "params": "EgWKAQIIAWoKEAkQBRAKEAMQBA%3D%3D",
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        return parseYouTubeMusicSearchResults(from: json, track: track, query: query, limit: 8)
    }

    private static func searchInnerTubeCandidates(track: Track, query: String) async -> [AudioCandidate] {
        guard let url = URL(string: "https://www.youtube.com/youtubei/v1/search?key=\(innerTubeKey)") else { return [] }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 4.0
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "context": ["client": ["clientName": "WEB", "clientVersion": "2.20240111.09.00"]],
            "query": query,
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        guard
            let contents = json["contents"] as? [String: Any],
            let twoCol = contents["twoColumnSearchResultsRenderer"] as? [String: Any],
            let primary = twoCol["primaryContents"] as? [String: Any],
            let sectionList = primary["sectionListRenderer"] as? [String: Any],
            let sections = sectionList["contents"] as? [[String: Any]]
        else { return [] }
        var results: [AudioCandidate] = []
        for section in sections {
            guard let itemSection = section["itemSectionRenderer"] as? [String: Any],
                  let items = itemSection["contents"] as? [[String: Any]] else { continue }
            for item in items {
                guard let renderer = item["videoRenderer"] as? [String: Any],
                      let vid = renderer["videoId"] as? String, !vid.isEmpty else { continue }
                let titleRuns = (renderer["title"] as? [String: Any])?["runs"] as? [[String: Any]]
                let title = titleRuns?.compactMap { $0["text"] as? String }.joined() ?? track.title
                let ownerRuns = (renderer["ownerText"] as? [String: Any])?["runs"] as? [[String: Any]]
                let uploader = ownerRuns?.compactMap { $0["text"] as? String }.joined() ?? track.artist
                let durText = (renderer["lengthText"] as? [String: Any])?["simpleText"] as? String
                let dur = parseColonDuration(durText)
                let nonOrig = isLikelyNonOriginal(candidateTitle: title, expectedTitle: track.title)
                var conf: Double
                if !track.title.isEmpty {
                    conf = RealAudioService.score(
                        candidateTitle: title,
                        uploader: uploader,
                        duration: dur,
                        expectedTitle: track.title,
                        expectedArtist: track.artist,
                        expectedAlbum: track.album,
                        expectedDuration: track.duration
                    )
                } else {
                    conf = RealAudioService.scoreQueryMatch(
                        candidateTitle: title, uploader: uploader, duration: dur, rawQuery: query, expectedDuration: track.duration
                    )
                }
                conf = min(1.0, max(0.05, conf + originalityAdjustment(candidateTitle: title, expectedTitle: track.title)))
                results.append(AudioCandidate(
                    id: "yt:\(vid)",
                    title: title,
                    artist: uploader,
                    duration: dur,
                    source: .youtube,
                    confidence: conf,
                    videoID: vid,
                    neteaseSongID: nil,
                    bvid: nil,
                    isLikelyNonOriginal: nonOrig
                ))
                if results.count >= 5 { break }
            }
            if results.count >= 5 { break }
        }
        return results
    }

    private static func parseColonDuration(_ raw: String?) -> TimeInterval? {
        guard let raw, !raw.isEmpty else { return nil }
        let parts = raw.split(separator: ":").compactMap { Double($0) }
        if parts.count == 2 { return parts[0] * 60 + parts[1] }
        if parts.count == 3 { return parts[0] * 3600 + parts[1] * 60 + parts[2] }
        return nil
    }

    private static func searchNetEaseCandidates(track: Track, query: String) async -> [AudioCandidate] {
        let effectiveQuery = ArtistNormalizer.audioSearchQuery(title: track.title, artist: track.artist)
        let q = effectiveQuery.isEmpty ? query : effectiveQuery
        guard let encoded = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://music.163.com/api/search/get/web?s=\(encoded)&type=1&offset=0&limit=12") else { return [] }
        var req = request(url: url, timeout: 8)
        req.setValue("https://music.163.com", forHTTPHeaderField: "Referer")
        req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        if let cookie = neteaseCookieHeader() {
            req.setValue(cookie, forHTTPHeaderField: "Cookie")
        }
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let resp = try? JSONDecoder().decode(NetEaseSearchResponse.self, from: data) else { return [] }
        return (resp.result?.songs ?? []).compactMap { song in
            guard let sid = song.id else { return nil }
            let rawTitle = song.name ?? track.title
            let artist = ArtistNormalizer.normalize((song.artists ?? []).compactMap { $0.name }.joined(separator: " / "))
            let dur = song.duration.map { TimeInterval($0) / 1000.0 }
            let nonOrig = isLikelyNonOriginal(candidateTitle: rawTitle, expectedTitle: track.title)
            var conf = RealAudioService.scoreQueryMatch(candidateTitle: rawTitle, uploader: artist, duration: dur, rawQuery: q, expectedDuration: track.duration)
            conf += originalityAdjustment(candidateTitle: rawTitle, expectedTitle: track.title)
            conf = min(1.0, max(0.05, conf))
            guard conf >= 0.25 else { return nil }
            return AudioCandidate(id: "ne:\(sid)", title: rawTitle, artist: artist, duration: dur, source: .netease, confidence: conf, videoID: nil, neteaseSongID: sid, isLikelyNonOriginal: nonOrig)
        }
    }

    static func neteaseCookieHeader() -> String? {
        let cookie = KeychainStore.readOrMigrate(
            keychainKey: "GlassMusic.netease.cookie",
            legacyDefaultsKey: "GlassMusic.plugin.netease.cookie"
        )?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let cookie, !cookie.isEmpty else { return nil }
        return cookie.contains("MUSIC_U=") ? cookie : "MUSIC_U=\(cookie)"
    }

    private static func resolveNetEaseSong(id: Int, fullDurationMs: Int?) async -> ResolvedAudio? {
        let baseCookie = "os=pc; appver=2.9.7"
        let cookie: String
        if let userCookie = neteaseCookieHeader() {
            cookie = "\(baseCookie); \(userCookie)"
        } else {
            cookie = baseCookie
        }

        // Helper to validate a NetEase player item against VIP free-trial heuristics.
        let evaluateItem: (NetEasePlayerItem) -> ResolvedAudio? = { item in
            guard let str = item.url, !str.isEmpty,
                  let audioURL = URL(string: str.replacingOccurrences(of: "http://", with: "https://")) else {
                return nil
            }
            let hasTrialMeta = item.isFreeTrial || str.lowercased().contains("jd-musicrep-ts")
            let expectedMs = fullDurationMs ?? 0
            let actualMs = item.time ?? 0
            let isShortTrial: Bool = {
                guard actualMs > 0 else { return false }
                if expectedMs > 60_000 {
                    return actualMs <= 55_000 || Double(actualMs) < Double(expectedMs) * 0.55
                }
                return actualMs <= 55_000
            }()
            guard !hasTrialMeta && !isShortTrial else { return nil }
            return ResolvedAudio(
                url: audioURL,
                source: .netease,
                format: .mp3,
                providerDetail: "netease:\(id)",
                headers: ["Referer": "https://music.163.com/"]
            )
        }

        // Tier 1 & 2: v0 player/url with bitrate fallback (320k -> 128k).
        // Many unauthenticated tracks return url=null at 320k but return a full playable MP3 at 128k.
        let v0Endpoints = [
            "https://music.163.com/api/song/enhance/player/url?ids=%5B\(id)%5D&br=320000",
            "https://music.163.com/api/song/enhance/player/url?ids=%5B\(id)%5D&br=128000",
            "https://music.163.com/api/song/enhance/player/url/v1?ids=%5B\(id)%5D&level=standard&encodeType=mp3",
        ]
        var sawTrial = false
        for ep in v0Endpoints {
            guard let url = URL(string: ep) else { continue }
            var req = request(url: url, timeout: 6)
            req.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
            req.setValue(BilibiliAudioResolver.desktopUA, forHTTPHeaderField: "User-Agent")
            req.setValue(cookie, forHTTPHeaderField: "Cookie")
            guard let (data, resp) = try? await URLSession.shared.data(for: req),
                  let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  data.first == UInt8(ascii: "{"),
                  let decoded = try? JSONDecoder().decode(NetEasePlayerResponse.self, from: data),
                  let item = decoded.data?.first else {
                continue
            }
            if item.isFreeTrial || (item.url?.lowercased().contains("jd-musicrep-ts") ?? false) {
                sawTrial = true
                continue
            }
            if let resolved = evaluateItem(item) {
                await AudioDiagnosticsStore.shared.recordSuccess(provider: resolved.providerDetail)
                return resolved
            }
        }

        // Tier 3: Public outer redirect URL (only when not explicitly flagged as VIP trial).
        if !sawTrial, let outerURL = URL(string: "https://music.163.com/song/media/outer/url?id=\(id).mp3") {
            let candidate = ResolvedAudio(
                url: outerURL,
                source: .netease,
                format: .mp3,
                providerDetail: "netease-outer:\(id)",
                headers: ["Referer": "https://music.163.com/", "User-Agent": BilibiliAudioResolver.desktopUA]
            )
            let expectedSec = fullDurationMs.map { TimeInterval($0) / 1000.0 }
            let verdict = await probePlayable(candidate, expectedDuration: expectedSec)
            if verdict.isValid {
                await AudioDiagnosticsStore.shared.recordSuccess(provider: candidate.providerDetail)
                return candidate
            }
        }

        if sawTrial {
            await AudioDiagnosticsStore.shared.recordFailure(provider: "NetEase", reason: "已过滤网易云 VIP 试听片段(\(id))")
        }
        return nil
    }

    // MARK: - Meting Public Music Aggregator Fallback

    private static func resolveMetingNetEaseSong(id: Int, expectedDuration: TimeInterval? = nil) async -> ResolvedAudio? {
        let endpoints = [
            "https://api.injahow.cn/meting/?server=netease&type=url&id=\(id)",
            "https://meting.qjqq.cn/api.php?server=netease&type=url&id=\(id)",
        ]
        for ep in endpoints {
            guard let url = URL(string: ep) else { continue }
            let candidate = ResolvedAudio(
                url: url,
                source: .meting,
                format: .mp3,
                providerDetail: "meting:ne:\(id)",
                headers: ["User-Agent": BilibiliAudioResolver.desktopUA]
            )
            let verdict = await probePlayable(candidate, expectedDuration: expectedDuration)
            if verdict.isValid {
                await AudioDiagnosticsStore.shared.recordSuccess(provider: candidate.providerDetail)
                return candidate
            }
        }
        return nil
    }

    static func resolveViaMeting(track: Track, query: String) async -> ResolvedAudio? {
        let candidates = await searchNetEaseCandidates(track: track, query: query)
            .filter { !$0.isLikelyNonOriginal }
        for cand in candidates.prefix(4) {
            guard let sid = cand.neteaseSongID else { continue }
            if let audio = await resolveMetingNetEaseSong(id: sid, expectedDuration: track.duration) {
                return audio
            }
        }
        await AudioDiagnosticsStore.shared.recordFailure(provider: "Meting", reason: "未找到可用完整音频流")
        return nil
    }

    // MARK: - Piped stream selection

    /// Prefer MP4/M4A (AAC) — the only audio container AVPlayer reliably
    /// plays. Never return an opus/webm URL as the first choice.
    /// itag 140 (AAC 128k) wins outright; otherwise highest bitrate wins.
    static func bestMP4AudioURL(from streams: [PipedAudioStream]?) -> URL? {
        guard let streams, !streams.isEmpty else { return nil }
        let mp4 = streams.filter { stream in
            let mime = stream.mimeType ?? ""
            let format = stream.format ?? ""
            return mime.lowercased().contains("mp4") || format.uppercased().contains("M4A")
        }
        if mp4.isEmpty { return nil }
        let sorted = mp4.sorted { first, second in
            let firstIs140 = first.itag == 140
            let secondIs140 = second.itag == 140
            if firstIs140 != secondIs140 { return firstIs140 }
            return (first.bitrate ?? 0) > (second.bitrate ?? 0)
        }
        if let best = sorted.first, let urlString = best.url, let url = URL(string: urlString) {
            return url
        }
        return nil
    }

    // MARK: - YouTube InnerTube (multi-client AAC + HLS)

    private struct InnerTubeClientProfile: Sendable {
        let name: String
        let clientID: String
        let version: String
        let userAgent: String
        let deviceMake: String?
        let deviceModel: String?
        let osName: String?
        let osVersion: String?
        let androidSdkVersion: Int?
        let embedURL: String?
        let supportsWebAuth: Bool
    }

    private static let innerTubeClients: [InnerTubeClientProfile] = [
        InnerTubeClientProfile(
            name: "ANDROID_VR", clientID: "28", version: "1.65.10",
            userAgent: "com.google.android.apps.youtube.vr.oculus/1.65.10 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip",
            deviceMake: "Oculus", deviceModel: "Quest 3", osName: "Android", osVersion: "12L",
            androidSdkVersion: 32, embedURL: nil, supportsWebAuth: false
        ),
        InnerTubeClientProfile(
            name: "IOS", clientID: "5", version: "20.11.6",
            userAgent: "com.google.ios.youtube/20.11.6 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)",
            deviceMake: "Apple", deviceModel: "iPhone16,2", osName: "iPhone", osVersion: "18.3.2",
            androidSdkVersion: nil, embedURL: nil, supportsWebAuth: false
        ),
        InnerTubeClientProfile(
            name: "IOS_MUSIC", clientID: "26", version: "8.12.50",
            userAgent: "com.google.ios.youtubemusic/8.12.50 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)",
            deviceMake: "Apple", deviceModel: "iPhone16,2", osName: "iPhone", osVersion: "18.3.2",
            androidSdkVersion: nil, embedURL: nil, supportsWebAuth: false
        ),
        InnerTubeClientProfile(
            name: "WEB_REMIX", clientID: "67", version: "1.20250501.01.00",
            userAgent: BilibiliAudioResolver.desktopUA,
            deviceMake: "", deviceModel: "", osName: "Mac", osVersion: "14",
            androidSdkVersion: nil, embedURL: nil, supportsWebAuth: true
        ),
        InnerTubeClientProfile(
            name: "TVHTML5", clientID: "7", version: "7.20250501.10.00",
            userAgent: "Mozilla/5.0 (SMART-TV; LINUX; Tizen 7.0) AppleWebKit/537.36 (KHTML, like Gecko) 94.0.4606.31/7.0 TV Safari/537.36",
            deviceMake: "", deviceModel: "", osName: "Tizen", osVersion: "7.0",
            androidSdkVersion: nil, embedURL: nil, supportsWebAuth: true
        ),
        InnerTubeClientProfile(
            name: "TVHTML5_SIMPLY_EMBEDDED_PLAYER", clientID: "85", version: "2.0",
            userAgent: "Mozilla/5.0 (SMART-TV; LINUX; Tizen 7.0) AppleWebKit/537.36 (KHTML, like Gecko) 94.0.4606.31/7.0 TV Safari/537.36",
            deviceMake: "", deviceModel: "", osName: "Tizen", osVersion: "7.0",
            androidSdkVersion: nil, embedURL: "https://www.youtube.com/", supportsWebAuth: true
        ),
        InnerTubeClientProfile(
            name: "WEB_EMBEDDED_PLAYER", clientID: "56", version: "1.20250501.00.00",
            userAgent: BilibiliAudioResolver.desktopUA,
            deviceMake: "", deviceModel: "", osName: "Mac", osVersion: "14",
            androidSdkVersion: nil, embedURL: "https://www.youtube.com/", supportsWebAuth: true
        ),
        InnerTubeClientProfile(
            name: "MWEB", clientID: "2", version: "2.20250501.00.00",
            userAgent: "Mozilla/5.0 (iPhone; CPU iPhone OS 18_3 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.3 Mobile/15E148 Safari/604.1",
            deviceMake: "Apple", deviceModel: "iPhone", osName: "iOS", osVersion: "18.3",
            androidSdkVersion: nil, embedURL: nil, supportsWebAuth: true
        ),
    ]

    private actor VisitorDataCache {
        private var value: String?
        private var fetchedAt: Date = .distantPast

        func getIfFresh(maxAge: TimeInterval = 1800) -> String? {
            guard let value, !value.isEmpty, Date().timeIntervalSince(fetchedAt) < maxAge else {
                return nil
            }
            return value
        }

        func set(_ newValue: String) {
            self.value = newValue
            self.fetchedAt = Date()
        }
    }

    private static let visitorDataCache = VisitorDataCache()

    /// Lightweight anonymous visitorData fetch (InnerTune / yt-dlp pattern) to reduce LOGIN_REQUIRED rejections.
    static func fetchYouTubeVisitorData() async -> String? {
        if let cached = await visitorDataCache.getIfFresh() {
            return cached
        }
        guard let url = URL(string: "https://www.youtube.com/youtubei/v1/visitor_id?key=\(innerTubeKey)&prettyPrint=false") else {
            return nil
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 3.0
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("2", forHTTPHeaderField: "X-Goog-Api-Format-Version")
        let body: [String: Any] = [
            "context": [
                "client": [
                    "clientName": "WEB",
                    "clientVersion": "2.20250501.00.00",
                    "hl": "en",
                    "gl": "US",
                ]
            ]
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let responseContext = json["responseContext"] as? [String: Any],
              let visitorData = responseContext["visitorData"] as? String,
              !visitorData.isEmpty else {
            return nil
        }
        await visitorDataCache.set(visitorData)
        return visitorData
    }

    private actor YouTubeResolveCache {
        private struct CandidateEntry {
            let candidate: AudioCandidate
            let storedAt: Date
        }
        private struct StreamEntry {
            let audio: ResolvedAudio
            let storedAt: Date
        }

        private var candidates: [String: CandidateEntry] = [:]
        private var streams: [String: StreamEntry] = [:]

        func cachedCandidate(for key: String, maxAge: TimeInterval = 7200) -> AudioCandidate? {
            guard let entry = candidates[key] else { return nil }
            if Date().timeIntervalSince(entry.storedAt) > maxAge {
                candidates.removeValue(forKey: key)
                return nil
            }
            return entry.candidate
        }

        func storeCandidate(_ candidate: AudioCandidate, for key: String) {
            if candidates.count >= 256 { candidates.removeAll() }
            candidates[key] = CandidateEntry(candidate: candidate, storedAt: Date())
        }

        func cachedStream(for videoID: String, maxAge: TimeInterval = 600) -> ResolvedAudio? {
            guard let entry = streams[videoID] else { return nil }
            // WebKit progressive googlevideo URLs expire/drop rapidly behind proxies (~60s);
            // cap their cache lifetime to 45s so track switches never hit stale -1005 hot-links.
            let effectiveMaxAge = entry.audio.providerDetail.hasPrefix("yt-webkit:")
                ? min(maxAge, 45)
                : maxAge
            if Date().timeIntervalSince(entry.storedAt) > effectiveMaxAge {
                streams.removeValue(forKey: videoID)
                return nil
            }
            return entry.audio
        }

        func storeStream(_ audio: ResolvedAudio, for videoID: String) {
            if streams.count >= 128 { streams.removeAll() }
            streams[videoID] = StreamEntry(audio: audio, storedAt: Date())
        }

        func invalidateStream(for videoID: String) {
            streams.removeValue(forKey: videoID)
        }
    }

    private static let youtubeResolveCache = YouTubeResolveCache()

    /// Extracts the 11-character YouTube video ID from `providerDetail`
    /// (e.g. `yt-webkit:video-src(aacMP4):mpZwx5YJY-M`, `yt-pure:ios:mpZwx5YJY-M`).
    nonisolated static func extractYouTubeVideoID(from providerDetail: String) -> String? {
        guard let lastSegment = providerDetail.split(separator: ":").last else { return nil }
        let candidate = String(lastSegment).trimmingCharacters(in: .whitespacesAndNewlines)
        guard candidate.count == 11 else { return nil }
        let valid = candidate.unicodeScalars.allSatisfy { scalar in
            (scalar >= "a" && scalar <= "z")
                || (scalar >= "A" && scalar <= "Z")
                || (scalar >= "0" && scalar <= "9")
                || scalar == "-" || scalar == "_"
        }
        return valid ? candidate : nil
    }

    /// Invalidates the cached stream URL for a YouTube video and extracts a fresh CDN URL
    /// (used when a brand-new connection immediately drops with `-1005` on a bad edge host).
    static func refreshYouTubeStream(for resolved: ResolvedAudio) async -> ResolvedAudio? {
        guard resolved.source == .youtube,
              let videoID = extractYouTubeVideoID(from: resolved.providerDetail) else {
            return nil
        }
        await youtubeResolveCache.invalidateStream(for: videoID)
        await AppLogger.shared.log(.audio, "YouTube refreshing stream for \(videoID) after hot-link failure")
        guard let fresh = await innerTubeAudio(videoID: videoID) else {
            return nil
        }
        await youtubeResolveCache.storeStream(fresh, for: videoID)
        return ResolvedAudio(
            url: fresh.url,
            source: fresh.source,
            format: fresh.format,
            providerDetail: fresh.providerDetail,
            headers: fresh.headers,
            candidateID: resolved.candidateID ?? fresh.candidateID,
            sourceTitle: resolved.sourceTitle ?? fresh.sourceTitle,
            sourceArtist: resolved.sourceArtist ?? fresh.sourceArtist
        )
    }

    static func resolveViaInnerTube(
        query: String,
        expectedTitle: String = "",
        expectedArtist: String = "",
        expectedDuration: TimeInterval? = nil,
        knownVideoID: String? = nil,
        isPrewarm: Bool = false
    ) async -> ResolvedAudio? {
        let queryCacheKey = "\(expectedTitle.lowercased())|\(expectedArtist.lowercased())|\(query.lowercased())"
        if let knownVideoID, !knownVideoID.isEmpty {
            if let cached = await youtubeResolveCache.cachedStream(for: knownVideoID) {
                await AppLogger.shared.log(.audio, "YouTube stream cache hit \(knownVideoID)")
                return cached
            }
            if let audio = await innerTubeAudio(videoID: knownVideoID, isPrewarm: isPrewarm) {
                let alreadyValidated = audio.providerDetail.hasPrefix("yt-pure:") || audio.providerDetail.hasPrefix("yt-webkit:")
                if alreadyValidated {
                    await youtubeResolveCache.storeStream(audio, for: knownVideoID)
                    return audio
                }
                let verdict = await probePlayable(audio, expectedDuration: expectedDuration)
                if verdict.isValid {
                    await youtubeResolveCache.storeStream(audio, for: knownVideoID)
                    return audio
                }
                await AudioDiagnosticsStore.shared.recordFailure(provider: "YouTube", reason: "探活未通过：\(verdict.reason)")
            }
        }
        if let cachedCand = await youtubeResolveCache.cachedCandidate(for: queryCacheKey),
           let cachedVID = cachedCand.videoID, !cachedVID.isEmpty {
            if let cachedStream = await youtubeResolveCache.cachedStream(for: cachedVID) {
                await AppLogger.shared.log(.audio, "YouTube instant cache hit \(cachedVID) for '\(expectedTitle)'")
                return cachedStream.withCandidateMetadata(cachedCand)
            }
            if let audio = await innerTubeAudio(videoID: cachedVID, isPrewarm: isPrewarm) {
                let alreadyValidated = audio.providerDetail.hasPrefix("yt-pure:") || audio.providerDetail.hasPrefix("yt-webkit:")
                let isValid: Bool
                if alreadyValidated {
                    isValid = true
                } else {
                    isValid = (await probePlayable(audio, expectedDuration: expectedDuration)).isValid
                }
                if isValid {
                    await youtubeResolveCache.storeStream(audio, for: cachedVID)
                    await AppLogger.shared.log(.audio, "YouTube videoID-cache hit \(cachedVID) via \(audio.providerDetail)")
                    return audio.withCandidateMetadata(cachedCand)
                }
            }
        }
        let targetTrack = Track(
            id: "yt-lookup",
            title: expectedTitle.isEmpty ? query : expectedTitle,
            artist: expectedArtist,
            duration: expectedDuration
        )
        let expectedArtists = await expandedArtistAliases(for: expectedArtist)
        var searchQueries = [query]
        if !expectedTitle.isEmpty {
            let primaryArtist = ArtistNormalizer.primaryArtist(from: expectedArtist)
            let strippedTitle = BilibiliAudioResolver.stripParentheticalSubtitle(ArtistNormalizer.cleanTitleForSearch(expectedTitle))
            if !strippedTitle.isEmpty, strippedTitle != expectedTitle {
                let strippedQ = ArtistNormalizer.audioSearchQuery(title: strippedTitle, artist: primaryArtist)
                if !strippedQ.isEmpty && !searchQueries.contains(strippedQ) {
                    searchQueries.append(strippedQ)
                }
            }
            if !primaryArtist.isEmpty, primaryArtist.lowercased() != expectedArtist.lowercased() {
                let primaryQ = ArtistNormalizer.audioSearchQuery(title: expectedTitle, artist: primaryArtist)
                if !primaryQ.isEmpty && !searchQueries.contains(primaryQ) {
                    searchQueries.append(primaryQ)
                }
            }
            if let latin = ArtistNormalizer.preferredLatinArtistAlias(for: expectedArtist) {
                let alt = ArtistNormalizer.audioSearchQuery(title: strippedTitle.isEmpty ? expectedTitle : strippedTitle, artist: latin)
                if !alt.isEmpty && !searchQueries.contains(alt) {
                    searchQueries.append(alt)
                }
            } else {
                for alias in expectedArtists where alias.lowercased() != expectedArtist.lowercased() && alias.unicodeScalars.allSatisfy({ $0.isASCII }) {
                    let alt = ArtistNormalizer.audioSearchQuery(title: strippedTitle.isEmpty ? expectedTitle : strippedTitle, artist: alias)
                    if !alt.isEmpty && !searchQueries.contains(alt) {
                        searchQueries.append(alt)
                        break
                    }
                }
            }
        }
        if searchQueries.count > 4 {
            searchQueries = Array(searchQueries.prefix(4))
        }

        let strippedExpectedCore = BilibiliAudioResolver.stripParentheticalSubtitle(ArtistNormalizer.cleanTitleForSearch(expectedTitle))
        func filterQualified(
            _ batch: [AudioCandidate],
            minConfidence: Double,
            maxDurationDiff: TimeInterval,
            requireArtistMatch: Bool
        ) -> [AudioCandidate] {
            var out: [AudioCandidate] = []
            for cand in batch {
                guard !cand.isLikelyNonOriginal else { continue }
                if !expectedTitle.isEmpty && cand.confidence < minConfidence { continue }
                if let exp = expectedDuration, exp >= 40, let dur = cand.duration, abs(dur - exp) > maxDurationDiff {
                    continue
                }
                let artistOK = RealAudioService.matchesAnyExpectedArtist(
                    candidateTitle: cand.title,
                    uploader: cand.artist,
                    expectedArtists: expectedArtists
                )
                if requireArtistMatch && !expectedArtists.isEmpty {
                    guard artistOK else { continue }
                } else {
                    let normCandTitle = RealAudioService.normalised(cand.title)
                    let normExpected = RealAudioService.normalised(expectedTitle)
                    let normCore = RealAudioService.normalised(strippedExpectedCore)
                    let titleMatched = (!normExpected.isEmpty && normCandTitle.contains(normExpected))
                        || (!normCore.isEmpty && normCore.count >= 2 && normCandTitle.contains(normCore))
                    let strongTitleDurationMatch: Bool = {
                        guard let exp = expectedDuration, exp >= 40, let dur = cand.duration else { return false }
                        return abs(dur - exp) <= 8 && titleMatched
                    }()
                    guard artistOK || strongTitleDurationMatch else { continue }
                }
                out.append(cand)
            }
            return out
        }

        var scored: [AudioCandidate] = []
        var seenVideoIDs = Set<String>()
        var rawYTMCount = 0
        var rawYTCount = 0
        var rawPool: [AudioCandidate] = []
        let allowVideoFallback = AudioSourcePriorityStore.allowYouTubeVideoFallback

        func ingest(_ batch: [AudioCandidate], minConfidence: Double, maxDurationDiff: TimeInterval, requireArtistMatch: Bool) {
            let qualified = filterQualified(
                batch,
                minConfidence: minConfidence,
                maxDurationDiff: maxDurationDiff,
                requireArtistMatch: requireArtistMatch
            )
            for cand in qualified {
                guard let vid = cand.videoID, seenVideoIDs.insert(vid).inserted else { continue }
                scored.append(cand)
            }
        }

        let highConfidenceThreshold = 0.85
        func hasHighConfidenceOriginal() -> Bool {
            scored.contains { $0.confidence >= highConfidenceThreshold }
        }

        // Phase 1 + Primary Parallel Phase 2:
        // When video fallback is enabled, query [YTM-Songs] and [YT-Video] in parallel for the primary
        // query so a mediocre/cover YTM hit never blocks a 100%-matched original artist track.
        if let firstQuery = searchQueries.first {
            if allowVideoFallback {
                async let ytmBatchTask = searchYouTubeMusicCandidates(track: targetTrack, query: firstQuery)
                async let ytBatchTask = searchInnerTubeCandidates(track: targetTrack, query: firstQuery)
                let (ytmBatch, ytBatch) = await (ytmBatchTask, ytBatchTask)
                rawYTMCount += ytmBatch.count
                rawYTCount += ytBatch.count
                rawPool.append(contentsOf: ytmBatch)
                rawPool.append(contentsOf: ytBatch)
                ingest(ytmBatch, minConfidence: 0.45, maxDurationDiff: 25, requireArtistMatch: true)
                ingest(ytBatch, minConfidence: 0.40, maxDurationDiff: 28, requireArtistMatch: true)
            } else {
                let ytmBatch = await searchYouTubeMusicCandidates(track: targetTrack, query: firstQuery)
                rawYTMCount += ytmBatch.count
                rawPool.append(contentsOf: ytmBatch)
                ingest(ytmBatch, minConfidence: 0.45, maxDurationDiff: 25, requireArtistMatch: true)
            }
        }

        // Additional query variants if the primary pass did not yet yield a high-confidence original-artist hit.
        if !hasHighConfidenceOriginal(), searchQueries.count > 1 {
            for q in searchQueries.dropFirst() {
                if allowVideoFallback {
                    async let ytmBatchTask = searchYouTubeMusicCandidates(track: targetTrack, query: q)
                    async let ytBatchTask = searchInnerTubeCandidates(track: targetTrack, query: q)
                    let (ytmBatch, ytBatch) = await (ytmBatchTask, ytBatchTask)
                    rawYTMCount += ytmBatch.count
                    rawYTCount += ytBatch.count
                    rawPool.append(contentsOf: ytmBatch)
                    rawPool.append(contentsOf: ytBatch)
                    ingest(ytmBatch, minConfidence: 0.45, maxDurationDiff: 25, requireArtistMatch: true)
                    ingest(ytBatch, minConfidence: 0.40, maxDurationDiff: 28, requireArtistMatch: true)
                } else {
                    let ytmBatch = await searchYouTubeMusicCandidates(track: targetTrack, query: q)
                    rawYTMCount += ytmBatch.count
                    rawPool.append(contentsOf: ytmBatch)
                    ingest(ytmBatch, minConfidence: 0.45, maxDurationDiff: 25, requireArtistMatch: true)
                }
                if hasHighConfidenceOriginal() { break }
            }
        }

        if scored.isEmpty && !allowVideoFallback {
            await AppLogger.shared.log(.audio, "YouTube Music strict-song mode: no [YTM-Songs] match for '\(expectedTitle)', skipping [YT-Video] fallback")
        }

        // Phase 3: Relaxed rescue pass on already-fetched candidates only when no verified original-artist
        // match was found in Phases 1–2 (still prefers artist matches first and blocks covers/instrumentals).
        if scored.isEmpty && allowVideoFallback && !rawPool.isEmpty {
            ingest(rawPool, minConfidence: 0.30, maxDurationDiff: 45, requireArtistMatch: true)
            if scored.isEmpty {
                ingest(rawPool, minConfidence: 0.30, maxDurationDiff: 45, requireArtistMatch: false)
            }
        }

        scored = Self.rankYouTubeCandidates(scored, expectedArtists: expectedArtists)

        let orderedCandidates = Array(scored.prefix(4))
        let fallbackIDs: [String]
        if orderedCandidates.isEmpty && expectedTitle.isEmpty && allowVideoFallback {
            fallbackIDs = await innerTubeSearchVideoIDs(query: query, expectedTitle: expectedTitle, limit: 3)
        } else {
            fallbackIDs = orderedCandidates.compactMap(\.videoID)
        }
        guard !fallbackIDs.isEmpty else {
            let reason = allowVideoFallback
                ? "未找到严格匹配的原唱音轨/视频"
                : "未找到严格匹配的 YouTube Music 官方单曲（已关闭普通视频回退）"
            await AppLogger.shared.log(
                .audio,
                "YouTube search 0 matched for '\(expectedTitle.isEmpty ? query : expectedTitle)' (queries=\(searchQueries.joined(separator: " | ")), rawYTM=\(rawYTMCount), rawYT=\(rawYTCount), videoFallback=\(allowVideoFallback))"
            )
            await AudioDiagnosticsStore.shared.recordFailure(provider: "YouTube", reason: reason)
            if allowVideoFallback {
                await MainActor.run {
                    NetworkRegionStore.shared.triggerOverseasRecheckIfNeeded(reason: "YouTube 搜索无可用候选")
                }
            }
            return nil
        }
        for (idx, vid) in fallbackIDs.enumerated() {
            let matchedCandidate = idx < orderedCandidates.count ? orderedCandidates[idx] : nil
            let isYTM = matchedCandidate?.isYouTubeMusicSong ?? false
            let tag = isYTM ? "[YTM-Songs]" : "[YT-Video]"
            if let audio = await innerTubeAudio(videoID: vid, isPrewarm: isPrewarm) {
                // Skip redundant second HTTP probe for streams already validated/exempted by directPureAudioFastPath or YouTubeWebExtractor.
                let alreadyValidated = audio.providerDetail.hasPrefix("yt-pure:") || audio.providerDetail.hasPrefix("yt-webkit:")
                let isValid: Bool
                if alreadyValidated {
                    isValid = true
                } else {
                    let verdict = await probePlayable(audio, expectedDuration: expectedDuration)
                    isValid = verdict.isValid
                    if !isValid {
                        await AudioDiagnosticsStore.shared.recordFailure(provider: "YouTube", reason: "\(tag) 候选 \(vid) 探活未通过：\(verdict.reason)")
                    }
                }
                if isValid {
                    await youtubeResolveCache.storeStream(audio, for: vid)
                    if let matchedCandidate {
                        await youtubeResolveCache.storeCandidate(matchedCandidate, for: queryCacheKey)
                    }
                    let matchSummary: String
                    if let matchedCandidate {
                        let artistOK = RealAudioService.matchesAnyExpectedArtist(
                            candidateTitle: matchedCandidate.title,
                            uploader: matchedCandidate.artist,
                            expectedArtists: expectedArtists
                        )
                        matchSummary = " '\(matchedCandidate.title)' by '\(matchedCandidate.artist)' (score=\(Int((matchedCandidate.confidence * 100).rounded()))%, artistOK=\(artistOK))"
                    } else {
                        matchSummary = ""
                    }
                    await AppLogger.shared.log(.audio, "YouTube matched \(tag) \(vid)\(matchSummary) via \(audio.providerDetail)")
                    if let matchedCandidate {
                        return audio.withCandidateMetadata(matchedCandidate)
                    }
                    return audio.withCandidateMetadata(id: "yt:\(vid)", title: expectedTitle, artist: expectedArtist)
                }
            }
        }
        await MainActor.run {
            NetworkRegionStore.shared.triggerOverseasRecheckIfNeeded(reason: "YouTube 候选解析全部失败")
        }
        return nil
    }

    /// Deterministic YouTube candidate ranker:
    /// 1. Original recordings strictly beat likely covers/remixes/instrumentals.
    /// 2. Verified original-artist matches strictly beat unknown/mismatched artists.
    /// 3. Higher confidence (matching the UI "匹配 XX%" recommendation score) wins whenever scores differ by > 6%.
    /// 4. `[YTM-Songs]` acts only as a tie-breaker within 6% confidence — never overriding a 100% original track.
    static func rankYouTubeCandidates(
        _ candidates: [AudioCandidate],
        expectedArtists: [String]
    ) -> [AudioCandidate] {
        let hasExpectedArtist = !expectedArtists.isEmpty
        func isArtistMatched(_ cand: AudioCandidate) -> Bool {
            guard hasExpectedArtist else { return true }
            return RealAudioService.matchesAnyExpectedArtist(
                candidateTitle: cand.title,
                uploader: cand.artist,
                expectedArtists: expectedArtists
            )
        }
        return candidates.sorted { lhs, rhs in
            if lhs.isLikelyNonOriginal != rhs.isLikelyNonOriginal {
                return !lhs.isLikelyNonOriginal
            }
            let lhsArtist = isArtistMatched(lhs)
            let rhsArtist = isArtistMatched(rhs)
            if lhsArtist != rhsArtist {
                return lhsArtist
            }
            let confDiff = lhs.confidence - rhs.confidence
            if abs(confDiff) > 0.06 {
                return confDiff > 0
            }
            if lhs.isYouTubeMusicSong != rhs.isYouTubeMusicSong {
                return lhs.isYouTubeMusicSong
            }
            return lhs.confidence > rhs.confidence
        }
    }

    /// Testable parser: prefers audio/mp4 itag 140 -> highest bitrate audio/mp4 -> progressive MP4 -> HLS manifest.
    static func extractInnerTubeAudio(from json: [String: Any]) -> (url: URL, format: AudioStreamFormat)? {
        guard let streaming = json["streamingData"] as? [String: Any] else { return nil }
        if let formats = streaming["adaptiveFormats"] as? [[String: Any]] {
            let mp4 = formats.filter { format in
                guard let mime = format["mimeType"] as? String,
                      let urlString = format["url"] as? String, !urlString.isEmpty else { return false }
                return mime.lowercased().contains("audio/mp4")
            }
            let sorted = mp4.sorted { a, b in
                let a140 = (a["itag"] as? Int) == 140
                let b140 = (b["itag"] as? Int) == 140
                if a140 != b140 { return a140 }
                return (a["bitrate"] as? Int ?? 0) > (b["bitrate"] as? Int ?? 0)
            }
            if let best = sorted.first, let urlString = best["url"] as? String, let url = URL(string: urlString) {
                return (url, .aacMP4)
            }
        }
        if let muxed = streaming["formats"] as? [[String: Any]] {
            let mp4 = muxed.filter { format in
                guard let mime = format["mimeType"] as? String,
                      let urlString = format["url"] as? String, !urlString.isEmpty else { return false }
                return mime.lowercased().contains("mp4")
            }
            if let best = mp4.first, let urlString = best["url"] as? String, let url = URL(string: urlString) {
                return (url, .aacMP4)
            }
        }
        if let hlsString = streaming["hlsManifestUrl"] as? String, let hlsURL = URL(string: hlsString) {
            return (hlsURL, .hls)
        }
        return nil
    }

    private static let innerTubeKey = "AIzaSyAO_FJ2SlqU8Q4STEHLGCilw_Y9_11qcW8"

    private static func innerTubeSearchVideoIDs(query: String, expectedTitle: String = "", limit: Int = 3) async -> [String] {
        guard let url = URL(string: "https://www.youtube.com/youtubei/v1/search?key=\(innerTubeKey)") else { return [] }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 8
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(BilibiliAudioResolver.desktopUA, forHTTPHeaderField: "User-Agent")
        let body: [String: Any] = [
            "context": ["client": ["clientName": "WEB", "clientVersion": "2.20250501.00.00"]],
            "query": query,
        ]
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        do {
            let (data, _) = try await URLSession.shared.data(for: request)
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
            return Self.bestOriginalVideoIDs(in: json, expectedTitle: expectedTitle, limit: limit)
        } catch {
            return []
        }
    }

    private static func bestOriginalVideoIDs(in json: [String: Any], expectedTitle: String, limit: Int) -> [String] {
        guard
            let contents = json["contents"] as? [String: Any],
            let twoCol = contents["twoColumnSearchResultsRenderer"] as? [String: Any],
            let primary = twoCol["primaryContents"] as? [String: Any],
            let sectionList = primary["sectionListRenderer"] as? [String: Any],
            let sections = sectionList["contents"] as? [[String: Any]]
        else { return [] }
        var results: [String] = []
        var checked = 0
        for section in sections {
            guard
                let itemSection = section["itemSectionRenderer"] as? [String: Any],
                let items = itemSection["contents"] as? [[String: Any]]
            else { continue }
            for item in items {
                guard let renderer = item["videoRenderer"] as? [String: Any],
                      let videoID = renderer["videoId"] as? String, !videoID.isEmpty else { continue }
                checked += 1
                let titleRuns = (renderer["title"] as? [String: Any])?["runs"] as? [[String: Any]]
                let titleText = titleRuns?.compactMap { $0["text"] as? String }.joined() ?? ""
                if !isLikelyNonOriginal(candidateTitle: titleText, expectedTitle: expectedTitle) {
                    results.append(videoID)
                    if results.count >= limit { return results }
                }
                if checked >= 12 { return results }
            }
        }
        return results
    }

    /// Testable diagnostic helper explaining why an InnerTube player JSON yielded no direct playable URL.
    static func summarizeInnerTubeRejection(from json: [String: Any]) -> String {
        if let err = json["error"] as? [String: Any] {
            let code = err["code"] as? Int ?? 0
            let status = err["status"] as? String ?? "ERROR"
            let msg = err["message"] as? String ?? ""
            let shortMsg = String(msg.prefix(80))
            return shortMsg.isEmpty ? "HTTP \(code) \(status)" : "HTTP \(code) \(status): \(shortMsg)"
        }
        if let status = json["playabilityStatus"] as? [String: Any],
           let reason = status["reason"] as? String, !reason.isEmpty {
            return reason
        }
        let statusStr = (json["playabilityStatus"] as? [String: Any])?["status"] as? String ?? "NONE"
        guard let sd = json["streamingData"] as? [String: Any] else {
            return "\(statusStr): 无 streamingData"
        }
        let af = sd["adaptiveFormats"] as? [[String: Any]] ?? []
        let fmts = sd["formats"] as? [[String: Any]] ?? []
        let hasCipher = (af + fmts).contains { $0["signatureCipher"] != nil || $0["cipher"] != nil }
        let hasSABR = sd["serverAbrStreamingUrl"] != nil
        let hasHLS = sd["hlsManifestUrl"] != nil
        return "\(statusStr)(af=\(af.count),fmt=\(fmts.count),cipher=\(hasCipher ? 1 : 0),sabr=\(hasSABR ? 1 : 0),hls=\(hasHLS ? 1 : 0))"
    }

    private actor PureAudioFastPathCooldown {
        private var consecutiveFailures = 0
        private var cooldownUntil: Date = .distantPast

        func isCoolingDown() -> Bool {
            Date() < cooldownUntil
        }

        private var consecutiveTrips = 0

        func recordSuccess() {
            consecutiveFailures = 0
            consecutiveTrips = 0
            cooldownUntil = .distantPast
        }

        func recordFailure() -> TimeInterval? {
            consecutiveFailures += 1
            if consecutiveFailures >= 2 {
                consecutiveTrips += 1
                let seconds = AudioService.pureAudioFastPathCooldownSeconds(consecutiveTrips: consecutiveTrips)
                cooldownUntil = Date().addingTimeInterval(seconds)
                return seconds
            }
            return nil
        }

        /// Immediately trips the pure-audio fast-path cooldown when AVPlayer rejects a returned URL
        /// at playback time (e.g. ANDROID_VR HTTP 403 / CoreMediaErrorDomain -12660).
        func tripImmediately(minSeconds: TimeInterval = 1800) -> TimeInterval {
            consecutiveFailures = max(consecutiveFailures + 1, 2)
            consecutiveTrips = max(consecutiveTrips + 1, 2)
            let seconds = max(minSeconds, AudioService.pureAudioFastPathCooldownSeconds(consecutiveTrips: consecutiveTrips))
            cooldownUntil = Date().addingTimeInterval(seconds)
            return seconds
        }

        func reset() {
            consecutiveFailures = 0
            consecutiveTrips = 0
            cooldownUntil = .distantPast
        }
    }

    /// Called by AudioPlayerManager when a `yt-pure:*` stream fails playback (e.g. -12660 HTTP 403).
    static func recordPureAudioPlaybackFailure(reason: String) async {
        let seconds = await pureAudioFastPathCooldown.tripImmediately(minSeconds: 1800)
        await AppLogger.shared.log(
            .audio,
            "YouTube pure-audio fast-path disabled for \(Int(seconds / 60))m after playback failure: \(reason)"
        )
    }

    /// Exponential backoff for YouTube pure-audio fast-path trips: 10m -> 30m -> 60m -> 120m.
    nonisolated static func pureAudioFastPathCooldownSeconds(consecutiveTrips: Int) -> TimeInterval {
        switch max(1, consecutiveTrips) {
        case 1: return 600
        case 2: return 1800
        case 3: return 3600
        default: return 7200
        }
    }

    private static let pureAudioFastPathCooldown = PureAudioFastPathCooldown()

    /// Strictly extracts a pure-audio stream (`audio/mp4` such as itag 140 or HLS `.m3u8`) from InnerTube JSON,
    /// deliberately skipping progressive `video/mp4` (itag 18) so the fast-path only succeeds on true pure audio.
    static func extractInnerTubePureAudioOnly(from json: [String: Any]) -> (url: URL, format: AudioStreamFormat)? {
        guard let streaming = json["streamingData"] as? [String: Any] else { return nil }
        if let formats = streaming["adaptiveFormats"] as? [[String: Any]] {
            let mp4 = formats.filter { format in
                guard let mime = format["mimeType"] as? String,
                      let urlString = format["url"] as? String, !urlString.isEmpty else { return false }
                let lower = urlString.lowercased()
                if lower.contains("sabr=1") || lower.contains("ump=1") { return false }
                return mime.lowercased().contains("audio/mp4")
            }
            let sorted = mp4.sorted { a, b in
                let a140 = (a["itag"] as? Int) == 140
                let b140 = (b["itag"] as? Int) == 140
                if a140 != b140 { return a140 }
                return (a["bitrate"] as? Int ?? 0) > (b["bitrate"] as? Int ?? 0)
            }
            if let best = sorted.first, let urlString = best["url"] as? String, let url = URL(string: urlString) {
                return (url, .aacMP4)
            }
        }
        if let hls = streaming["hlsManifestUrl"] as? String, !hls.isEmpty, let url = URL(string: hls) {
            return (url, .hls)
        }
        return nil
    }

    /// Scheme-1 Pure-Audio Fast Path: races non-SABR native InnerTube clients (`ANDROID_VR`, `IOS`, `IOS_MUSIC`)
    /// with a tight 2.5s budget to grab `audio/mp4` (itag 140) or HLS before falling back to WKWebView.
    private static func directPureAudioFastPath(videoID: String) async -> ResolvedAudio? {
        if await pureAudioFastPathCooldown.isCoolingDown() { return nil }
        guard let wwwURL = URL(string: "https://www.youtube.com/youtubei/v1/player?key=\(innerTubeKey)&prettyPrint=false") else {
            return nil
        }
        let pureClients = innerTubeClients.filter {
            $0.name == "ANDROID_VR" || $0.name == "IOS" || $0.name == "IOS_MUSIC"
        }
        let visitorData = await fetchYouTubeVisitorData()
        let outcome: (audio: ResolvedAudio?, reason: String) = await withTimeout(seconds: 2.5) {
            await withTaskGroup(of: (ResolvedAudio?, String?).self) { group in
                for profile in pureClients {
                    group.addTask {
                        var req = URLRequest(url: wwwURL)
                        req.httpMethod = "POST"
                        req.timeoutInterval = 2.5
                        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                        req.setValue(profile.userAgent, forHTTPHeaderField: "User-Agent")
                        req.setValue(profile.clientID, forHTTPHeaderField: "X-YouTube-Client-Name")
                        req.setValue(profile.version, forHTTPHeaderField: "X-YouTube-Client-Version")
                        req.setValue("2", forHTTPHeaderField: "X-Goog-Api-Format-Version")
                        if let visitorData {
                            req.setValue(visitorData, forHTTPHeaderField: "X-Goog-Visitor-Id")
                        }
                        var clientDict: [String: Any] = [
                            "clientName": profile.name, "clientVersion": profile.version, "hl": "en", "gl": "US",
                        ]
                        if let visitorData { clientDict["visitorData"] = visitorData }
                        if let v = profile.deviceMake, !v.isEmpty { clientDict["deviceMake"] = v }
                        if let v = profile.deviceModel, !v.isEmpty { clientDict["deviceModel"] = v }
                        if let v = profile.osName, !v.isEmpty { clientDict["osName"] = v }
                        if let v = profile.osVersion, !v.isEmpty { clientDict["osVersion"] = v }
                        if let v = profile.androidSdkVersion { clientDict["androidSdkVersion"] = v }
                        let body: [String: Any] = [
                            "context": ["client": clientDict],
                            "videoId": videoID,
                            "contentCheckOk": true,
                            "racyCheckOk": true,
                        ]
                        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
                        do {
                            let (data, _) = try await URLSession.shared.data(for: req)
                            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                                return (nil, "\(profile.name): invalid JSON")
                            }
                            if let extracted = extractInnerTubePureAudioOnly(from: json),
                               let cleanURL = YouTubeWebExtractor.sanitizeGoogleVideoURL(extracted.url.absoluteString) ?? (extracted.format == .hls ? extracted.url : nil) {
                                let detail = "yt-pure:\(profile.name.lowercased())(\(extracted.format.rawValue)):\(videoID)"
                                let audio = ResolvedAudio(
                                    url: cleanURL,
                                    source: .youtube,
                                    format: extracted.format,
                                    providerDetail: detail,
                                    headers: ["User-Agent": profile.userAgent],
                                    candidateID: "yt:\(videoID)"
                                )
                                return (audio, nil)
                            }
                            return (nil, "\(profile.name): \(summarizeInnerTubeRejection(from: json))")
                        } catch {
                            return (nil, "\(profile.name): \(error.localizedDescription)")
                        }
                    }
                }
                var reasons: [String] = []
                for await result in group {
                    if let audio = result.0 {
                        group.cancelAll()
                        return (audio, "")
                    }
                    if let r = result.1 { reasons.append(r) }
                }
                return (nil, reasons.joined(separator: " | "))
            }
        } ?? (nil, "1.6s timeout")

        if let audio = outcome.audio {
            let verdict = await probePlayable(audio, expectedDuration: nil)
            if verdict.isValid {
                await pureAudioFastPathCooldown.recordSuccess()
                let meta = YouTubeWebExtractor.summarizeStreamURL(audio.url)
                await AppLogger.shared.log(.audio, "YouTube pure-audio fast-path hit \(videoID) via \(audio.providerDetail) [\(meta)]")
                return audio
            }
            let cooldownSec = await pureAudioFastPathCooldown.recordFailure()
            let coolTag = cooldownSec.map { " (cooling down \(Int($0 / 60))m)" } ?? ""
            await AppLogger.shared.log(.audio, "YouTube pure-audio fast-path probe failed \(videoID): \(verdict.reason)\(coolTag)")
            return nil
        }
        let cooldownSec = await pureAudioFastPathCooldown.recordFailure()
        let coolTag = cooldownSec.map { " (cooling down \(Int($0 / 60))m)" } ?? ""
        await AppLogger.shared.log(.audio, "YouTube pure-audio fast-path miss \(videoID): \(outcome.reason)\(coolTag)")
        return nil
    }

    private static func innerTubeAudio(videoID: String, isPrewarm: Bool = false) async -> ResolvedAudio? {
        // Scheme 1: Try non-SABR native pure-audio clients (ANDROID_VR / IOS / IOS_MUSIC) first with auto-cooldown.
        if let pureAudio = await directPureAudioFastPath(videoID: videoID) {
            await AudioDiagnosticsStore.shared.recordSuccess(provider: pureAudio.providerDetail)
            return pureAudio
        }
        // Primary fallback: native iOS silent WKWebView extractor (runs real YouTube JS / BotGuard / PoToken).
        let webPriority: YouTubeWebExtractor.Priority = isPrewarm ? .prewarm : .playback
        let webStart = Date()
        if let webAudio = await YouTubeWebExtractor.shared.extractAudio(
            videoID: videoID,
            timeoutSeconds: 11.5,
            preferPureAudio: true,
            priority: webPriority
        ) {
            if !shouldSkipStreamProbe(for: webAudio) {
                let verdict = await probePlayable(webAudio, expectedDuration: nil)
                if verdict.isValid {
                    await AudioDiagnosticsStore.shared.recordSuccess(provider: webAudio.providerDetail)
                    return webAudio
                }
                if Task.isCancelled || verdict.reason.contains("已取消") || verdict.reason.localizedCaseInsensitiveContains("cancel") {
                    return nil
                }
                let isInitialFmt = webAudio.providerDetail.contains("-fmt(")
                await AppLogger.shared.log(
                    .audio,
                    "YouTube WebKit \(isInitialFmt ? "initial-fmt" : "pure-audio") probe failed \(videoID): \(verdict.reason) -> retrying video-src fallback"
                )
                if !isInitialFmt {
                    await YouTubeWebExtractor.shared.notePureAudioFailure()
                }
                if let fallbackAudio = await YouTubeWebExtractor.shared.extractAudio(
                    videoID: videoID,
                    timeoutSeconds: 9.5,
                    preferPureAudio: false,
                    skipInitialFmt: true,
                    priority: webPriority
                ) {
                    if shouldSkipStreamProbe(for: fallbackAudio) {
                        await AudioDiagnosticsStore.shared.recordSuccess(provider: fallbackAudio.providerDetail)
                        return fallbackAudio
                    }
                    let fallbackVerdict = await probePlayable(fallbackAudio, expectedDuration: nil)
                    if fallbackVerdict.isValid {
                        await AudioDiagnosticsStore.shared.recordSuccess(provider: fallbackAudio.providerDetail)
                        return fallbackAudio
                    }
                    await AppLogger.shared.log(.audio, "YouTube WebKit fallback probe failed \(videoID): \(fallbackVerdict.reason)")
                }
            } else {
                await AudioDiagnosticsStore.shared.recordSuccess(provider: webAudio.providerDetail)
                return webAudio
            }
        }
        let webElapsed = String(format: "%.1fs", Date().timeIntervalSince(webStart))
        // Fallback 2: Piped public proxy nodes (bypasses proxy IP LOGIN_REQUIRED)
        let pipedStart = Date()
        let dummyTrack = Track(id: "piped:\(videoID)", title: videoID, artist: "", youtubeVideoID: videoID)
        if let pipedAudio = await RealAudioService.resolveReal(track: dummyTrack, overrideVideoID: videoID) {
            await AppLogger.shared.log(.audio, "YouTube Piped fallback hit \(videoID): \(pipedAudio.providerDetail)")
            return pipedAudio
        }
        let pipedElapsed = String(format: "%.1fs", Date().timeIntervalSince(pipedStart))
        // Fallback 3: Invidious public audio proxy nodes
        let invStart = Date()
        if let invAudio = await Self.resolveViaInvidious(videoID: videoID) {
            await AudioDiagnosticsStore.shared.recordSuccess(provider: invAudio.providerDetail)
            await AppLogger.shared.log(.audio, "YouTube Invidious fallback hit \(videoID): \(invAudio.providerDetail)")
            return invAudio
        }
        let invElapsed = String(format: "%.1fs", Date().timeIntervalSince(invStart))
        // Fallback 4: Direct InnerTube API (kept as last resort when WebKit/Piped/Invidious all fail)
        let (directAudio, directReason, authTag, visitorTag) = await directInnerTubeAudio(videoID: videoID)
        if let directAudio {
            await AudioDiagnosticsStore.shared.recordSuccess(provider: directAudio.providerDetail)
            await AppLogger.shared.log(.audio, "YouTube InnerTube hit \(videoID) via \(directAudio.providerDetail) (\(authTag), \(visitorTag))")
            return directAudio
        }
        await AudioDiagnosticsStore.shared.recordFailure(provider: "YouTube", reason: directReason)
        await AppLogger.shared.log(.audio, "YouTube WebKit + Piped + Invidious + InnerTube failed \(videoID) (\(authTag), \(visitorTag), webkit=\(webElapsed), piped=\(pipedElapsed), inv=\(invElapsed)): \(directReason)")
        return nil
    }

    private static func directInnerTubeAudio(videoID: String) async -> (audio: ResolvedAudio?, reason: String, authTag: String, visitorTag: String) {
        let ytAuthSummary = YouTubeAuthHelper.cookieAuthSummary()
        let authTag = "auth(\(ytAuthSummary))"
        guard let wwwURL = URL(string: "https://www.youtube.com/youtubei/v1/player?key=\(innerTubeKey)&prettyPrint=false"),
              let mwebURL = URL(string: "https://m.youtube.com/youtubei/v1/player?key=\(innerTubeKey)&prettyPrint=false"),
              let musicURL = URL(string: "https://music.youtube.com/youtubei/v1/player?key=\(innerTubeKey)&prettyPrint=false") else {
            return (nil, "无效 InnerTube URL", authTag, "visitor=no")
        }
        let visitorData = await fetchYouTubeVisitorData()
        let visitorTag = (visitorData?.isEmpty == false) ? "visitor=yes" : "visitor=no"
        let hasCompleteAuth = YouTubeAuthHelper.hasCompleteSession()
        let ytWebAuthHeaders = hasCompleteAuth ? YouTubeAuthHelper.authHeaders(origin: "https://www.youtube.com") : [:]
        let ytMWebAuthHeaders = hasCompleteAuth ? YouTubeAuthHelper.authHeaders(origin: "https://m.youtube.com") : [:]
        let ytMusicAuthHeaders = hasCompleteAuth ? YouTubeAuthHelper.authHeaders(origin: "https://music.youtube.com") : [:]
        let outcome: (audio: ResolvedAudio?, reason: String) = await withTimeout(seconds: 2.8) {
            await withTaskGroup(of: (ResolvedAudio?, String?).self) { group in
                for profile in innerTubeClients {
                    group.addTask {
                        let isMWeb = profile.name == "MWEB"
                        let isMusic = profile.name == "WEB_REMIX"
                        let useWebAuth = profile.supportsWebAuth && hasCompleteAuth
                        var req = URLRequest(url: isMusic ? musicURL : (isMWeb ? mwebURL : wwwURL))
                        req.httpMethod = "POST"
                        req.timeoutInterval = 3.0
                        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                        req.setValue(profile.userAgent, forHTTPHeaderField: "User-Agent")
                        req.setValue(profile.clientID, forHTTPHeaderField: "X-YouTube-Client-Name")
                        req.setValue(profile.version, forHTTPHeaderField: "X-YouTube-Client-Version")
                        req.setValue("2", forHTTPHeaderField: "X-Goog-Api-Format-Version")
                        // Do not mix an anonymous logged-out visitorData with an authenticated YouTube session.
                        if !useWebAuth, let visitorData {
                            req.setValue(visitorData, forHTTPHeaderField: "X-Goog-Visitor-Id")
                        }
                        if useWebAuth {
                            let headers = isMusic ? ytMusicAuthHeaders : (isMWeb ? ytMWebAuthHeaders : ytWebAuthHeaders)
                            for (k, v) in headers {
                                req.setValue(v, forHTTPHeaderField: k)
                            }
                        }
                        var clientDict: [String: Any] = [
                            "clientName": profile.name, "clientVersion": profile.version, "hl": "en", "gl": "US",
                        ]
                        if !useWebAuth, let visitorData { clientDict["visitorData"] = visitorData }
                        if let v = profile.deviceMake, !v.isEmpty { clientDict["deviceMake"] = v }
                        if let v = profile.deviceModel, !v.isEmpty { clientDict["deviceModel"] = v }
                        if let v = profile.osName, !v.isEmpty { clientDict["osName"] = v }
                        if let v = profile.osVersion, !v.isEmpty { clientDict["osVersion"] = v }
                        if let v = profile.androidSdkVersion { clientDict["androidSdkVersion"] = v }
                        var context: [String: Any] = ["client": clientDict]
                        if let embed = profile.embedURL { context["thirdParty"] = ["embedUrl": embed] }
                        let body: [String: Any] = ["context": context, "videoId": videoID, "contentCheckOk": true, "racyCheckOk": true]
                        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
                        do {
                            let (data, _) = try await URLSession.shared.data(for: req)
                            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                                return (nil, "\(profile.name): 无效 JSON")
                            }
                            if let extracted = extractInnerTubeAudio(from: json) {
                                let cleanURL = YouTubeWebExtractor.sanitizeGoogleVideoURL(extracted.url.absoluteString) ?? extracted.url
                                let detail = "innertube:\(profile.name.lowercased())(\(extracted.format.rawValue)):\(videoID)"
                                var streamHeaders: [String: String] = ["User-Agent": profile.userAgent]
                                if profile.supportsWebAuth {
                                    let origin = isMusic ? "https://music.youtube.com" : (isMWeb ? "https://m.youtube.com" : "https://www.youtube.com")
                                    streamHeaders["Origin"] = origin
                                    streamHeaders["Referer"] = "\(origin)/"
                                }
                                let audio = ResolvedAudio(
                                    url: cleanURL,
                                    source: .youtube,
                                    format: extracted.format,
                                    providerDetail: detail,
                                    headers: streamHeaders,
                                    candidateID: "yt:\(videoID)"
                                )
                                return (audio, nil)
                            }
                            return (nil, "\(profile.name): \(summarizeInnerTubeRejection(from: json))")
                        } catch {
                            return (nil, "\(profile.name): \(error.localizedDescription)")
                        }
                    }
                }
                var reasons: [String] = []
                for await result in group {
                    if let audio = result.0 {
                        group.cancelAll()
                        return (audio, "")
                    }
                    if let r = result.1 {
                        reasons.append(r)
                    }
                }
                let summary = reasons.joined(separator: " | ")
                return (nil, summary.isEmpty ? "未返回可用流" : summary)
            }
        } ?? (nil, "InnerTube 2.8s 快速超时")
        return (outcome.audio, outcome.reason, authTag, visitorTag)
    }

    private static let invidiousInstances: [String] = [
        "https://inv.nadeko.net",
        "https://invidious.nerdvpn.de",
        "https://yewtu.be",
        "https://invidious.jing.rocks",
    ]

    private static func resolveViaInvidious(videoID: String) async -> ResolvedAudio? {
        await withTaskGroup(of: ResolvedAudio?.self) { group in
            for base in invidiousInstances {
                group.addTask {
                    guard let url = URL(string: "\(base)/api/v1/videos/\(videoID)") else { return nil }
                    do {
                        let (data, resp) = try await URLSession.shared.data(for: request(url: url, timeout: 7))
                        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                              let formats = json["adaptiveFormats"] as? [[String: Any]] else {
                            return nil
                        }
                        let mp4 = formats.filter {
                            let type = ($0["type"] as? String ?? "").lowercased()
                            let u = ($0["url"] as? String ?? "")
                            return type.contains("audio/mp4") && !u.isEmpty
                        }
                        guard let picked = mp4.first(where: { ($0["itag"] as? String) == "140" || ($0["itag"] as? Int) == 140 }) ?? mp4.first,
                              let rawURL = picked["url"] as? String,
                              let streamURL = URL(string: rawURL) else {
                            return nil
                        }
                        let host = base.replacingOccurrences(of: "https://", with: "")
                        return ResolvedAudio(url: streamURL, source: .youtube, format: .aacMP4, providerDetail: "invidious:\(host):\(videoID)", headers: [:])
                    } catch {
                        return nil
                    }
                }
            }
            for await hit in group {
                if let audio = hit {
                    group.cancelAll()
                    return audio
                }
            }
            return nil
        }
    }

    // MARK: - Cross-script artist alias expansion (e.g. "Fei Xu" <-> "许飞", "A Qiao" <-> "阿悄")

    private actor ArtistAliasCache {
        private var cache: [String: [String]] = [:]
        private let maxEntries = 256
        func get(_ key: String) -> [String]? { cache[key] }
        func set(_ key: String, aliases: [String]) {
            if cache.count >= maxEntries {
                cache.removeAll(keepingCapacity: true)
            }
            cache[key] = aliases
        }
    }

    private static let artistAliasCache = ArtistAliasCache()

    static func expandedArtistAliases(for rawArtist: String) async -> [String] {
        var aliases = ArtistNormalizer.artistMatchAliases(for: rawArtist)
        if aliases.isEmpty {
            aliases = ArtistNormalizer.splitArtists(rawArtist)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }
        let baseParts = ArtistNormalizer.splitArtists(rawArtist)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard let primary = baseParts.first else { return aliases }
        let isASCII = primary.unicodeScalars.allSatisfy { $0.isASCII }
        guard isASCII, primary.count >= 2 else { return aliases }

        let cacheKey = primary.lowercased()
        if let cached = await artistAliasCache.get(cacheKey) {
            return Array(Set(aliases + cached))
        }

        var discovered: [String] = []
        if let encoded = primary.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
           let url = URL(string: "https://music.163.com/api/search/get/web?s=\(encoded)&type=100&limit=5") {
            var req = request(url: url, timeout: 4.0)
            req.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
            req.setValue(BilibiliAudioResolver.desktopUA, forHTTPHeaderField: "User-Agent")
            if let (data, _) = try? await URLSession.shared.data(for: req),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let result = json["result"] as? [String: Any],
               let artists = result["artists"] as? [[String: Any]] {
                let lowerTarget = primary.lowercased()
                for item in artists {
                    let name = (item["name"] as? String) ?? ""
                    let aliasArr = (item["alias"] as? [String]) ?? []
                    let trans = (item["trans"] as? String) ?? ""
                    let matchText = ([name] + aliasArr + [trans]).joined(separator: " ").lowercased()
                    if matchText.contains(lowerTarget) || artists.count == 1 {
                        if !name.isEmpty { discovered.append(name) }
                        discovered.append(contentsOf: aliasArr.filter { !$0.isEmpty })
                        if !trans.isEmpty { discovered.append(trans) }
                        break
                    }
                }
            }
        }
        await artistAliasCache.set(cacheKey, aliases: discovered)
        var seen = Set<String>()
        return (aliases + discovered).filter { seen.insert($0.lowercased()).inserted }
    }

    // MARK: - NetEase (scored + filters 30s previews + cross-script artist aliases)

    static func resolveViaNetEase(track: Track, query: String) async -> ResolvedAudio? {
        // Fast exact path: if track already carries an official NetEase song ID (`ne:<id>`), try it directly first.
        if track.id.hasPrefix("ne:"),
           let directID = Int(track.id.dropFirst("ne:".count)) {
            let expectedMs = track.duration.map { Int($0 * 1000) }
            if let directAudio = await resolveNetEaseSong(id: directID, fullDurationMs: expectedMs) {
                return directAudio
            }
            if let metingAudio = await resolveMetingNetEaseSong(id: directID, expectedDuration: track.duration) {
                return metingAudio
            }
        }

        let expectedArtists = await expandedArtistAliases(for: track.artist)
        let effectiveQuery = ArtistNormalizer.audioSearchQuery(title: track.title, artist: track.artist)
        var queries: [String] = []
        let primaryQ = effectiveQuery.isEmpty ? query : effectiveQuery
        if !primaryQ.isEmpty { queries.append(primaryQ) }
        for alias in expectedArtists where alias.lowercased() != track.artist.lowercased() {
            let alt = ArtistNormalizer.audioSearchQuery(title: track.title, artist: alias)
            if !alt.isEmpty && !queries.contains(alt) { queries.append(alt) }
        }
        let titleOnly = ArtistNormalizer.cleanTitleForSearch(track.title)
        if !titleOnly.isEmpty && !queries.contains(titleOnly) { queries.append(titleOnly) }

        let cookie = neteaseCookieHeader() ?? "os=pc; appver=2.9.7"
        var ranked: [(NetEaseSong, Double)] = []
        var seenSongIDs = Set<Int>()
        var anyNetworkOK = false
        var lastErr: String?

        for q in queries.prefix(3) {
            guard let encoded = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
                  let searchURL = URL(string: "https://music.163.com/api/search/get/web?s=\(encoded)&type=1&offset=0&limit=18") else { continue }
            var req = URLRequest(url: searchURL)
            req.timeoutInterval = 7
            req.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
            req.setValue(BilibiliAudioResolver.desktopUA, forHTTPHeaderField: "User-Agent")
            req.setValue(cookie, forHTTPHeaderField: "Cookie")
            do {
                let (data, response) = try await URLSession.shared.data(for: req)
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                      data.first == UInt8(ascii: "{") else {
                    lastErr = "搜索接口暂不可用"
                    continue
                }
                anyNetworkOK = true
                guard let responseObj = try? JSONDecoder().decode(NetEaseSearchResponse.self, from: data) else {
                    lastErr = "搜索结果解析失败"
                    continue
                }
                let batch = (responseObj.result?.songs ?? []).compactMap { song -> (NetEaseSong, Double)? in
                    guard let sid = song.id, !seenSongIDs.contains(sid) else { return nil }
                    let rawTitle = song.name ?? ""
                    if isLikelyNonOriginal(candidateTitle: rawTitle, expectedTitle: track.title) {
                        return nil
                    }
                    let artistStr = ArtistNormalizer.normalize((song.artists ?? []).compactMap { $0.name }.joined(separator: " / "))
                    let durSec = song.duration.map { TimeInterval($0) / 1000.0 }
                    // Score against the best matching alias so "Fei Xu" matches "许飞" cleanly.
                    let conf = expectedArtists.map { candidateArtist in
                        RealAudioService.score(
                            candidateTitle: rawTitle,
                            uploader: artistStr,
                            duration: durSec,
                            expectedTitle: track.title,
                            expectedArtist: candidateArtist,
                            expectedAlbum: track.album,
                            expectedDuration: track.duration
                        )
                    }.max() ?? RealAudioService.score(
                        candidateTitle: rawTitle,
                        uploader: artistStr,
                        duration: durSec,
                        expectedTitle: track.title,
                        expectedArtist: track.artist,
                        expectedAlbum: track.album,
                        expectedDuration: track.duration
                    )
                    let artistOK = RealAudioService.matchesAnyExpectedArtist(
                        candidateTitle: rawTitle,
                        uploader: artistStr,
                        expectedArtists: expectedArtists
                    )
                    let strongTitleDurHit: Bool = {
                        guard let exp = track.duration, exp >= 40, let dur = durSec else { return false }
                        let titleNorm = RealAudioService.normalised(rawTitle)
                        let expNorm = RealAudioService.normalised(ArtistNormalizer.cleanTitleForSearch(track.title))
                        return !expNorm.isEmpty && titleNorm == expNorm && abs(dur - exp) <= 5
                    }()
                    guard (conf >= 0.48 && artistOK) || (strongTitleDurHit && conf >= 0.35) else { return nil }
                    seenSongIDs.insert(sid)
                    return (song, conf)
                }
                ranked.append(contentsOf: batch)
                if !ranked.isEmpty { break }
            } catch {
                lastErr = error.localizedDescription
            }
        }

        if !anyNetworkOK {
            await AudioDiagnosticsStore.shared.recordFailure(provider: "NetEase", reason: lastErr ?? "搜索接口暂不可用")
            return nil
        }

        ranked.sort { $0.1 > $1.1 }
        for (song, _) in ranked.prefix(6) {
            guard let songID = song.id else { continue }
            if let resolved = await resolveNetEaseSong(id: songID, fullDurationMs: song.duration) {
                return resolved
            }
        }
        // Fallback: reuse top matched NetEase song IDs directly with Meting (avoids a duplicate search).
        for (song, _) in ranked.prefix(3) {
            guard let songID = song.id else { continue }
            if let meting = await resolveMetingNetEaseSong(id: songID, expectedDuration: track.duration) {
                return meting
            }
        }
        await AudioDiagnosticsStore.shared.recordFailure(provider: "NetEase", reason: "无可用原唱完整播放地址（可能受版权/VIP限制）")
        return nil
    }
}

// MARK: - Piped models (all Optional)

struct PipedSearchItem: Decodable {
    var type: String?
    var title: String?
    var url: String?
    var uploaderName: String?
    var duration: Int?
    var thumbnail: String?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = try c.decodeIfPresent(String.self, forKey: .type)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        url = try c.decodeIfPresent(String.self, forKey: .url)
        uploaderName = try c.decodeIfPresent(String.self, forKey: .uploaderName)
        duration = try c.decodeIfPresent(Int.self, forKey: .duration)
        thumbnail = try c.decodeIfPresent(String.self, forKey: .thumbnail)
    }

    enum CodingKeys: String, CodingKey {
        case type, title, url, duration, thumbnail
        case uploaderName = "uploaderName"
    }
}

struct PipedSearchResponse: Decodable {
    var items: [PipedSearchItem]?
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = try c.decodeIfPresent([PipedSearchItem].self, forKey: .items)
    }
    enum CodingKeys: String, CodingKey { case items }
}

struct PipedAudioStream: Decodable {
    var url: String?
    var format: String?
    var mimeType: String?
    var bitrate: Int?
    var quality: String?
    /// YouTube itag; 140 = AAC 128k, the stream AVPlayer wants.
    var itag: Int?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        url = try c.decodeIfPresent(String.self, forKey: .url)
        format = try c.decodeIfPresent(String.self, forKey: .format)
        mimeType = try c.decodeIfPresent(String.self, forKey: .mimeType)
        bitrate = try c.decodeIfPresent(Int.self, forKey: .bitrate)
        quality = try c.decodeIfPresent(String.self, forKey: .quality)
        itag = try c.decodeIfPresent(Int.self, forKey: .itag)
    }

    enum CodingKeys: String, CodingKey { case url, format, mimeType, bitrate, quality, itag }
}

struct PipedStreamsResponse: Decodable {
    var audioStreams: [PipedAudioStream]?
    var title: String?
    var duration: Int?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        audioStreams = try c.decodeIfPresent([PipedAudioStream].self, forKey: .audioStreams)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        duration = try c.decodeIfPresent(Int.self, forKey: .duration)
    }

    enum CodingKeys: String, CodingKey { case audioStreams, title, duration }
}

// MARK: - NetEase models (all Optional)

struct NetEaseArtist: Decodable {
    var name: String?
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name)
    }
    enum CodingKeys: String, CodingKey { case name }
}

struct NetEaseSong: Decodable {
    var id: Int?
    var name: String?
    var artists: [NetEaseArtist]?
    var duration: Int?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(Int.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        artists = try c.decodeIfPresent([NetEaseArtist].self, forKey: .artists)
        duration = try c.decodeIfPresent(Int.self, forKey: .duration)
    }

    enum CodingKeys: String, CodingKey { case id, name, artists, duration }
}

struct NetEaseSearchResult: Decodable {
    var songs: [NetEaseSong]?
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        songs = try c.decodeIfPresent([NetEaseSong].self, forKey: .songs)
    }
    enum CodingKeys: String, CodingKey { case songs }
}

struct NetEaseSearchResponse: Decodable {
    var result: NetEaseSearchResult?
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        result = try c.decodeIfPresent(NetEaseSearchResult.self, forKey: .result)
    }
    enum CodingKeys: String, CodingKey { case result }
}

struct NetEaseFreeTrialInfo: Decodable {
    var start: Int?
    var end: Int?
}

struct NetEasePlayerItem: Decodable {
    var id: Int?
    var url: String?
    var br: Int?
    var time: Int?
    var size: Int?
    var freeTrialInfo: NetEaseFreeTrialInfo?

    var isFreeTrial: Bool {
        freeTrialInfo != nil
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(Int.self, forKey: .id)
        url = try c.decodeIfPresent(String.self, forKey: .url)
        br = try c.decodeIfPresent(Int.self, forKey: .br)
        time = try c.decodeIfPresent(Int.self, forKey: .time)
        size = try c.decodeIfPresent(Int.self, forKey: .size)
        freeTrialInfo = try c.decodeIfPresent(NetEaseFreeTrialInfo.self, forKey: .freeTrialInfo)
    }

    enum CodingKeys: String, CodingKey { case id, url, br, time, size, freeTrialInfo }
}

struct NetEasePlayerResponse: Decodable {
    var data: [NetEasePlayerItem]?
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        data = try c.decodeIfPresent([NetEasePlayerItem].self, forKey: .data)
    }
    enum CodingKeys: String, CodingKey { case data }
}

// MARK: - BestSourceMemory (Per-Track Winning Source Fast-Lane + Lightweight LRU)

/// Remembers the fastest verified winning audio source per track (persisted up to 120 entries)
/// so subsequent plays promote the winning source to slot 0 without increasing API rate limits.
actor BestSourceMemory {
    static let shared = BestSourceMemory()

    private struct Entry: Codable {
        let sourceRaw: String
        let latencyMs: Int
        let updatedAt: TimeInterval
    }

    private let storageKey = "GlassMusic.bestSourceMemory.v1"
    private let maxEntries = 120
    private let ttlSeconds: TimeInterval = 7 * 24 * 3600
    private var entries: [String: Entry] = [:]
    private var loaded = false

    private func ensureLoaded() {
        guard !loaded else { return }
        loaded = true
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([String: Entry].self, from: data) else {
            return
        }
        let now = Date().timeIntervalSince1970
        entries = decoded.filter { now - $0.value.updatedAt < ttlSeconds }
    }

    private func trackKey(for track: Track) -> String {
        let title = ArtistNormalizer.toSimplifiedChinese(track.title).lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let artist = ArtistNormalizer.toSimplifiedChinese(track.artist).lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(title)|\(artist)"
    }

    func preferredSource(for track: Track) -> AudioService.ResolvedSource? {
        ensureLoaded()
        let key = trackKey(for: track)
        guard let entry = entries[key] else { return nil }
        if Date().timeIntervalSince1970 - entry.updatedAt > ttlSeconds {
            entries.removeValue(forKey: key)
            return nil
        }
        return AudioService.ResolvedSource(rawValue: entry.sourceRaw)
    }

    func recordWin(track: Track, source: AudioService.ResolvedSource, latencyMs: Int) {
        guard source != .local && source != .demo else { return }
        ensureLoaded()
        let key = trackKey(for: track)
        entries[key] = Entry(sourceRaw: source.rawValue, latencyMs: latencyMs, updatedAt: Date().timeIntervalSince1970)
        if entries.count > maxEntries {
            let sortedKeys = entries.sorted { $0.value.updatedAt > $1.value.updatedAt }.prefix(maxEntries).map(\.key)
            let keep = Set(sortedKeys)
            entries = entries.filter { keep.contains($0.key) }
        }
        persist()
    }

    func invalidate(track: Track?, source: AudioService.ResolvedSource) {
        guard let track else { return }
        ensureLoaded()
        let key = trackKey(for: track)
        if entries[key]?.sourceRaw == source.rawValue {
            entries.removeValue(forKey: key)
            persist()
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(entries) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }
}
