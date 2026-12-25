import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import QuartzCore
import UIKit
import VideoToolbox

struct OpticalFlowPiPRuntimeState: @unchecked Sendable {
    var isAppInBackground: Bool = false
    var isTransitioningToPiP: Bool = false
    var didSeedDisplayLayerForPiP: Bool = false
    var lastPiPRendererFlushHostTime: CFTimeInterval = 0
    var backgroundPiPTimer: DispatchSourceTimer?
    var pipSubtitleCompositor: PiPSubtitleCompositor?
    var pipSubtitleSnapshotProvider: (@MainActor (_ mediaTime: Double) -> PiPSubtitleSnapshot?)?
    var onSpatial2xHardwareRejected: (@MainActor (_ reason: String) -> Void)?
    var onPictureInPicturePlaybackStateChanged: (@MainActor () -> Void)?

    nonisolated init() {}
}

extension OpticalFlowPlayerController {
    @MainActor
    var shouldBypassMetalForBackgroundOrPiP: Bool {
        isPictureInPictureActive || pipState.isAppInBackground || pipState.isTransitioningToPiP
    }

    @MainActor
    var isSpeedBypassingOpticalFlow: Bool {
        guard isInterpolationEnabled else { return false }
        let safeSrc = sourceFPS > 1.0 ? sourceFPS : 24.0
        return activeBackendLabel == "倍速原画直通"
            || OpticalFlowResolutionPlanner.shouldBypassOpticalFlowForPlaybackSpeed(
                sourceFPS: safeSrc,
                playbackSpeed: Double(playbackSpeed)
            )
    }

    @MainActor
    func resolvedDisplayTargetRateForCurrentSpeed(baseTargetRate: Double) -> Double {
        let safeSrc = sourceFPS > 1.0 ? sourceFPS : 24.0
        let speed = Double(playbackSpeed)
        let effectiveBase: Double
        if !isInterpolationEnabled {
            effectiveBase = baseTargetRate
        } else if OpticalFlowResolutionPlanner.shouldBypassOpticalFlowForPlaybackSpeed(sourceFPS: safeSrc, playbackSpeed: speed) {
            effectiveBase = safeSrc
        } else {
            let cappedTier = OpticalFlowResolutionPlanner.speedCappedTargetTier(
                requestedTier: effectiveTargetFPS,
                sourceFPS: safeSrc,
                playbackSpeed: speed
            )
            effectiveBase = min(baseTargetRate, cappedTier.effectiveTargetFPS(sourceFPS: safeSrc))
        }
        return OpticalFlowResolutionPlanner.effectiveDisplayRefreshTargetFPS(
            baseTargetFPS: effectiveBase,
            playbackSpeed: speed,
            isPictureInPictureActive: isPictureInPictureActive
        )
    }

    @MainActor
    func currentLookaheadLeadSeconds(wantsLookahead: Bool) -> Double {
        guard wantsLookahead else { return 0 }
        let baseLead = RemoteOpticalFlowBudgetPlanner.recommendedDecodeLookaheadSeconds(
            pacerLagSeconds: remotePacerLagSeconds
        )
        let speedFactor = max(1.0, min(3.0, Double(playbackSpeed)))
        return min(0.20, baseLead * speedFactor)
    }

    @MainActor
    func currentEstimatedOutputBatchSize(sourceFPS safeSrc: Double) -> Int {
        let speed = Double(playbackSpeed)
        if OpticalFlowResolutionPlanner.shouldBypassOpticalFlowForPlaybackSpeed(
            sourceFPS: safeSrc,
            playbackSpeed: speed
        ) {
            return 1
        }
        let cappedTier = OpticalFlowResolutionPlanner.speedCappedTargetTier(
            requestedTier: effectiveTargetFPS,
            sourceFPS: safeSrc,
            playbackSpeed: speed
        )
        let baseTargetFPS = cappedTier.effectiveTargetFPS(sourceFPS: safeSrc)
        let speedFactor = max(1.0, min(3.0, speed))
        return max(1, Int(ceil((baseTargetFPS * speedFactor) / max(12.0, safeSrc))))
    }

