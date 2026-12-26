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
        XCTAssertEqual(info[MPMediaItemPropertyPlaybackDuration] as? TimeInterval, 265)
        XCTAssertEqual(info[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? TimeInterval, 42)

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
}
