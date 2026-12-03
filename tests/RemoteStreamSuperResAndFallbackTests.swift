import XCTest
@testable import GlassMPV

final class RemoteStreamSuperResAndFallbackTests: XCTestCase {
    func testLookaheadFallbackRemoteSpatial2xAndMKVSkipGuards() {
        // 1. Seek/Stall 后 lookahead 连续未命中须允许回退 queryTime（不再永久锁死）
        XCTAssertTrue(
            RemoteOpticalFlowBudgetPlanner.shouldFallbackFromLookaheadToCurrentTime(
                presentedCount: 0,
                lookaheadHits: 0,
                didLogFirstFrameAfterReset: true,
                consecutiveLookaheadMissTicks: 0
            )
        )
        XCTAssertTrue(
            RemoteOpticalFlowBudgetPlanner.shouldFallbackFromLookaheadToCurrentTime(
                presentedCount: 11819,
                lookaheadHits: 211,
                didLogFirstFrameAfterReset: false,
                consecutiveLookaheadMissTicks: 1
            ),
            "Seek 重置后首帧未吐出前，即使已有历史送显计数也应允许回退 queryTime"
        )
        XCTAssertFalse(
            RemoteOpticalFlowBudgetPlanner.shouldFallbackFromLookaheadToCurrentTime(
                presentedCount: 500,
                lookaheadHits: 120,
                didLogFirstFrameAfterReset: true,
                consecutiveLookaheadMissTicks: 3
            )
        )
        XCTAssertTrue(
            RemoteOpticalFlowBudgetPlanner.shouldFallbackFromLookaheadToCurrentTime(
                presentedCount: 500,
                lookaheadHits: 120,
                didLogFirstFrameAfterReset: true,
                consecutiveLookaheadMissTicks: 8
            ),
            "连续 8 tick 未命中 lookahead 时必须触发当前帧回退恢复"
        )

        // 2. 云端流 spatial2x 仅在 2× 且非 4K 条件下前置入列，多相档位与 4K 必须拒绝
        let plan1440Spatial = RemoteOpticalFlowBudgetPlanner.buildRemoteCandidatePlan(
            sourceWidth: 1440,
            sourceHeight: 810,
            targetFPS: .x2,
            maxInterpolatedFrames: 1,
            requestedSpatial2x: true
        )
        XCTAssertEqual(plan1440Spatial.first?.spatial2x, true)
        XCTAssertEqual(plan1440Spatial.first?.width, 1440)
        XCTAssertEqual(plan1440Spatial.first?.height, 810)
        XCTAssertTrue(plan1440Spatial.contains(where: { !$0.spatial2x && $0.width == 1440 && $0.height == 810 }))

        let plan4KSpatial = RemoteOpticalFlowBudgetPlanner.buildRemoteCandidatePlan(
            sourceWidth: 3840,
            sourceHeight: 2160,
            targetFPS: .x2,
            maxInterpolatedFrames: 1,
            requestedSpatial2x: true
        )
        XCTAssertFalse(plan4KSpatial.contains(where: \.spatial2x))

        let plan60Spatial = RemoteOpticalFlowBudgetPlanner.buildRemoteCandidatePlan(
            sourceWidth: 1440,
            sourceHeight: 810,
            targetFPS: .fps60,
            maxInterpolatedFrames: 3,
            requestedSpatial2x: true
        )
        XCTAssertFalse(plan60Spatial.contains(where: \.spatial2x))

        // 3. 非原生封装文件名应跳过原画直链回退探测
        XCTAssertTrue(StreamContainerMagicProbe.shouldSkipOriginalStreamFallback(fileName: "环太平洋.mkv"))
        XCTAssertTrue(StreamContainerMagicProbe.shouldSkipOriginalStreamFallback(fileName: "demo.WEBM "))
        XCTAssertTrue(StreamContainerMagicProbe.shouldSkipOriginalStreamFallback(fileName: "clip.avi"))
        XCTAssertFalse(StreamContainerMagicProbe.shouldSkipOriginalStreamFallback(fileName: "movie.mp4"))
        XCTAssertFalse(StreamContainerMagicProbe.shouldSkipOriginalStreamFallback(fileName: "movie.mov"))
        XCTAssertFalse(StreamContainerMagicProbe.shouldSkipOriginalStreamFallback(fileName: "stream.m3u8"))
    }

    func testPlaybackSpeedDisplayRefreshScalingAndLateGrace() {
        let baseRate = OpticalFlowTargetFPS.x2.effectiveTargetFPS(sourceFPS: 25.0)
        XCTAssertEqual(baseRate, 50.0, accuracy: 0.01)

        // 25fps × 2× @ 1.5x 倍速需 75fps 屏幕输出，必须突破 60Hz 上探至 120Hz ProMotion
        let scaled15x = OpticalFlowResolutionPlanner.effectiveDisplayRefreshTargetFPS(
            baseTargetFPS: baseRate,
            playbackSpeed: 1.5
        )
        XCTAssertEqual(scaled15x, 75.0, accuracy: 0.01)
        let range15x = OpticalFlowResolutionPlanner.recommendedDisplayFrameRateRange(
            targetFPS: scaled15x,
            isInterpolationEnabled: true,
            maxScreenFPS: 120,
            isLowPowerMode: false
        )
        XCTAssertEqual(range15x.maximum, 120)
        XCTAssertEqual(range15x.preferred, 120)

        // PiP 小窗态收束至 ≤60Hz 节能保稳
        let pipRate = OpticalFlowResolutionPlanner.effectiveDisplayRefreshTargetFPS(
            baseTargetFPS: baseRate,
            playbackSpeed: 1.5,
            isPictureInPictureActive: true
        )
        XCTAssertEqual(pipRate, 60.0, accuracy: 0.01)

        // 高倍速媒体时钟宽限期与墙钟帧预算同步缩放
        XCTAssertEqual(
            OpticalFlowResolutionPlanner.speedAdjustedMaxLateGraceSeconds(baseGraceSeconds: 0.120, playbackSpeed: 1.5),
            0.180,
            accuracy: 0.001
        )
        XCTAssertEqual(
            OpticalFlowResolutionPlanner.effectiveWallClockSourceIntervalMs(sourceFPS: 25.0, playbackSpeed: 2.0),
            20.0,
            accuracy: 0.01
        )
    }
}
