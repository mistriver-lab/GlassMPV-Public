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
        XCTAssertNil(
            LocalHTTPStreamProxy.buildHLSSegmentRetryURL(
                originalURL: partialQuery,
                fallbackQuery: "x=999&auth_key=abc"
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

    func testMultiRelayAnchorProtectionAndStallGapBudgetReset() throws {
        let ahead1 = ProxyRouteChunkCache.effectivePrefetchAhead(activeRelayCount: 1)
        let ahead2 = ProxyRouteChunkCache.effectivePrefetchAhead(activeRelayCount: 2)
        let ahead3 = ProxyRouteChunkCache.effectivePrefetchAhead(activeRelayCount: 3)
        XCTAssertGreaterThanOrEqual(ahead1, 12)
        XCTAssertGreaterThan(ahead1, ahead2)
        XCTAssertGreaterThanOrEqual(ahead2, ahead3)
        XCTAssertLessThanOrEqual(
            3 * (ahead3 + 2),
            ProxyRouteChunkCache.maxCachedChunks
        )

        let url = try XCTUnwrap(URL(string: "https://dl-pc-zb.drive.quark.cn/file/test.mp4"))
        let cache = ProxyRouteChunkCache(
            upstreamURL: url,
            headers: [:],
            onCookieResponse: { _ in },
            onLog: { _, _ in }
        )
        let sample = Data(repeating: 0x22, count: 64)
        let tokenA = NSObject()
        let tokenB = NSObject()
        cache.registerRelayAnchor(id: ObjectIdentifier(tokenA), chunkIndex: 80)
        cache.registerRelayAnchor(id: ObjectIdentifier(tokenB), chunkIndex: 120)

        for idx in 80...85 {
            cache.debugSeedCachedChunk(idx, data: sample)
        }
        for idx in 120...125 {
            cache.debugSeedCachedChunk(idx, data: sample)
        }
        for idx in 200..<218 {
            cache.debugSeedCachedChunk(idx, data: sample)
        }
        cache.pruneOutOfWindowTasks(around: 210)
        XCTAssertTrue(cache.hasCachedChunk(80), "多路活跃锚点 A 分块不得被另一路 B/远端缓存淘汰")
        XCTAssertTrue(cache.hasCachedChunk(120), "多路活跃锚点 B 分块不得被淘汰")
        cache.unregisterRelayAnchor(id: ObjectIdentifier(tokenA))
        cache.unregisterRelayAnchor(id: ObjectIdentifier(tokenB))

        XCTAssertFalse(RemoteStreamOpticalFlowWorker.shouldResetBudgetAfterStallGap(lastCompletedTime: 0, now: 10))
        XCTAssertFalse(RemoteStreamOpticalFlowWorker.shouldResetBudgetAfterStallGap(lastCompletedTime: 100.0, now: 100.8))
        XCTAssertTrue(RemoteStreamOpticalFlowWorker.shouldResetBudgetAfterStallGap(lastCompletedTime: 100.0, now: 102.0))
    }

    func testSmallRangeUsesChunkCacheAndFetchStallWatchdog() {
        XCTAssertFalse(LocalHTTPStreamProxy.shouldUseChunkedCacheRelay(rangeLength: 2, totalLength: 100_000_000, isManifest: false))
        XCTAssertTrue(LocalHTTPStreamProxy.shouldUseChunkedCacheRelay(rangeLength: 65_536, totalLength: 100_000_000, isManifest: false))
        XCTAssertTrue(LocalHTTPStreamProxy.shouldUseChunkedCacheRelay(rangeLength: 1_048_576, totalLength: 100_000_000, isManifest: false))
        XCTAssertFalse(LocalHTTPStreamProxy.shouldUseChunkedCacheRelay(rangeLength: 65_536, totalLength: 100_000_000, isManifest: true))

        XCTAssertFalse(UpstreamChunkFetchTask.isChunkFetchStalled(now: 100.0, lastProgressTimestamp: 96.5))
        XCTAssertTrue(UpstreamChunkFetchTask.isChunkFetchStalled(now: 100.0, lastProgressTimestamp: 95.5))

        XCTAssertNil(OpticalFlowFramePacer.recommendedGentleCatchupLagSeconds(isInterpolationEnabled: false, targetFPS: .x2))
        XCTAssertEqual(OpticalFlowFramePacer.recommendedGentleCatchupLagSeconds(isInterpolationEnabled: true, targetFPS: .x2), 0.080)
        XCTAssertEqual(OpticalFlowFramePacer.recommendedGentleCatchupLagSeconds(isInterpolationEnabled: true, targetFPS: .fps60), 0.080)
        XCTAssertEqual(OpticalFlowFramePacer.recommendedGentleCatchupLagSeconds(isInterpolationEnabled: true, targetFPS: .fps120), 0.045)
    }
}
