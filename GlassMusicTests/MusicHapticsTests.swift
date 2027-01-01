import MediaPlayer
import XCTest
@testable import GlassMusic

final class MusicHapticsTests: XCTestCase {

    func testMusicHapticsStatusSummaryStates() {
        let inactive = MusicHapticsEngine.statusSummary(
            isSystemActive: false,
            hasAppleHaptics: true,
            isStreaming: true,
            activeISRC: "TWK970801412",
            streamCode: "TWK970801412"
        )
        XCTAssertEqual(inactive.pillText, "未开启")
        XCTAssertEqual(inactive.tone, .inactive)

        let streaming = MusicHapticsEngine.statusSummary(
            isSystemActive: true,
            hasAppleHaptics: true,
            isStreaming: true,
            activeISRC: "TWK970801412",
            streamCode: "TWK970801412"
        )
        XCTAssertEqual(streaming.pillText, "触感震动中")
        XCTAssertEqual(streaming.tone, .streaming)
        XCTAssertTrue(streaming.subtitle.contains("TWK970801412"))

        let waiting = MusicHapticsEngine.statusSummary(
            isSystemActive: true,
            hasAppleHaptics: true,
            isStreaming: false,
            activeISRC: "TWK970801412",
            streamCode: nil
        )
        XCTAssertEqual(waiting.pillText, "系统受限")
        XCTAssertEqual(waiting.tone, .matchedWaiting)

        let unavailable = MusicHapticsEngine.statusSummary(
            isSystemActive: true,
            hasAppleHaptics: false,
            isStreaming: false,
            activeISRC: "TWK971901101",
            streamCode: nil
        )
        XCTAssertEqual(unavailable.pillText, "系统已开启")
        XCTAssertEqual(unavailable.tone, .activeIdle)
        XCTAssertTrue(unavailable.subtitle.contains("暂无该曲目触感轨"))

        let missingISRC = MusicHapticsEngine.statusSummary(
            isSystemActive: true,
            hasAppleHaptics: false,
            isStreaming: false,
            activeISRC: nil,
            streamCode: nil
        )
        XCTAssertEqual(missingISRC.pillText, "系统已开启")
        XCTAssertEqual(missingISRC.tone, .activeIdle)
        XCTAssertTrue(missingISRC.subtitle.contains("未获取到 ISRC"))
    }

    func testYouTubeStreamAssetLoaderProxyAndHeaders() {
        let ytMP4 = ResolvedAudio(
            url: URL(string: "https://rr3---sn-ajogu5-5v.googlevideo.com/videoplayback?itag=18&mime=video/mp4")!,
            source: .youtube,
            format: .aacMP4,
            providerDetail: "yt-webkit:video-src(aacMP4):abc",
            headers: [:]
        )
        let ytHLS = ResolvedAudio(
            url: URL(string: "https://manifest.googlevideo.com/api/manifest/hls_playlist/x.m3u8")!,
            source: .youtube,
            format: .hls,
            providerDetail: "yt-webkit:fetch-hls(hls):abc",
            headers: [:]
        )
        let bili = ResolvedAudio(
            url: URL(string: "https://upos.bilivideo.com/a.mp4")!,
            source: .bilibili,
            format: .aacMP4,
            providerDetail: "bili:BV1",
            headers: [:]
        )
        XCTAssertTrue(YouTubeStreamAssetLoader.shouldProxy(ytMP4))
        XCTAssertFalse(YouTubeStreamAssetLoader.shouldProxy(ytHLS))
        XCTAssertFalse(YouTubeStreamAssetLoader.shouldProxy(bili))

        let cleaned = YouTubeStreamAssetLoader.sanitizedHeaders(from: [
            "User-Agent": "Mozilla/5.0",
            "Origin": "https://m.youtube.com",
            "Host": "rr3.googlevideo.com",
            "Range": "bytes=0-1",
        ])
        XCTAssertNil(cleaned["Origin"])
        XCTAssertNil(cleaned["Host"])
        XCTAssertNil(cleaned["Range"])
        XCTAssertEqual(cleaned["Referer"], "https://m.youtube.com/")
        XCTAssertEqual(cleaned["User-Agent"], "Mozilla/5.0")

        XCTAssertEqual(
            YouTubeStreamAssetLoader.resolvedContentTypeIdentifier(
                for: URL(string: "https://rr1.googlevideo.com/videoplayback?itag=140&mime=audio%2Fmp4")!,
                responseMIMEType: nil
            ),
            "public.mpeg-4-audio"
        )
        XCTAssertEqual(
            YouTubeStreamAssetLoader.resolvedContentTypeIdentifier(
                for: URL(string: "https://rr1.googlevideo.com/videoplayback?itag=18&mime=video%2Fmp4")!,
                responseMIMEType: "video/mp4"
            ),
            "public.mpeg-4"
        )
        XCTAssertTrue(YouTubeStreamAssetLoader.isRetryableTransportError(
            NSError(domain: NSURLErrorDomain, code: NSURLErrorNetworkConnectionLost)
        ))
        XCTAssertFalse(YouTubeStreamAssetLoader.isRetryableTransportError(
            NSError(domain: "YouTubeStreamAssetLoader", code: 403)
        ))
    }

