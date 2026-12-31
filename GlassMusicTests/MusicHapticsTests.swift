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
        XCTAssertEqual(waiting.pillText, "已匹配·待下发")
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
}
