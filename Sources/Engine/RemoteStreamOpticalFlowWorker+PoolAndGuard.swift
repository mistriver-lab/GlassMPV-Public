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
    static let speedRestoreRenderBusyExemptSeconds: CFTimeInterval = 3.0
    static let seekRenderBusyExemptSeconds: CFTimeInterval = 2.5
    static let stallGapRenderBusyExemptSeconds: CFTimeInterval = 2.0
    static let renderBusyMinSpanSeconds: CFTimeInterval = 1.0

    func notifyRenderBusyDrop(now: CFTimeInterval = CACurrentMediaTime()) {
        lock.lock()
        if isTemporarySpeedBoost
            || OpticalFlowResolutionPlanner.shouldSuppressResolutionDowngradeForPlaybackSpeed(playbackSpeed)
            || now < renderBusyExemptUntil {
            lock.unlock()
            return
        }
        if renderBusyWindowStart <= 0 || (now - renderBusyWindowStart) > 3.0 {
            renderBusyWindowStart = now; pendingRenderBusyDrops = 1
        } else { pendingRenderBusyDrops += 1 }
        lock.unlock()
    }

    func consumeRenderBusyOverloadAndRecordSource(_ srcLongSide: Int, now: CFTimeInterval = CACurrentMediaTime()) -> Bool {
        lock.lock()
        lastSourceLongSide = max(lastSourceLongSide, srcLongSide)
        if now < renderBusyExemptUntil {
            pendingRenderBusyDrops = 0; renderBusyWindowStart = 0
            lock.unlock()
            return false
        }
        if renderBusyWindowStart > 0 && (now - renderBusyWindowStart) > 3.0 {
            pendingRenderBusyDrops = 0; renderBusyWindowStart = 0
        }
        let sustained = renderBusyWindowStart > 0 && (now - renderBusyWindowStart) >= Self.renderBusyMinSpanSeconds
        let overload = sustained && pendingRenderBusyDrops >= 16
        if overload { pendingRenderBusyDrops = 0; renderBusyWindowStart = 0 }
        lock.unlock()
        return overload
    }

    func extendRenderBusyExempt(for duration: CFTimeInterval, now: CFTimeInterval = CACurrentMediaTime()) {
        lock.lock()
        pendingRenderBusyDrops = 0
        renderBusyWindowStart = 0
        renderBusyExemptUntil = max(renderBusyExemptUntil, now + duration)
        lock.unlock()
    }

    func consumePendingPoolFlushRequest() -> Bool {
        lock.lock()
        let requested = wantsPoolFlush
        wantsPoolFlush = false
        lock.unlock()
        return requested
    }

    func updatePlaybackSpeed(_ speed: Double, now: CFTimeInterval = CACurrentMediaTime()) {
        let clamped = speed.isFinite ? max(0.25, min(3.0, speed)) : 1.0
        lock.lock()
        let wasSuppressed = OpticalFlowResolutionPlanner.shouldSuppressResolutionDowngradeForPlaybackSpeed(self.playbackSpeed)
        let isSuppressed = OpticalFlowResolutionPlanner.shouldSuppressResolutionDowngradeForPlaybackSpeed(clamped)
        self.playbackSpeed = clamped
        self.pendingRenderBusyDrops = 0
        self.renderBusyWindowStart = 0
        if wasSuppressed != isSuppressed {
            self.wantsPoolFlush = true
        }
        if wasSuppressed && !isSuppressed {
            self.renderBusyExemptUntil = max(self.renderBusyExemptUntil, now + Self.speedRestoreRenderBusyExemptSeconds)
            self.warmupPairsRemaining = max(self.warmupPairsRemaining, 8)
        } else {
            self.warmupPairsRemaining = max(self.warmupPairsRemaining, 4)
        }
        lock.unlock()
    }

    func setTemporarySpeedBoost(_ active: Bool, now: CFTimeInterval = CACurrentMediaTime()) {
        lock.lock()
        let wasActive = isTemporarySpeedBoost
        isTemporarySpeedBoost = active
        pendingRenderBusyDrops = 0
        renderBusyWindowStart = 0
        if wasActive != active {
            wantsPoolFlush = true
        }
        if wasActive && !active {
            renderBusyExemptUntil = max(renderBusyExemptUntil, now + Self.speedRestoreRenderBusyExemptSeconds)
            warmupPairsRemaining = max(warmupPairsRemaining, 8)
        } else {
            warmupPairsRemaining = max(warmupPairsRemaining, 6)
        }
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

    static func shouldResetBudgetAfterStallGap(
        lastCompletedTime: CFTimeInterval,
        now: CFTimeInterval,
        thresholdSeconds: CFTimeInterval = 1.5
    ) -> Bool {
        lastCompletedTime > 0 && (now - lastCompletedTime) > thresholdSeconds
    }

    func flushExcessPixelBufferPoolsIfAvailable() {
#if !targetEnvironment(simulator)
        flushExcessPixelBufferPools()
#endif
    }

    func flushExcessPixelBufferPoolsForSpeedBypassIfNeeded(enteringBypass: Bool) {
#if !targetEnvironment(simulator)
        let memMB = (speedBypassFrameCounter % 30 == 0) ? DeviceDiagnosticsSampler.currentMemoryFootprintMB() : 0
        let highMem = memMB >= 1350.0
        if enteringBypass || speedBypassFrameCounter % 96 == 0 || highMem {
            flushExcessPixelBufferPools()
            if highMem {
                let nowHost = CACurrentMediaTime()
                if nowHost - lastBypassPoolFlushLogHost >= 15.0 {
                    lastBypassPoolFlushLogHost = nowHost
                    onLog?(String(format: "[remote][mem-guard] 倍速直通内存达高水位(%.1fMB)，已主动清理多余缓冲池", memMB))
                }
            }
        }
#endif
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
            vtsrLetterboxCropPool,
            orig1080Pool,
            flowDestPool
        ]
        for case let pool? in pools {
            CVPixelBufferPoolFlush(pool, .excessBuffers)
        }
    }
#endif
}
