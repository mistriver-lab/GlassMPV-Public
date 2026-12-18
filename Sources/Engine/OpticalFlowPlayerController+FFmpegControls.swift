import Foundation
import QuartzCore

extension OpticalFlowPlayerController {
    @MainActor
    func selectFFmpegAudioTrack(at index: Int) {
        guard index >= 0, index < availableAudioTracks.count else { return }
        selectedAudioTrackIndex = index
        ffmpegSession?.selectAudioTrack(optionIndex: index)
        appendLog("[ffmpeg][audio] 用户切换音轨: \(availableAudioTracks[index].displayName)")
    }

    @MainActor
    func selectFFmpegSubtitleTrack(streamIndex: Int?) {
        ffmpegSession?.selectSubtitleTrack(streamIndex: streamIndex)
    }

    @MainActor
    func setFFmpegSubtitleEncoding(_ encoding: SubtitleTextEncodingOption) {
        ffmpegSession?.setSubtitleEncoding(encoding)
    }

    @MainActor
    func setAudioEnhancementPreset(_ preset: AudioEnhancementPreset) {
        audioEnhancementPreset = preset
        ffmpegSession?.setAudioEnhancementPreset(preset)
    }

    @MainActor
    func recordRenderBusyDrop() {
        rawDropBusyCount += 1
        remoteFlowWorker?.notifyRenderBusyDrop()
    }

    @MainActor
    func updateRemoteFlowQualityCooperation() {
        let enabled = (videoEnhancementPreset == .animeLineArt)
        remoteFlowWorker?.updateQualityEnhancementCooperation(enabled)
    }

    @MainActor
    func setFFmpegInterpolationEnabled(_ enabled: Bool, targetFPS: OpticalFlowTargetFPS, spatial2x: Bool = false) {
        let safeSrc = sourceFPS > 1.0 ? sourceFPS : 24.0
        if !enabled {
            bufferLock.lock()
            remoteInterpolationActiveFlag = false
            remoteActiveClockSnapshotPTS = -1
            remoteIsSeekPendingSnapshot = false
            bufferLock.unlock()
            isInterpolationEnabled = false
            enableSpatial2xUpscale = false
            let previousWorker = remoteFlowWorker
            remoteFlowWorker = nil
            previousWorker?.shutdown()
            clearBufferedFrames()
            remoteCadenceGuard.reset()
            interpolatedFPS = safeSrc
            rawActualOutputFPS = safeSrc
            actualOutputFPS = safeSrc
            activeBackendLabel = "FFmpeg硬解直通"
            if videoEnhancementPreset == .off {
                displayContainer?.setMetalOverlayActive(false)
                metalEnhancerStorage?.releaseScalerResources()
            }
            if isPaused, let layer = displayLayer, let frame = lastRemoteRawSourceBuffer ?? lastRawPresentedBuffer {
                presentFrame(frame, ptsSeconds: CACurrentMediaTime(), on: layer, isRefresh: true)
            }
            syncDisplayLinkState()
            flushPublishedTelemetryIfNeeded(force: true)
            appendLog("[ffmpeg][switch] 在线关闭补帧，已切回 FFmpeg 硬解直通")
            return
        }

        isInterpolationEnabled = true
        requestedTargetFPS = targetFPS
        effectiveTargetFPS = targetFPS
        let is4K = SuperResolutionPolicy.isAlready4K(width: videoWidth, height: videoHeight)
        enableSpatial2xUpscale = spatial2x && targetFPS.allowsSpatial2x && !is4K
        interpolatedFPS = targetFPS.effectiveTargetFPS(sourceFPS: safeSrc)
        let limits = OpticalFlowResolutionPlanner.recommendedQueueLimits(
            targetFPS: resolvedDisplayTargetRateForCurrentSpeed(baseTargetRate: interpolatedFPS)
        )
        updateQueueLimits(maxQueued: limits.maxQueued, prebuffer: limits.prebuffer)
        remotePacerLagSeconds = RemoteOpticalFlowBudgetPlanner.recommendedPacerLagSeconds(
            sourceFPS: safeSrc,
            averageInterpolationMs: 0,
            targetFPS: targetFPS
        )
        let ffmpegLead = RemoteOpticalFlowBudgetPlanner.recommendedDecodeLookaheadSeconds(
            pacerLagSeconds: remotePacerLagSeconds
        )
        clearBufferedFrames()
        remoteCadenceGuard.reset()
        bufferLock.lock()
        remoteInterpolationActiveFlag = true
        remoteQueueLagSnapshotSeconds = remotePacerLagSeconds
        remoteDecodeLeadSnapshotSeconds = ffmpegLead
        remoteIsSeekPendingSnapshot = false
        bufferLock.unlock()
        let validator: (@Sendable (UInt64) -> Bool)?
        let firstBatchHandler: (@Sendable (UInt64, Double) -> Void)?
        if let activeSession = ffmpegSession {
            validator = { [weak activeSession] gen in
                activeSession?.matchesActiveSeekGeneration(gen) ?? false
            }
            firstBatchHandler = { [weak activeSession] gen, firstPTS in
                activeSession?.markVideoReadyForStart(generation: gen, firstVideoPTS: firstPTS)
            }
        } else {
            validator = nil
            firstBatchHandler = nil
        }
        remoteFlowWorker = makeRemoteFlowWorker(
            targetFPS: targetFPS,
            sourceFPS: safeSrc,
            token: currentSessionToken(),
            seekGenerationValidator: validator,
            onFirstBatchEnqueued: firstBatchHandler
        )
        activeBackendLabel = "FFmpeg·ANE准备中"
        syncDisplayLinkState()
        flushPublishedTelemetryIfNeeded(force: true)
        appendLog("[ffmpeg][switch] 在线开启补帧: \(targetFPS.shortBadge)")
    }

