import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import QuartzCore

extension OpticalFlowPlayerController {
    @MainActor
    func startFFmpegStreamSession(
        url: URL,
        httpHeaders: [String: String],
        isHLS: Bool,
        targetFPS: OpticalFlowTargetFPS,
        startAt: Double,
        autoPlay: Bool,
        enableInterpolation: Bool,
        token: UUID
    ) {
        isFFmpegStream = true
        let remote = !url.isFileURL
        isRemoteStream = remote
        didTriggerUnsupportedContainerFallback = false
        clockSourceLabel = "FFmpeg音频"
        activeBackendLabel = enableInterpolation ? "FFmpeg·ANE准备中" : "FFmpeg硬解直通"
        pipelineStatusText = remote ? "正在通过 FFmpeg 内核连接云端流..." : "正在初始化 FFmpeg 解封装内核..."

        let playbackURL: URL
        let sessionHeaders: [String: String]
        if remote && !httpHeaders.isEmpty {
            let detectedHLS = isHLS
                || url.pathExtension.lowercased() == "m3u8"
                || url.absoluteString.lowercased().contains(".m3u8")
            playbackURL = LocalHTTPStreamProxy.shared.registerStream(
                url: url,
                headers: httpHeaders,
                isHLS: detectedHLS,
                enableMP4HEV1Patch: false,
                onCookieUpdate: onRemoteCookieRefresh,
                onLog: { [weak self] message in
                    Task { @MainActor [weak self] in
                        guard let self, self.isTokenValid(token) else { return }
                        self.appendLog(message)
                    }
                }
            )
            sessionHeaders = [:]
        } else {
            playbackURL = url
            sessionHeaders = httpHeaders
        }

        bufferLock.lock()
        ffmpegVideoWidthSnapshot = 0
        bufferLock.unlock()

        if enableInterpolation {
            let resolvedFPS = targetFPS.effectiveTargetFPS(sourceFPS: 24.0)
            let limits = OpticalFlowResolutionPlanner.recommendedQueueLimits(targetFPS: resolvedFPS)
            updateQueueLimits(maxQueued: limits.maxQueued, prebuffer: limits.prebuffer)
            remotePacerLagSeconds = RemoteOpticalFlowBudgetPlanner.recommendedPacerLagSeconds(
                sourceFPS: 24.0,
                averageInterpolationMs: 0,
                targetFPS: targetFPS
            )
            let ffmpegLead = RemoteOpticalFlowBudgetPlanner.recommendedDecodeLookaheadSeconds(
                pacerLagSeconds: remotePacerLagSeconds
            )
            bufferLock.lock()
            remoteInterpolationActiveFlag = true
            remoteQueueLagSnapshotSeconds = remotePacerLagSeconds
            remoteDecodeLeadSnapshotSeconds = ffmpegLead
            remoteActiveClockSnapshotPTS = startAt > 0.25 ? startAt : -1
            remoteIsSeekPendingSnapshot = false
            bufferLock.unlock()
            remoteFlowWorker = makeRemoteFlowWorker(
                targetFPS: targetFPS,
                sourceFPS: 24.0,
                token: token
            )
        } else {
            bufferLock.lock()
            remoteInterpolationActiveFlag = false
            remoteIsSeekPendingSnapshot = false
            bufferLock.unlock()
            remoteFlowWorker = nil
        }

        let session = FFmpegDemuxDecodeSession(
            url: playbackURL,
            headers: sessionHeaders,
            startAt: startAt,
            autoPlay: autoPlay,
            speed: Double(playbackSpeed)
        )
        session.canAcceptMoreVideoFrames = { [weak self] in
            guard let self, self.isTokenValid(token) else { return false }
            self.bufferLock.lock()
            let interpActive = self.remoteInterpolationActiveFlag
            let worker = self.remoteFlowWorker
            let queueCount = self.remoteFrameQueue.count
            let widthSnapshot = self.ffmpegVideoWidthSnapshot
            let maxQueued = self.maxQueuedFrames
            let lagSnapshot = self.remoteQueueLagSnapshotSeconds
            let leadSnapshot = self.remoteDecodeLeadSnapshotSeconds
            self.bufferLock.unlock()

            let passthroughCap = widthSnapshot >= 3000 ? 8 : 10
            guard interpActive, let worker else {
                return queueCount < passthroughCap
            }
            let targetFPSForCap = Double(maxQueued) * 2.0
            let queueCap = RemoteOpticalFlowBudgetPlanner.recommendedRemoteANEQueueCap(
                targetFPS: targetFPSForCap,
                maxQueued: maxQueued,
                pacerLagSeconds: lagSnapshot,
                decodeLeadSeconds: leadSnapshot
            )
            let batchSize = max(1, Int(ceil(max(24.0, min(120.0, targetFPSForCap)) / 24.0)))
            let workerPending = worker.pendingInputCountSnapshot()
            return RemoteOpticalFlowBudgetPlanner.shouldAcceptFFmpegDecodedVideoFrame(
                isInterpolationActive: true,
                workerPendingInputs: workerPending,
                queuedFrames: queueCount,
                queueCap: queueCap,
                batchSize: batchSize,
                passthroughCap: passthroughCap
            )
        }
        self.ffmpegSession = session

        session.onLog = { [weak self] msg in
            Task { @MainActor [weak self] in
                guard let self, self.isTokenValid(token) else { return }
                self.appendLog(msg)
            }
        }

        session.onBufferedTimeUpdate = { [weak self] bufferedEnd in
            Task { @MainActor [weak self] in
                guard let self, self.isTokenValid(token), self.ffmpegSession === session else { return }
                let validDur = self.duration
                let clamped = validDur > 0 ? min(validDur, max(0, bufferedEnd)) : max(0, bufferedEnd)
                if abs(clamped - self.bufferedDurationSeconds) >= 0.05 || (validDur > 0 && clamped >= validDur - 0.1) {
                    self.bufferedDurationSeconds = clamped
                }
            }
        }

        session.onReady = { [weak self] meta in
            Task { @MainActor [weak self] in
                guard let self, self.isTokenValid(token), self.ffmpegSession === session else { return }
                self.videoWidth = meta.width
                self.videoHeight = meta.height
                let safeFPS = (meta.fps.isFinite && meta.fps > 1.0 && meta.fps <= 240.0) ? meta.fps : 24.0
                self.sourceFPS = safeFPS
                if meta.duration > 0 {
                    self.duration = meta.duration
                }
                self.videoCodec = meta.videoCodecName.uppercased()
                self.bitDepthLabel = meta.isTenBit ? "10-bit" : "8-bit"
                self.isHDRContent = meta.isHDR
                self.isDolbyVisionContent = false
                self.rawHDRTransferName = meta.transferName
                self.isHDRActive = meta.isHDR && self.isEDREnabled
                self.hdrLabel = PlaybackHUDMetrics.formatHDRTag(
                    isHDRContent: meta.isHDR,
                    transferName: meta.transferName,
                    isHDRActive: self.isHDRActive,
                    isDolbyVision: false
                )
                self.availableAudioTracks = meta.audioTracks
                self.selectedAudioTrackIndex = meta.activeAudioTrackIndex

                let tier = self.effectiveTargetFPS
                self.interpolatedFPS = self.isInterpolationEnabled
                    ? tier.effectiveTargetFPS(sourceFPS: safeFPS)
                    : safeFPS
                if let worker = self.remoteFlowWorker {
                    let nextLimits = OpticalFlowResolutionPlanner.recommendedQueueLimits(targetFPS: self.interpolatedFPS)
                    self.updateQueueLimits(maxQueued: nextLimits.maxQueued, prebuffer: nextLimits.prebuffer)
                    self.remotePacerLagSeconds = RemoteOpticalFlowBudgetPlanner.recommendedPacerLagSeconds(
                        sourceFPS: safeFPS,
                        averageInterpolationMs: 0,
                        targetFPS: tier
                    )
                    self.updateFFmpegQueueLagSnapshot(self.remotePacerLagSeconds)
                    worker.reconfigure(
                        targetFPS: tier,
                        sourceFPS: safeFPS,
                        spatial2x: self.enableSpatial2xUpscale,
                        enginePreference: self.interpolationEnginePreference
                    )
                }

                self.ffmpegSubtitleTrackHandler?(meta.subtitleTracks)
                self.isLoadingPipeline = false
                self.pipelineStatusText = ""
                self.isPipelineReadyToPlay = true
                self.syncDisplayLinkState()
                self.appendLog("[ffmpeg] 内核已就绪 (\(FFmpegDemuxDecodeSession.runtimeLibraryVersions())) -> \(meta.width)×\(meta.height) @ \(String(format: "%.2f", safeFPS))fps")
            }
        }

        session.onVideoFrame = { [weak self] pts, box in
            guard let self, self.isTokenValid(token) else { return }
            self.handleFFmpegDecodedVideoFrame(pts: pts, box: box, token: token)
        }

        session.onSubtitleLines = { [weak self] lines, startTime, expiresAt in
            Task { @MainActor [weak self] in
                guard let self, self.isTokenValid(token) else { return }
                self.ffmpegLiveSubtitleHandler?(lines, startTime, expiresAt)
            }
        }

        session.onSubtitleBitmap = { [weak self] bitmap in
            Task { @MainActor [weak self] in
                guard let self, self.isTokenValid(token) else { return }
                self.ffmpegBitmapSubtitleHandler?(bitmap)
            }
        }

        session.onError = { [weak self] detail in
            Task { @MainActor [weak self] in
                guard let self, self.isTokenValid(token) else { return }
                self.isLoadingPipeline = false
                self.pipelineStatusText = ""
                self.isPaused = true
                self.syncDisplayLinkState()
                self.recordExternalError(detail)
            }
        }

        session.onEndOfStream = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isTokenValid(token) else { return }
                if self.isLoopingEnabled {
                    self.seekFFmpeg(to: 0)
                } else {
                    self.pauseFFmpeg()
                    self.onPlaybackFinished?()
                }
            }
        }

        session.start()
        syncDisplayLinkState()
    }

    @MainActor
    func upgradeCurrentStreamToFFmpeg(reason: String) {
        guard let url = currentURL else {
            recordExternalError(reason)
            return
        }
        let savedHeaders = currentHTTPHeaders
        let savedTitle = displayTitle
        let savedStreamLabel = activeStreamLabel
        let savedTargetFPS = requestedTargetFPS
        let savedSpatial = enableSpatial2xUpscale
        let savedStartAt = currentTime
        let savedAutoPlay = !isPaused
        let savedInterp = isInterpolationEnabled
        let savedHLS = url.pathExtension.lowercased() == "m3u8"
            || url.absoluteString.lowercased().contains(".m3u8")

        appendLog("[ffmpeg][fallback] \(reason) -> 自动切换至 FFmpeg 解封装内核")
        forceFFmpegNextLoad = true
        load(
            url: url,
            spatial2x: savedSpatial,
            targetFPS: savedTargetFPS,
            startAt: savedStartAt,
            autoPlay: savedAutoPlay,
            enableInterpolation: savedInterp,
            httpHeaders: savedHeaders,
            displayTitle: savedTitle,
            streamLabel: savedStreamLabel.isEmpty ? "FFmpeg解封装" : savedStreamLabel,
            isHLS: savedHLS
        )
    }

    private func handleFFmpegDecodedVideoFrame(
        pts: Double,
        box: RemoteSendablePixelBuffer,
        token: UUID
    ) {
        var shouldSubmitToWorker = false
        var shouldNotifyMainFrame = false

        let decodedWidth = CVPixelBufferGetWidth(box.buffer)
        bufferLock.lock()
        ffmpegVideoWidthSnapshot = decodedWidth
        let seekPending = remoteIsSeekPendingSnapshot
        let interpActive = remoteInterpolationActiveFlag && remoteFlowWorker != nil
        if !seekPending {
            if interpActive {
                shouldSubmitToWorker = true
            } else {
                let cap = 16
                if remoteFrameQueue.count >= cap {
                    remoteFrameQueue.removeFirst()
                }
                remoteFrameQueue.append((pts: pts, buffer: .pixelBuffer(box.buffer)))
                if pts > lastEnqueuedPTS {
                    lastEnqueuedPTS = pts
                }
            }
        }
        shouldNotifyMainFrame = !didNotifyFFmpegFirstFrame
        if shouldNotifyMainFrame {
            didNotifyFFmpegFirstFrame = true
        }
        bufferLock.unlock()

        if shouldSubmitToWorker, let worker = remoteFlowWorker {
            worker.submitFrame(pts: pts, box: box)
        }

        if shouldNotifyMainFrame {
            Task { @MainActor [weak self] in
                guard let self, self.isTokenValid(token) else { return }
                self.lastRemoteRawSourceBuffer = box.buffer
                self.inspectDecodedBufferColorOnceIfNeeded(box.buffer, token: token)
                if !self.didLogFirstRemoteFrame {
                    self.didLogFirstRemoteFrame = true
                    let w = CVPixelBufferGetWidth(box.buffer)
                    let h = CVPixelBufferGetHeight(box.buffer)
                    let fmt = Self.fourCCString(CVPixelBufferGetPixelFormatType(box.buffer))
                    self.appendLog("[ffmpeg] 首帧解码画面就绪: \(w)×\(h), fmt=\(fmt)")
                }
                if self.isPaused, let layer = self.displayLayer {
                    self.presentFrame(box.buffer, ptsSeconds: CACurrentMediaTime(), on: layer, isRefresh: true)
                }
            }
        }
    }

    @MainActor
    func handleFFmpegDisplayTick(on layer: AVSampleBufferDisplayLayer) {
        guard let session = ffmpegSession else { return }
        let hostTime = CACurrentMediaTime()
        let clockPTS = session.currentPlaybackClockSeconds()
        updateLatestAudioTime(clockPTS)
        if hostTime - lastCurrentTimePublishTimestamp >= 0.15 {
            lastCurrentTimePublishTimestamp = hostTime
            currentTime = clockPTS
        }

        let isInterp = isInterpolationEnabled && remoteFlowWorker != nil
        let ffmpegDecodeLead = isInterp
            ? RemoteOpticalFlowBudgetPlanner.recommendedDecodeLookaheadSeconds(pacerLagSeconds: remotePacerLagSeconds)
            : 0
        let effectiveLag = isInterp
            ? RemoteOpticalFlowBudgetPlanner.effectivePacerLagSeconds(
                pacerLagSeconds: remotePacerLagSeconds,
                decodeLeadSeconds: ffmpegDecodeLead
            )
            : 0
        let pacerNow = max(0, clockPTS - effectiveLag)

        var skippedStaleBurst = false
        bufferLock.lock()
        remoteQueueLagSnapshotSeconds = isInterp ? remotePacerLagSeconds : 0
        remoteDecodeLeadSnapshotSeconds = ffmpegDecodeLead
        remoteActiveClockSnapshotPTS = clockPTS
        remoteIsSeekPendingSnapshot = false
        if remoteFrameQueue.count > 2, pacerNow - remoteFrameQueue[0].pts > 0.40 {
            while remoteFrameQueue.count > 2, remoteFrameQueue[0].pts < pacerNow - 0.06 {
                remoteFrameQueue.removeFirst()
                skippedStaleBurst = true
            }
        }
        let gentleLag: Double? = (isInterp && effectiveTargetFPS == .fps120) ? 0.045 : nil
        let paceResult = OpticalFlowFramePacer.dequeueNextFrame(
            from: &remoteFrameQueue,
            now: pacerNow,
            isInterpolationEnabled: isInterp,
            maxLateGraceSeconds: isInterp ? 0.120 : 0.250,
            gentleCatchupLagSeconds: gentleLag
        )
        bufferLock.unlock()

        if skippedStaleBurst || paceResult.droppedCount > 0 {
            if paceResult.droppedCount > 0 {
                rawDroppedFrames += Int64(paceResult.droppedCount)
                rawDropLateCount += Int64(paceResult.droppedCount)
            }
        }

        if let payload = paceResult.frame,
           let mediaPTS = paceResult.presentedPTS,
           (!isInterp || remoteCadenceGuard.shouldAcceptQueueFrame(mediaPTS: mediaPTS)) {
            rawLatestAVDeltaMs = (mediaPTS - clockPTS) * 1000.0
            lastRemotePresentedHostTime = hostTime
            switch payload {
            case .pixelBuffer(let buffer):
                presentFrame(buffer, ptsSeconds: hostTime, on: layer)
            case .detailAssistedPixelBuffer(let buffer, let prevRaw, let currRaw, let phase):
                presentFrame(
                    buffer,
                    ptsSeconds: hostTime,
                    on: layer,
                    detailPrevRaw: prevRaw,
                    detailCurrRaw: currRaw,
                    detailPhase: phase
                )
            case .flowWarped(let prevBuffer, let currBuffer, let forwardFlow, let backwardFlow, let phase, let flowSignX, let flowSignY, let isNormalizedUV):
                presentFlowWarpedFrame(
                    prevBuffer: prevBuffer,
                    currBuffer: currBuffer,
                    forwardFlow: forwardFlow,
                    backwardFlow: backwardFlow,
                    phase: phase,
                    flowSignX: flowSignX,
                    flowSignY: flowSignY,
                    isNormalizedUV: isNormalizedUV,
                    ptsSeconds: hostTime,
                    on: layer
                )
            case .metalFlowWarped(let prevBuffer, let currBuffer, let forwardFlow, let backwardFlow, let phase, let isSceneCut):
                presentMetalFlowWarpedFrame(
                    prevBuffer: prevBuffer,
                    currBuffer: currBuffer,
                    forwardFlow: forwardFlow,
                    backwardFlow: backwardFlow,
                    phase: phase,
                    isSceneCut: isSceneCut,
                    ptsSeconds: hostTime,
                    on: layer
                )
            }
        }
        flushPublishedTelemetryIfNeeded()
    }

    @MainActor
    func toggleFFmpegPlayPause() {
        guard let session = ffmpegSession else { return }
        if isPaused {
            if let renderer = displayLayer?.sampleBufferRenderer,
               renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
                renderer.flush()
            }
            isPaused = false
            session.setPaused(false)
            session.setSpeed(Double(playbackSpeed))
        } else {
            isPaused = true
            session.setPaused(true)
            currentTime = session.currentPlaybackClockSeconds()
        }
        syncDisplayLinkState()
        flushPublishedTelemetryIfNeeded(force: true)
    }

    @MainActor
    func pauseFFmpeg() {
        guard let session = ffmpegSession else { return }
        isPaused = true
        session.setPaused(true)
        currentTime = session.currentPlaybackClockSeconds()
        syncDisplayLinkState()
        flushPublishedTelemetryIfNeeded(force: true)
    }

    @MainActor
    func setFFmpegSpeed(_ speed: Double) {
        playbackSpeed = Float(speed)
        ffmpegSession?.setSpeed(speed)
    }

    @MainActor
    func seekFFmpeg(to seconds: Double) {
        guard let session = ffmpegSession else { return }
        let clamped = duration > 0 ? max(0, min(seconds, duration)) : max(0, seconds)
        currentTime = clamped
        bufferedDurationSeconds = clamped
        updateLatestAudioTime(clamped)
        lastCurrentTimePublishTimestamp = CACurrentMediaTime()

        bufferLock.lock()
        remoteIsSeekPendingSnapshot = true
        didNotifyFFmpegFirstFrame = false
        bufferLock.unlock()

        remoteFlowWorker?.reset()
        clearBufferedFrames()
        remoteCadenceGuard.reset()
        lastRemoteSamplePTS = -1
        lastRemoteClockPTS = -1
        lastRemotePresentedHostTime = 0
        rawLatestAVDeltaMs = nil
        latestAVDeltaMs = nil
        didLogFirstRemoteFrame = false
        displayLayer?.sampleBufferRenderer.flush(removingDisplayedImage: false, completionHandler: nil)

        session.seek(to: clamped)

        bufferLock.lock()
        remoteIsSeekPendingSnapshot = false
        remoteActiveClockSnapshotPTS = clamped
        bufferLock.unlock()
        syncDisplayLinkState()
        appendLog("[ffmpeg][seek] 跳转至 \(String(format: "%.2f", clamped))s")
    }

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
        let limits = OpticalFlowResolutionPlanner.recommendedQueueLimits(targetFPS: interpolatedFPS)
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
        remoteFlowWorker = makeRemoteFlowWorker(
            targetFPS: targetFPS,
            sourceFPS: safeSrc,
            token: currentSessionToken()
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
            let limits = OpticalFlowResolutionPlanner.recommendedQueueLimits(targetFPS: interpolatedFPS)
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

    private func updateFFmpegQueueLagSnapshot(_ lag: Double) {
        let lead = RemoteOpticalFlowBudgetPlanner.recommendedDecodeLookaheadSeconds(pacerLagSeconds: lag)
        bufferLock.lock()
        remoteQueueLagSnapshotSeconds = lag
        remoteDecodeLeadSnapshotSeconds = lead
        bufferLock.unlock()
    }

    @MainActor
    func stopFFmpegSession() {
        ffmpegSession?.stop()
        ffmpegSession = nil
        isFFmpegStream = false
        bufferLock.lock()
        didNotifyFFmpegFirstFrame = false
        bufferLock.unlock()
    }
}