    @MainActor
    func currentRemoteLateGraceSeconds() -> Double {
        let base: Double = (effectiveTargetFPS == .fps120) ? 0.115 : 0.120
        return OpticalFlowResolutionPlanner.speedAdjustedMaxLateGraceSeconds(
            baseGraceSeconds: base,
            playbackSpeed: Double(playbackSpeed)
        )
    }

    @MainActor
    func currentEffectiveSourceIntervalMs(sourceFPS safeSrc: Double) -> Double {
        OpticalFlowResolutionPlanner.effectiveWallClockSourceIntervalMs(
            sourceFPS: safeSrc,
            playbackSpeed: Double(playbackSpeed)
        )
    }

    @MainActor
    func applySpeedChangeToPipeline(_ speed: Double) {
        remoteFlowWorker?.updatePlaybackSpeed(speed)
        if isInterpolationEnabled {
            let safeSrc = sourceFPS > 1.0 ? sourceFPS : 24.0
            let bypassed = OpticalFlowResolutionPlanner.shouldBypassOpticalFlowForPlaybackSpeed(
                sourceFPS: safeSrc,
                playbackSpeed: speed
            )
            let cappedTier = OpticalFlowResolutionPlanner.speedCappedTargetTier(
                requestedTier: effectiveTargetFPS,
                sourceFPS: safeSrc,
                playbackSpeed: speed
            )
            let baseTarget = bypassed
                ? safeSrc
                : cappedTier.effectiveTargetFPS(sourceFPS: safeSrc)
            let displayRate = OpticalFlowResolutionPlanner.effectiveDisplayRefreshTargetFPS(
                baseTargetFPS: baseTarget,
                playbackSpeed: speed,
                isPictureInPictureActive: isPictureInPictureActive
            )
            let newLimits = OpticalFlowResolutionPlanner.recommendedQueueLimits(targetFPS: displayRate)
            updateQueueLimits(maxQueued: newLimits.maxQueued, prebuffer: newLimits.prebuffer)
        }
        syncDisplayLinkState()
        syncBackgroundPiPTimerState()
        syncDisplayTimebaseRateForPiPIfNeeded()
        pipState.onPictureInPicturePlaybackStateChanged?()
    }

    @MainActor
    func handleRemoteTargetDowngrade(lowerTier: OpticalFlowTargetFPS, reason: String) {
        let safeSrc = sourceFPS > 1.0 ? sourceFPS : 24.0
        effectiveTargetFPS = lowerTier
        interpolatedFPS = lowerTier.effectiveTargetFPS(sourceFPS: safeSrc)
        let displayRate = OpticalFlowResolutionPlanner.effectiveDisplayRefreshTargetFPS(
            baseTargetFPS: interpolatedFPS,
            playbackSpeed: Double(playbackSpeed),
            isPictureInPictureActive: isPictureInPictureActive
        )
        let nextLimits = OpticalFlowResolutionPlanner.recommendedQueueLimits(targetFPS: displayRate)
        updateQueueLimits(maxQueued: nextLimits.maxQueued, prebuffer: nextLimits.prebuffer)
        remotePacerLagSeconds = RemoteOpticalFlowBudgetPlanner.recommendedPacerLagSeconds(
            sourceFPS: safeSrc,
            averageInterpolationMs: 0,
            targetFPS: lowerTier
        )
        syncDisplayLinkState()
        appendLog("[remote][perf] \(reason)")
    }

