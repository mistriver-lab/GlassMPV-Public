import XCTest
@testable import GlassMPV

final class QuarkCacheAndSpeedGateTests: XCTestCase {
    func testBuildHLSSegmentRetryURLAndTailReadPruneSafety() throws {
        let baseNoQuery = try XCTUnwrap(URL(string: "https://video-play-h-zb.drive.quark.cn/seg/0.ts"))
        let filled = LocalHTTPStreamProxy.buildHLSSegmentRetryURL(
            originalURL: baseNoQuery,
            fallbackQuery: "auth_key=abc&t=123"
        )
        XCTAssertEqual(filled?.absoluteString, "https://video-play-h-zb.drive.quark.cn/seg/0.ts?auth_key=abc&t=123")

        let partialQuery = try XCTUnwrap(URL(string: "https://video-play-h-zb.drive.quark.cn/seg/0.ts?x=1"))
        let merged = LocalHTTPStreamProxy.buildHLSSegmentRetryURL(
            originalURL: partialQuery,
            fallbackQuery: "x=999&auth_key=abc"
        )
        XCTAssertEqual(merged?.absoluteString, "https://video-play-h-zb.drive.quark.cn/seg/0.ts?x=1&auth_key=abc")

        let alreadyComplete = try XCTUnwrap(URL(string: "https://video-play-h-zb.drive.quark.cn/seg/0.ts?auth_key=abc"))
        XCTAssertNil(
            LocalHTTPStreamProxy.buildHLSSegmentRetryURL(
                originalURL: alreadyComplete,
                fallbackQuery: "auth_key=def"
            )
        )

        let cache = ProxyRouteChunkCache(
            upstreamURL: baseNoQuery,
            headers: [:],
            onCookieResponse: { _ in },
            onLog: { _, _ in }
        )
        let sample = Data(repeating: 0x11, count: 64)
        for idx in 0..<10 {
            cache.debugSeedCachedChunk(idx, data: sample)
        }
        cache.pruneOutOfWindowTasks(around: 1619)
        for idx in 0..<10 {
            XCTAssertTrue(cache.hasCachedChunk(idx), "尾读 moov 不得驱逐主播放流已缓存分块 #\(idx)")
        }
    }

    func testSpeedBypassVerdictAnd4KNativeDirectDrawGate() {
        let bypassedZero = InterpolationVerdict.evaluateANE(
            isEnabled: true,
            interpolatedCount: 0,
            failedCount: 0,
            presentedCount: 1681,
            actualOutputFPS: 37.5,
            sourceFPS: 25.0,
            errorMessage: nil,
            targetLabel: "2×",
            isSpeedBypassed: true,
            playbackSpeed: 1.5
        )
        XCTAssertEqual(bypassedZero.shortLabel, "倍速原画直通")
        XCTAssertFalse(bypassedZero.isEffective)

        let bypassedWithHistory = InterpolationVerdict.evaluateANE(
            isEnabled: true,
            interpolatedCount: 343,
            failedCount: 0,
            presentedCount: 2829,
            actualOutputFPS: 37.6,
            sourceFPS: 25.0,
            errorMessage: nil,
            targetLabel: "2×",
            isSpeedBypassed: true,
            playbackSpeed: 2.0
        )
        XCTAssertEqual(bypassedWithHistory.shortLabel, "倍速原画直通")
        XCTAssertFalse(bypassedWithHistory.isEffective)

        let base = VideoEnhancementPlanner.parameters(for: .lowResSuperRes, strength: .standard)
        let gated4K = VideoEnhancementPlanner.effectiveDirectDrawParameters(
            base: base,
            preset: .lowResSuperRes,
            inputWidth: 3840,
            inputHeight: 2160,
            outputFPS: 25.0
        )
        XCTAssertTrue(gated4K.is4KGatedDirectDraw)
        XCTAssertEqual(gated4K.params.deblurStrength, 0, accuracy: 0.0001)
        XCTAssertEqual(gated4K.params.lineDarken, 0, accuracy: 0.0001)
        XCTAssertLessThanOrEqual(gated4K.params.casStrength, 0.22)
        XCTAssertFalse(gated4K.params.wantsSpatialUpscale)

        let non4K = VideoEnhancementPlanner.effectiveDirectDrawParameters(
            base: base,
            preset: .lowResSuperRes,
            inputWidth: 1920,
            inputHeight: 1080,
            outputFPS: 50.0
        )
        XCTAssertFalse(non4K.is4KGatedDirectDraw)
        XCTAssertEqual(non4K.params, base)
    }
}
