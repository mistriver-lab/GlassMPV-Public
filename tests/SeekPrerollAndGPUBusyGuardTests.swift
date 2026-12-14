import XCTest
@testable import GlassMPV

final class SeekPrerollAndGPUBusyGuardTests: XCTestCase {
    func testGPUBusyDowngradeDisablesVTSRAndSpeedBoostClearsRenderBusyCount() {
        XCTAssertTrue(RemoteOpticalFlowBudgetPlanner.shouldDisableVTSROnResolutionDowngrade(renderBusyOverload: true))
        XCTAssertFalse(RemoteOpticalFlowBudgetPlanner.shouldDisableVTSROnResolutionDowngrade(renderBusyOverload: false))

        let msg2x = RemoteOpticalFlowBudgetPlanner.vtsrBudgetDisabledLogMessage(
            targetTier: .x2,
            avgMs: 32.0,
            sourceIntervalMs: 41.7,
            renderBusyOverload: false
        )
        XCTAssertTrue(msg2x.contains("2×+VTSR"))
        XCTAssertTrue(msg2x.contains("保持 2×"))
        XCTAssertFalse(msg2x.contains("60fps"))

        let msgBusy = RemoteOpticalFlowBudgetPlanner.vtsrBudgetDisabledLogMessage(
            targetTier: .fps60,
            avgMs: 28.5,
            sourceIntervalMs: 41.7,
            renderBusyOverload: true
        )
        XCTAssertTrue(msgBusy.contains("60fps+VTSR"))
        XCTAssertTrue(msgBusy.contains("GPU渲染拥堵丢帧"))

        let worker = RemoteStreamOpticalFlowWorker(targetFPS: .x2, sourceFPS: 24.0) { _, _, _, _ in }
        worker.notifyRenderBusyDrop()
        XCTAssertEqual(worker.debugPendingRenderBusyDropsCount, 1)

        // 2× 倍速期间清零残留拥堵计数并屏蔽新累加
        worker.setTemporarySpeedBoost(true)
        XCTAssertEqual(worker.debugPendingRenderBusyDropsCount, 0)
        worker.notifyRenderBusyDrop()
        XCTAssertEqual(worker.debugPendingRenderBusyDropsCount, 0)

        let t0: CFTimeInterval = 1000.0
        worker.setTemporarySpeedBoost(false, now: t0)
        XCTAssertEqual(worker.debugPendingRenderBusyDropsCount, 0)
        // 松手回 1× 后 3.0s 冷却豁免期内免疫丢帧计数
        worker.notifyRenderBusyDrop(now: t0 + 1.5)
        XCTAssertEqual(worker.debugPendingRenderBusyDropsCount, 0)
        // 冷却窗结束后恢复计数，但不足 1.0s 跨度不得误降档
        worker.notifyRenderBusyDrop(now: t0 + 3.2)
        XCTAssertEqual(worker.debugPendingRenderBusyDropsCount, 1)
        for _ in 0..<15 { worker.notifyRenderBusyDrop(now: t0 + 3.4) }
        XCTAssertFalse(worker.consumeRenderBusyOverloadAndRecordSource(3840, now: t0 + 3.4))
        // 持续跨度 >= 1.0s 且 >= 16 次才触发真拥堵降档
        XCTAssertTrue(worker.consumeRenderBusyOverloadAndRecordSource(3840, now: t0 + 4.3))

        // Seek 后 2.5s 冷却窗清零并屏蔽瞬态拥堵
        worker.reset(now: t0 + 10.0)
        worker.notifyRenderBusyDrop(now: t0 + 11.0)
        XCTAssertEqual(worker.debugPendingRenderBusyDropsCount, 0)

        worker.updatePlaybackSpeed(2.0, now: t0 + 20.0)
        XCTAssertEqual(worker.debugPendingRenderBusyDropsCount, 0)
        worker.notifyRenderBusyDrop(now: t0 + 20.5)
        XCTAssertEqual(worker.debugPendingRenderBusyDropsCount, 0)
        worker.shutdown()
    }

    func testFFmpegSeekPrerollPolicySkipsKeyframeLeadInAndHasSafetyCap() {
        XCTAssertNil(FFmpegSeekPrerollPolicy.initialPrerollTarget(for: 0.0))
        XCTAssertNil(FFmpegSeekPrerollPolicy.initialPrerollTarget(for: 0.2))
        XCTAssertEqual(FFmpegSeekPrerollPolicy.initialPrerollTarget(for: 2562.9), 2562.9)

        // 2562.9s 目标点：2556.1s 关键帧前置帧应被丢弃，2562.80s 容差内应放行
        XCTAssertTrue(
            FFmpegSeekPrerollPolicy.shouldDiscardFrame(
                pts: 2556.1,
                targetSeconds: 2562.9,
                toleranceSeconds: FFmpegSeekPrerollPolicy.videoPrerollToleranceSeconds
            )
        )
        XCTAssertFalse(
            FFmpegSeekPrerollPolicy.shouldDiscardFrame(
                pts: 2562.80,
                targetSeconds: 2562.9,
                toleranceSeconds: FFmpegSeekPrerollPolicy.videoPrerollToleranceSeconds
            )
        )
        // 音频容差 0.08s
        XCTAssertTrue(
            FFmpegSeekPrerollPolicy.shouldDiscardFrame(
                pts: 2562.75,
                targetSeconds: 2562.9,
                toleranceSeconds: FFmpegSeekPrerollPolicy.audioPrerollToleranceSeconds
            )
        )
        XCTAssertFalse(
            FFmpegSeekPrerollPolicy.shouldDiscardFrame(
                pts: 2562.85,
                targetSeconds: 2562.9,
                toleranceSeconds: FFmpegSeekPrerollPolicy.audioPrerollToleranceSeconds
            )
        )
        // 超过 18s 安全上限必须放行，防止极端文件卡死
        XCTAssertFalse(
            FFmpegSeekPrerollPolicy.shouldDiscardFrame(
                pts: 2540.0,
                targetSeconds: 2562.9,
                toleranceSeconds: FFmpegSeekPrerollPolicy.videoPrerollToleranceSeconds
            )
        )
    }
}