    @MainActor
    func seedDisplayLayerForPiPIfNeeded(_ pixelBuffer: CVPixelBuffer) {
        guard !pipState.didSeedDisplayLayerForPiP, let layer = displayLayer else { return }
        guard let sampleBuffer = makeSampleBuffer(from: pixelBuffer, ptsSeconds: max(0, currentTime)) else { return }
        let renderer = layer.sampleBufferRenderer
        if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
            renderer.flush()
        }
        guard renderer.isReadyForMoreMediaData else { return }
        renderer.enqueue(sampleBuffer)
        pipState.didSeedDisplayLayerForPiP = true
        pipState.onPictureInPicturePlaybackStateChanged?()
    }

    @MainActor
    func prepareForPictureInPictureTransition() {
        guard currentURL != nil else { return }
        pipState.isTransitioningToPiP = true
        displayContainer?.setMetalOverlayActive(false)
        syncDisplayTimebaseForPiP(flushRenderer: true)
        if let layer = displayLayer,
           let frame = lastRawPresentedBuffer ?? lastRemoteRawSourceBuffer {
            presentFrame(frame, ptsSeconds: max(0, currentTime), on: layer, isRefresh: true)
            pipState.didSeedDisplayLayerForPiP = true
        }
        syncDisplayLinkState()
        syncBackgroundPiPTimerState()
        pipState.onPictureInPicturePlaybackStateChanged?()
    }

    @MainActor
    func setTemporarySpeedBoost(_ active: Bool) {
        remoteFlowWorker?.setTemporarySpeedBoost(active)
    }

    @MainActor
    func updateAppBackgroundState(_ isBackground: Bool) {
        pipState.isAppInBackground = isBackground
        if isBackground {
            if isFFmpegStream && !isPictureInPictureActive && !pipState.isTransitioningToPiP {
                let wasSuspended = ffmpegSession?.setVideoDecodingSuspended(true) ?? false
                if !wasSuspended {
                    appendLog("[ffmpeg][bg] 进入后台/锁屏，暂停 VideoToolbox 视频解码防止会话失效")
                }
            }
            if currentURL != nil {
                displayContainer?.setMetalOverlayActive(false)
                if let layer = displayLayer,
                   let frame = lastRawPresentedBuffer ?? lastRemoteRawSourceBuffer {
                    presentFrame(frame, ptsSeconds: max(0, currentTime), on: layer, isRefresh: true)
                }
            }
        } else if !isPictureInPictureActive {
            pipState.isTransitioningToPiP = false
            syncDisplayTimebaseRateForPiPIfNeeded()
            if isFFmpegStream {
                let wasSuspended = ffmpegSession?.setVideoDecodingSuspended(false) ?? false
                if wasSuspended {
                    let targetPTS = ffmpegSession?.currentPlaybackClockSeconds() ?? currentTime
                    appendLog(String(format: "[ffmpeg][fg] 返回前台，自动重建视频解码器并同步至 t=%.2fs", targetPTS))
                }
            }
            if currentURL != nil {
                refreshDisplayedFrameForQualityChange()
            }
        }
        syncDisplayLinkState()
        syncBackgroundPiPTimerState()
    }

    @MainActor
    func compositePiPSubtitleIfNeeded(_ buffer: CVPixelBuffer) -> CVPixelBuffer {
        guard isPictureInPictureActive || pipState.isTransitioningToPiP else {
            return buffer
        }
        let mediaTime = isFFmpegStream
            ? (ffmpegSession?.currentPlaybackClockSeconds() ?? currentTime)
            : currentTime
        guard let snapshot = pipState.pipSubtitleSnapshotProvider?(mediaTime), snapshot.hasContent else {
            return buffer
        }
        let compositor: PiPSubtitleCompositor
        if let existing = pipState.pipSubtitleCompositor {
            compositor = existing
        } else {
            let created = PiPSubtitleCompositor()
            pipState.pipSubtitleCompositor = created
            compositor = created
        }
        return compositor.compositeIfNeeded(sourceBuffer: buffer, snapshot: snapshot)
    }

    @MainActor
    func resumeIfNeededFromPiPReturn(shouldPlay: Bool) {
        pipState.isAppInBackground = false
        pipState.isTransitioningToPiP = false
        guard currentURL != nil else { return }
        AudioSessionHelper.activateMoviePlayback(context: "pip.return") { self.appendLog($0) }
        if shouldPlay {
            if isPaused {
                togglePlayPause()
            } else if isFFmpegStream {
                ffmpegSession?.setPaused(false)
                ffmpegSession?.setSpeed(Double(playbackSpeed))
            } else {
                audioPlayer?.rate = playbackSpeed
                startActiveClockIfNeeded()
            }
        }
        syncDisplayTimebaseRateForPiPIfNeeded()
        syncDisplayLinkState()
        syncBackgroundPiPTimerState()
        refreshDisplayedFrameForQualityChange()
    }

    @MainActor
    func updatePictureInPictureActiveState(_ active: Bool) {
        let changed = (isPictureInPictureActive != active)
        isPictureInPictureActive = active
        if active {
            if isFFmpegStream && (ffmpegSession?.setVideoDecodingSuspended(false) == true) {
                seekFFmpeg(to: ffmpegSession?.currentPlaybackClockSeconds() ?? currentTime)
            }
            pipState.isTransitioningToPiP = false
            pipState.lastPiPRendererFlushHostTime = CACurrentMediaTime()
            displayContainer?.setMetalOverlayActive(false)
            syncDisplayTimebaseForPiP(flushRenderer: true)
            if let layer = displayLayer,
               let frame = lastRawPresentedBuffer ?? lastRemoteRawSourceBuffer {
                presentFrame(frame, ptsSeconds: max(0, currentTime), on: layer, isRefresh: true)
            }
        } else {
            pipState.isTransitioningToPiP = false
            pipState.lastPiPRendererFlushHostTime = 0
            pipState.pipSubtitleCompositor?.releaseResources()
            displayLayer?.sampleBufferRenderer.flush(removingDisplayedImage: false, completionHandler: nil)
            if let tb = displayTimebase {
                CMTimebaseSetRate(tb, rate: 1.0)
            }
            if !pipState.isAppInBackground && currentURL != nil {
                refreshDisplayedFrameForQualityChange()
            }
        }
        if changed {
            appendLog(active ? "[pip] 已进入系统画中画悬浮窗（渲染切换至 AVSampleBufferDisplayLayer）" : "[pip] 已退出画中画，恢复主播放器视图")
        }
        syncDisplayLinkState()
        syncBackgroundPiPTimerState()
        pipState.onPictureInPicturePlaybackStateChanged?()
    }

    @MainActor
    func flushPiPRendererPeriodicallyIfNeeded(on layer: AVSampleBufferDisplayLayer) {
        guard isPictureInPictureActive else { return }
        let now = CACurrentMediaTime()
        if pipState.lastPiPRendererFlushHostTime <= 0 {
            pipState.lastPiPRendererFlushHostTime = now
            return
        }
        if now - pipState.lastPiPRendererFlushHostTime >= 60.0 {
            pipState.lastPiPRendererFlushHostTime = now
            layer.sampleBufferRenderer.flush(removingDisplayedImage: false, completionHandler: nil)
        }
    }

    @MainActor
    func syncDisplayTimebaseForPiP(flushRenderer: Bool) {
        if flushRenderer, let renderer = displayLayer?.sampleBufferRenderer {
            renderer.flush(removingDisplayedImage: false, completionHandler: nil)
        }
        guard let tb = displayTimebase else { return }
        let safeCurrent = max(0, currentTime.isFinite ? currentTime : 0)
        CMTimebaseSetTime(tb, time: CMTime(seconds: safeCurrent, preferredTimescale: 600))
        let targetRate: Float64 = isPaused ? 0.0 : Float64(max(0.25, min(3.0, Double(playbackSpeed))))
        CMTimebaseSetRate(tb, rate: targetRate)
    }

    @MainActor
    func updateBufferedDurationFromAVPlayerItem(_ item: AVPlayerItem?, currentSeconds: Double) {
        let ranges = item?.loadedTimeRanges.map(\.timeRangeValue) ?? []
        var maxBufferedEnd = 0.0
        for range in ranges {
            let start = range.start.seconds
            let end = start + range.duration.seconds
            guard start.isFinite, end.isFinite else { continue }
            if currentSeconds >= start - 0.5 && currentSeconds <= end + 0.5 {
                maxBufferedEnd = max(maxBufferedEnd, end)
            } else if end > maxBufferedEnd && maxBufferedEnd == 0 {
                maxBufferedEnd = end
            }
        }
        let itemDur = item?.duration.seconds ?? 0
        let validDur = (itemDur.isFinite && itemDur > 0) ? itemDur : self.duration
        self.bufferedDurationSeconds = validDur > 0 ? min(validDur, max(0, maxBufferedEnd)) : max(0, maxBufferedEnd)
    }

    @MainActor
    func syncDisplayTimebaseRateForPiPIfNeeded() {
        guard let tb = displayTimebase else { return }
        if isPictureInPictureActive || pipState.isTransitioningToPiP {
            let targetRate: Float64 = isPaused ? 0.0 : Float64(max(0.25, min(3.0, Double(playbackSpeed))))
            CMTimebaseSetRate(tb, rate: targetRate)
        } else {
            CMTimebaseSetRate(tb, rate: 1.0)
        }
    }

    @MainActor
    func syncBackgroundPiPTimerState() {
        let needsFallbackTimer = (
            currentURL != nil
            && !isPaused
            && isPictureInPictureActive
            && (pipState.isAppInBackground || displayContainer?.isProMotionLinkActive != true)
        )
        guard needsFallbackTimer else {
            pipState.backgroundPiPTimer?.cancel()
            pipState.backgroundPiPTimer = nil
            return
        }
        if pipState.backgroundPiPTimer != nil {
            return
        }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + .milliseconds(16), repeating: .milliseconds(16), leeway: .milliseconds(2))
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.isPaused, self.currentURL != nil, self.isPictureInPictureActive else { return }
                if CACurrentMediaTime() - self.lastDisplayTickHostTime >= 0.014 {
                    self.onDisplayTick()
                }
            }
        }
        pipState.backgroundPiPTimer = timer
        timer.resume()
    }

    @MainActor
    func resetBackgroundAndPiPState(preservingCallbacks: Bool) {
        pipState.backgroundPiPTimer?.cancel()
        pipState.backgroundPiPTimer = nil
        pipState.isTransitioningToPiP = false
        pipState.didSeedDisplayLayerForPiP = false
        pipState.lastPiPRendererFlushHostTime = 0
        pipState.pipSubtitleCompositor?.releaseResources()
        isPictureInPictureActive = false
        if !preservingCallbacks {
            pipState.onSpatial2xHardwareRejected = nil
            pipState.onPictureInPicturePlaybackStateChanged = nil
            pipState.pipSubtitleSnapshotProvider = nil
        }
    }