    func testBuildNowPlayingMetadataForMusicHaptics() {
        let track = Track(
            id: "spotify:track:test-1",
            title: "听妈妈的话",
            artist: "周杰伦",
            album: "依然范特西"
        )
        let info = AudioPlayerManager.buildNowPlayingMetadata(
            track: track,
            duration: 265,
            elapsed: 42,
            isPlaying: true,
            queueIndex: 0,
            queueCount: 5,
            resolvedISRC: "tw-k97-08-01412"
        )
        XCTAssertEqual(info[MPNowPlayingInfoPropertyInternationalStandardRecordingCode] as? String, "TWK970801412")
        XCTAssertEqual(info[MPNowPlayingInfoPropertyExternalContentIdentifier] as? String, "spotify:track:test-1")
        XCTAssertEqual(info[MPNowPlayingInfoPropertyDefaultPlaybackRate] as? Double, 1.0)
        XCTAssertEqual(info[MPNowPlayingInfoPropertyPlaybackRate] as? Double, 1.0)
        XCTAssertEqual(info[MPNowPlayingInfoPropertyIsLiveStream] as? Bool, false)
        XCTAssertNotNil(info[MPMediaItemPropertyPersistentID] as? NSNumber)
        XCTAssertEqual(info[MPMediaItemPropertyPlaybackDuration] as? TimeInterval, 265)
        XCTAssertEqual(info[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? TimeInterval, 42)

        let bufferingInfo = AudioPlayerManager.buildNowPlayingMetadata(
            track: track,
            duration: 265,
            elapsed: 0,
            isPlaying: true,
            queueIndex: 0,
            queueCount: 5,
            resolvedISRC: "TWK970801412",
            effectivePlaybackRate: 0.0
        )
        XCTAssertEqual(bufferingInfo[MPNowPlayingInfoPropertyPlaybackRate] as? Double, 0.0)
        XCTAssertEqual(bufferingInfo[MPNowPlayingInfoPropertyIsLiveStream] as? Bool, false)

        let zeroDurationInfo = AudioPlayerManager.buildNowPlayingMetadata(
            track: track,
            duration: 0,
            elapsed: 0,
            isPlaying: false,
            queueIndex: 0,
            queueCount: 1,
            resolvedISRC: nil
        )
        XCTAssertNil(zeroDurationInfo[MPMediaItemPropertyPlaybackDuration])
        XCTAssertNil(zeroDurationInfo[MPNowPlayingInfoPropertyInternationalStandardRecordingCode])
    }

    func testParentheticalSubtitleCleanAndCoreScoreMatch() {
        XCTAssertEqual(ArtistNormalizer.cleanTitleForSearch("柳叶笺（Original Version）"), "柳叶笺")
        XCTAssertEqual(ArtistNormalizer.cleanTitleForSearch("Song (Official Audio)"), "Song")

        let score = RealAudioService.score(
            candidateTitle: "坠落那夜 - 火晚晴",
            uploader: "火晚晴",
            duration: 210,
            expectedTitle: "坠落那夜（Falling）",
            expectedArtist: "火晚晴 / Hugo",
            expectedAlbum: "",
            expectedDuration: 212
        )
        XCTAssertGreaterThanOrEqual(score, 0.70)
    }

    func testQQMusicLyricScoreThresholdMatchesNormalizedScale() {
        XCTAssertLessThanOrEqual(LyricsService.qqMusicMinCandidateScore, 0.5)
        let exact = LyricsService.scoreCandidate(
            candidateTitle: "把回忆拼好给你",
            candidateArtist: "王贰浪",
            candidateDuration: 242,
            expectedTitle: "把回忆拼好给你",
            expectedArtist: "王贰浪",
            expectedDuration: 243,
            isSynced: true
        )
        XCTAssertGreaterThanOrEqual(exact, LyricsService.qqMusicMinCandidateScore)
    }

    func testLRCLIBResponseDecodesDuration() throws {
        let json = #"{"trackName":"Watch Me Work","artistName":"Tinashe","duration":266.5,"syncedLyrics":"[00:10.00]Hello"}"#
        let decoded = try JSONDecoder().decode(LRCLIBResponse.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.duration ?? 0, 266.5, accuracy: 0.01)
        XCTAssertEqual(decoded.trackName, "Watch Me Work")
    }

    func testWordKaraokeOnlyEngagesWithTrueWordTimings() {
        // Line-only LRC must never trigger synthetic equal-speed character wiping
        XCTAssertFalse(
            AppleMusicLyricRow.shouldUseWordKaraoke(
                isCurrent: true,
                isSynced: true,
                enableWordGlow: true,
                hasWordTiming: false
            )
        )
        // True word-timed TTML/YRC engages karaoke wipe when active & enabled
        XCTAssertTrue(
            AppleMusicLyricRow.shouldUseWordKaraoke(
                isCurrent: true,
                isSynced: true,
                enableWordGlow: true,
                hasWordTiming: true
            )
        )
        // Inactive or disabled glow never engages karaoke wipe
        XCTAssertFalse(
            AppleMusicLyricRow.shouldUseWordKaraoke(
                isCurrent: false,
                isSynced: true,
                enableWordGlow: true,
                hasWordTiming: true
            )
        )
        XCTAssertFalse(
            AppleMusicLyricRow.shouldUseWordKaraoke(
                isCurrent: true,
                isSynced: true,
                enableWordGlow: false,
                hasWordTiming: true
            )
        )
    }

    func testStaggeredLyricSpringDelayWave() {
        XCTAssertEqual(AppleMusicLyricRow.staggeredSpringDelay(distance: 0, isCurrent: true, isUserScrolling: false), 0)
        XCTAssertEqual(AppleMusicLyricRow.staggeredSpringDelay(distance: 2, isCurrent: false, isUserScrolling: true), 0)
        let d1 = AppleMusicLyricRow.staggeredSpringDelay(distance: 1, isCurrent: false, isUserScrolling: false)
        let d2 = AppleMusicLyricRow.staggeredSpringDelay(distance: 2, isCurrent: false, isUserScrolling: false)
        let d4 = AppleMusicLyricRow.staggeredSpringDelay(distance: 4, isCurrent: false, isUserScrolling: false)
        let d8 = AppleMusicLyricRow.staggeredSpringDelay(distance: 8, isCurrent: false, isUserScrolling: false)
        XCTAssertGreaterThan(d1, 0)
        XCTAssertGreaterThan(d2, d1)
        XCTAssertGreaterThan(d4, d2)
        XCTAssertEqual(d4, d8, accuracy: 0.0001)
    }

    func testYouTubeCircuitBreakerRemainingCooldown() {
        let breaker = YouTubeStreamCircuitBreaker()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertEqual(breaker.remainingCooldownSeconds(now: t0), 0)
        XCTAssertFalse(breaker.recordFailure(now: t0))
        XCTAssertFalse(breaker.recordFailure(now: t0.addingTimeInterval(5)))
        XCTAssertTrue(breaker.recordFailure(now: t0.addingTimeInterval(10)))
        XCTAssertGreaterThan(breaker.remainingCooldownSeconds(now: t0.addingTimeInterval(20)), 90)
        breaker.reset()
        XCTAssertEqual(breaker.remainingCooldownSeconds(now: t0.addingTimeInterval(25)), 0)
    }

    func testGlassMusicAppShortcutsRegistered() {
        let shortcuts = GlassMusicAppShortcuts.appShortcuts
        XCTAssertEqual(shortcuts.count, 6)
    }
}