    @MainActor
    func updateFFmpegTargetConfiguration(targetFPS: OpticalFlowTargetFPS, spatial2x: Bool) {
        requestedTargetFPS = targetFPS
        effectiveTargetFPS = targetFPS
        let safeSrc = sourceFPS > 1.0 ? sourceFPS : 24.0
        let is4K = SuperResolutionPolicy.isAlready4K(width: videoWidth, height: videoHeight)
        let allowedSpatial = isInterpolationEnabled && spatial2x && targetFPS.allowsSpatial2x && !is4K
        enableSpatial2xUpscale = allowedSpatial
        interpolatedFPS = isInterpolationEnabled
            ? targetFPS.effectiveTargetFPS(sourceFPS: safeSrc)
            : safeSrc
        syncDisplayLinkState()
        if isInterpolationEnabled {
            let limits = OpticalFlowResolutionPlanner.recommendedQueueLimits(
                targetFPS: resolvedDisplayTargetRateForCurrentSpeed(baseTargetRate: interpolatedFPS)
            )
            updateQueueLimits(maxQueued: limits.maxQueued, prebuffer: limits.prebuffer)
            remotePacerLagSeconds = RemoteOpticalFlowBudgetPlanner.recommendedPacerLagSeconds(
                sourceFPS: safeSrc,
                averageInterpolationMs: 0,
                targetFPS: targetFPS
            )
            let ffmpegLead = RemoteOpticalFlowBudgetPlanner.recommendedDecodeLookaheadSeconds(
                pacerLagSeconds: remotePacerLagSeconds
            )
            bufferLock.lock()
            remoteQueueLagSnapshotSeconds = remotePacerLagSeconds
            remoteDecodeLeadSnapshotSeconds = ffmpegLead
            bufferLock.unlock()
        }
        clearBufferedFrames()
        remoteCadenceGuard.reset()
        metalEnhancerStorage?.releaseScalerResources()
        remoteFlowWorker?.reconfigure(
            targetFPS: targetFPS,
            sourceFPS: safeSrc,
            spatial2x: allowedSpatial,
            enginePreference: interpolationEnginePreference
        )
        appendLog("[ffmpeg][switch] 在线切换目标档位: \(targetFPS.shortBadge) (spatial2x=\(allowedSpatial))")
    }

    @MainActor
    func stopFFmpegSession() {
        ffmpegSession?.stop()
        ffmpegSession = nil
        isFFmpegStream = false
        isRemoteBuffering = false
        bufferLock.lock()
        didNotifyFFmpegFirstFrame = false
        bufferLock.unlock()
    }

    @MainActor
    func handleMemoryWarning(currentMemoryMB: Double) {
        ffmpegSession?.handleMemoryWarning()
        metalEnhancerStorage?.reset()
        URLCache.shared.removeAllCachedResponses()
        appendLog(String(format: "[mem-warn] 系统内存警告 (appMem=%.1fMB)，已限制后台预缓存并清理纹理/URL缓存", currentMemoryMB))
    }
}