#if !targetEnvironment(simulator)
    func normalizeSourceBufferIfNeeded(
        _ buffer: CVPixelBuffer,
        targetWidth: Int,
        targetHeight: Int,
        targetPixelFormat: OSType,
        forceNormalize: Bool,
        transferSession: VTPixelTransferSession?,
        pool: CVPixelBufferPool?
    ) -> CVPixelBuffer {
        let currentW = CVPixelBufferGetWidth(buffer)
        let currentH = CVPixelBufferGetHeight(buffer)
        let currentFmt = CVPixelBufferGetPixelFormatType(buffer)
        let hasIOSurface = CVPixelBufferGetIOSurface(buffer) != nil
        if !forceNormalize
            && currentW == targetWidth
            && currentH == targetHeight
            && currentFmt == targetPixelFormat
            && hasIOSurface {
            return buffer
        }
        guard let transferSession, let pool else { return buffer }
        var normalizedOpt: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &normalizedOpt) == kCVReturnSuccess,
              let normalized = normalizedOpt else {
            return buffer
        }
        CVBufferPropagateAttachments(buffer, normalized)
        if VTPixelTransferSessionTransferImage(transferSession, from: buffer, to: normalized) == noErr {
            CVBufferPropagateAttachments(buffer, normalized)
            return normalized
        }
        return buffer
    }

    func scaleIfNeeded(
        _ sourceBuffer: CVPixelBuffer,
        spatial2x: Bool,
        transferSession: VTPixelTransferSession?,
        pool: CVPixelBufferPool
    ) -> CVPixelBuffer {
        guard spatial2x, let transferSession else { return sourceBuffer }
        var scaledBuffer: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &scaledBuffer) == kCVReturnSuccess,
              let destBuffer = scaledBuffer else {
            return sourceBuffer
        }
        CVBufferPropagateAttachments(sourceBuffer, destBuffer)
        if VTPixelTransferSessionTransferImage(transferSession, from: sourceBuffer, to: destBuffer) == noErr {
            CVBufferPropagateAttachments(sourceBuffer, destBuffer)
            return destBuffer
        }
        return sourceBuffer
    }
#endif
}
