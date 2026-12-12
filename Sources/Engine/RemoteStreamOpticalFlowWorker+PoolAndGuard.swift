import Foundation
import CoreVideo
import QuartzCore

extension RemoteOpticalFlowBudgetPlanner {
    static func shouldDisableVTSROnResolutionDowngrade(renderBusyOverload: Bool) -> Bool {
        renderBusyOverload
    }

    static func vtsrBudgetDisabledLogMessage(
        targetTier: OpticalFlowTargetFPS,
        avgMs: Double,
        sourceIntervalMs: Double,
        renderBusyOverload: Bool
    ) -> String {
        let reason = renderBusyOverload ? "GPU渲染拥堵丢帧" : "联合耗时持续超预算"
        return "[remote][perf] \(targetTier.shortBadge)+VTSR \(reason) (均值=\(String(format: "%.1f", avgMs))ms, 预算=\(String(format: "%.1f", sourceIntervalMs))ms)，先关闭 VTSR 保持 \(targetTier.shortBadge)（720p + MetalFX HDR）"
    }
}

extension RemoteStreamOpticalFlowWorker {
    func notifyRenderBusyDrop() {
        let now = CACurrentMediaTime()
        lock.lock()
        if isTemporarySpeedBoost || OpticalFlowResolutionPlanner.shouldSuppressResolutionDowngradeForPlaybackSpeed(playbackSpeed) {
            lock.unlock()
            return
        }
        if renderBusyWindowStart <= 0 || (now - renderBusyWindowStart) > 3.0 {
            renderBusyWindowStart = now; pendingRenderBusyDrops = 1
        } else { pendingRenderBusyDrops += 1 }
        lock.unlock()
    }

    func consumeRenderBusyOverloadAndRecordSource(_ srcLongSide: Int) -> Bool {
        let now = CACurrentMediaTime()
        lock.lock()
        lastSourceLongSide = max(lastSourceLongSide, srcLongSide)
        if renderBusyWindowStart > 0 && (now - renderBusyWindowStart) > 3.0 {
            pendingRenderBusyDrops = 0; renderBusyWindowStart = 0
        }
        let overload = pendingRenderBusyDrops >= 16
        if overload { pendingRenderBusyDrops = 0; renderBusyWindowStart = 0 }
        lock.unlock()
        return overload
    }

    func updatePlaybackSpeed(_ speed: Double) {
        let clamped = speed.isFinite ? max(0.25, min(3.0, speed)) : 1.0
        lock.lock()
        self.playbackSpeed = clamped
        self.pendingRenderBusyDrops = 0
        self.renderBusyWindowStart = 0
        self.warmupPairsRemaining = max(self.warmupPairsRemaining, 4)
        lock.unlock()
    }

    func setTemporarySpeedBoost(_ active: Bool) {
        lock.lock()
        isTemporarySpeedBoost = active
        pendingRenderBusyDrops = 0
        renderBusyWindowStart = 0
        warmupPairsRemaining = max(warmupPairsRemaining, 6)
        lock.unlock()
    }

    func readIsTemporarySpeedBoost() -> Bool {
        lock.lock()
        let v = isTemporarySpeedBoost
        lock.unlock()
        return v
    }

    func clearPendingRenderBusyDrops() {
        lock.lock()
        pendingRenderBusyDrops = 0
        renderBusyWindowStart = 0
        lock.unlock()
    }

    var debugPendingRenderBusyDropsCount: Int {
        lock.lock()
        let count = pendingRenderBusyDrops
        lock.unlock()
        return count
    }

#if !targetEnvironment(simulator)
    func flushExcessPixelBufferPools() {
        let pools: [CVPixelBufferPool?] = [
            sourceNormPool,
            destPool,
            origSpatial2xPool,
            letterboxCropPool,
            letterboxOrigPool,
            vtsrDestPool,
            orig1080Pool,
            flowDestPool
        ]
        for case let pool? in pools {
            CVPixelBufferPoolFlush(pool, .excessBuffers)
        }
    }
#endif
}
