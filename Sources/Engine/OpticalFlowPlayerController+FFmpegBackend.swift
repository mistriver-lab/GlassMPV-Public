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

        let session = FFmpegDemuxDecodeSession(
            url: playbackURL,
            headers: sessionHeaders,
            startAt: startAt,
            autoPlay: autoPlay,
            speed: Double(playbackSpeed)
        )
        session.setAudioEnhancementPreset(audioEnhancementPreset)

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
                token: token,
                seekGenerationValidator: { [weak session] gen in
                    session?.matchesActiveSeekGeneration(gen) ?? false
                },
                onFirstBatchEnqueued: { [weak session] gen, firstPTS in
                    session?.markVideoReadyForStart(generation: gen, firstVideoPTS: firstPTS)
                }
            )
        } else {
            bufferLock.lock()
            remoteInterpolationActiveFlag = false
            remoteIsSeekPendingSnapshot = false
            bufferLock.unlock()
            remoteFlowWorker = nil
        }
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
            let targetFPSForCap = max(Double(maxQueued) * 2.0, interpActive ? 48.0 : 24.0)
            let inferredTier: OpticalFlowTargetFPS = maxQueued >= 48 ? .fps120 : (maxQueued >= 28 ? .fps60 : .x2)
            let effectiveLagForCap = RemoteOpticalFlowBudgetPlanner.effectiveFFmpegPacerLagSeconds(
                pacerLagSeconds: lagSnapshot,
                targetFPS: inferredTier
            )
            let ffmpegQueueLead = max(leadSnapshot, inferredTier == .fps120 ? 0.16 : 0.08)
            let queueCap = RemoteOpticalFlowBudgetPlanner.recommendedRemoteANEQueueCap(
                targetFPS: targetFPSForCap,
                maxQueued: maxQueued,
                pacerLagSeconds: max(lagSnapshot, effectiveLagForCap + 0.04),
                decodeLeadSeconds: ffmpegQueueLead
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

        session.onBufferingStateChanged = { [weak self] isBuffering in
            Task { @MainActor [weak self] in
                guard let self, self.isTokenValid(token), self.ffmpegSession === session else { return }
                let wasBuffering = self.isRemoteBuffering
                self.isRemoteBuffering = isBuffering && !self.isPaused
                if isBuffering && !wasBuffering && !self.isPaused {
                    self.rawBufferStallCount += 1
                    self.networkBytesPerSecond = LocalHTTPStreamProxy.shared.currentDownloadBytesPerSecond()
                    self.appendLog("[ffmpeg][stall] 网络缓冲追赶中(#\(self.rawBufferStallCount))")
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
                    let displayRate = self.resolvedDisplayTargetRateForCurrentSpeed(baseTargetRate: self.interpolatedFPS)
                    let nextLimits = OpticalFlowResolutionPlanner.recommendedQueueLimits(targetFPS: displayRate)
                    self.updateQueueLimits(maxQueued: nextLimits.maxQueued, prebuffer: nextLimits.prebuffer)
                    self.remotePacerLagSeconds = RemoteOpticalFlowBudgetPlanner.recommendedPacerLagSeconds(
                        sourceFPS: safeFPS,
                        averageInterpolationMs: 0,
                        targetFPS: tier
                    )
                    self.updateFFmpegQueueLagSnapshot(self.remotePacerLagSeconds)
                    worker.updatePlaybackSpeed(Double(self.playbackSpeed))
                    if abs(safeFPS - 24.0) > 0.5 || tier != self.requestedTargetFPS {
                        session.resetVideoReadyGateForWorkerReconfigure()
                        worker.reconfigure(
                            targetFPS: tier,
                            sourceFPS: safeFPS,
                            spatial2x: self.enableSpatial2xUpscale,
                            enginePreference: self.interpolationEnginePreference
                        )
                    }
                }

                self.ffmpegSubtitleTrackHandler?(meta.subtitleTracks)
                self.isLoadingPipeline = false
                self.pipelineStatusText = ""
                self.isPipelineReadyToPlay = true
                self.syncDisplayLinkState()
                self.appendLog("[ffmpeg] 内核已就绪 (\(FFmpegDemuxDecodeSession.runtimeLibraryVersions())) -> \(meta.width)×\(meta.height) @ \(String(format: "%.2f", safeFPS))fps")
            }
        }

        session.onVideoFrame = { [weak self, weak session] pts, box, seekGeneration in
            guard let self, let session, self.isTokenValid(token) else { return }
            self.handleFFmpegDecodedVideoFrame(pts: pts, box: box, seekGeneration: seekGeneration, session: session, token: token)
        }

        session.onSubtitleLines = { [weak self, weak session] lines, startTime, expiresAt, subGen in
            Task { @MainActor [weak self, weak session] in
                guard let self, let session,
                      self.isTokenValid(token),
                      session.currentSubtitleGenerationSnapshot() == subGen else { return }
                self.ffmpegLiveSubtitleHandler?(lines, startTime, expiresAt)
            }
        }

        session.onSubtitleBitmap = { [weak self, weak session] bitmap, subGen in
            Task { @MainActor [weak self, weak session] in
                guard let self, let session,
                      self.isTokenValid(token),
                      session.currentSubtitleGenerationSnapshot() == subGen else { return }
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

        session.onVideoDecoderNeedsResync = { [weak self] targetPTS in
            Task { @MainActor [weak self] in
                guard let self, self.isTokenValid(token), self.ffmpegSession === session else { return }
                guard !self.pipState.isAppInBackground || self.isPictureInPictureActive else { return }
                self.seekFFmpeg(to: targetPTS)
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
        seekGeneration: UInt64,
        session: FFmpegDemuxDecodeSession,
        token: UUID
    ) {
        guard session.matchesActiveSeekGeneration(seekGeneration) else { return }
        var shouldSubmitToWorker = false
        var shouldMarkPassthroughReady = false
        var shouldNotifyMainFrame = false

        let decodedWidth = CVPixelBufferGetWidth(box.buffer)
        bufferLock.lock()
        guard session.matchesActiveSeekGeneration(seekGeneration) else {
            bufferLock.unlock()
            return
        }
        ffmpegVideoWidthSnapshot = decodedWidth
        let interpActive = remoteInterpolationActiveFlag && remoteFlowWorker != nil
        if interpActive {
            shouldSubmitToWorker = true
        } else {
            let cap = 16
            if remoteFrameQueue.count >= cap { remoteFrameQueue.removeFirst() }
            remoteFrameQueue.append((pts: pts, buffer: .pixelBuffer(box.buffer)))
            if pts > lastEnqueuedPTS { lastEnqueuedPTS = pts }
            shouldMarkPassthroughReady = true
        }
        shouldNotifyMainFrame = !didNotifyFFmpegFirstFrame
        if shouldNotifyMainFrame { didNotifyFFmpegFirstFrame = true }
        bufferLock.unlock()

        if shouldSubmitToWorker, let worker = remoteFlowWorker {
            worker.submitFrame(pts: pts, box: box, seekGeneration: seekGeneration)
        } else if shouldMarkPassthroughReady {
            session.markVideoReadyForStart(generation: seekGeneration, firstVideoPTS: pts)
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
        session.pollAVSyncGateTimeoutIfNeeded()
        let hostTime = CACurrentMediaTime()
        let clockPTS = session.currentPlaybackClockSeconds()
        updateLatestAudioTime(clockPTS)
        if hostTime - lastCurrentTimePublishTimestamp >= 0.15 {
            lastCurrentTimePublishTimestamp = hostTime
            currentTime = clockPTS
        }

        let isInterp = isInterpolationEnabled && remoteFlowWorker != nil
        let speedFactor = max(1.0, min(3.0, Double(playbackSpeed)))
        let effectiveLag = (isInterp
            ? RemoteOpticalFlowBudgetPlanner.effectiveFFmpegPacerLagSeconds(
                pacerLagSeconds: remotePacerLagSeconds,
                targetFPS: effectiveTargetFPS
            )
            : 0) * speedFactor
        let ffmpegDecodeLead = isInterp ? max(0.032, effectiveLag * 0.45) : 0
        let pacerNow = max(0, clockPTS - effectiveLag)

        var skippedStaleBurst = false
        bufferLock.lock()
        remoteQueueLagSnapshotSeconds = isInterp ? remotePacerLagSeconds : 0
        remoteDecodeLeadSnapshotSeconds = ffmpegDecodeLead
        remoteActiveClockSnapshotPTS = clockPTS
        remoteIsSeekPendingSnapshot = false
        if remoteFrameQueue.count > 2, pacerNow - remoteFrameQueue[0].pts > 0.40 * speedFactor {
            while remoteFrameQueue.count > 2, remoteFrameQueue[0].pts < pacerNow - 0.06 * speedFactor {
                remoteFrameQueue.removeFirst()
                skippedStaleBurst = true
            }
        }
        let gentleLag = OpticalFlowFramePacer.recommendedGentleCatchupLagSeconds(
            isInterpolationEnabled: isInterp,
            targetFPS: effectiveTargetFPS
        ).map { $0 * speedFactor }
        let paceResult = OpticalFlowFramePacer.dequeueNextFrame(
            from: &remoteFrameQueue,
            now: pacerNow,
            isInterpolationEnabled: isInterp,
            maxLateGraceSeconds: isInterp ? currentRemoteLateGraceSeconds() : (0.250 * speedFactor),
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
            AudioSessionHelper.activateMoviePlayback(context: "ffmpeg.togglePlay") { self.appendLog($0) }
            if let renderer = displayLayer?.sampleBufferRenderer,
               renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
                renderer.flush()
            }
            isPaused = false
            session.setPaused(false)
            session.setSpeed(Double(playbackSpeed))
            appendLog("[ffmpeg][play] 恢复播放 t=\(String(format: "%.2f", currentTime))s q=\(queuedCount()) phase=\(session.currentLifecyclePhase().rawValue)")
        } else {
            isPaused = true
            isRemoteBuffering = false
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
        isRemoteBuffering = false
        session.setPaused(true)
        currentTime = session.currentPlaybackClockSeconds()
        syncDisplayLinkState()
        flushPublishedTelemetryIfNeeded(force: true)
    }

    @MainActor
    func setFFmpegSpeed(_ speed: Double) {
        playbackSpeed = Float(speed)
        ffmpegSession?.setSpeed(speed)
        applySpeedChangeToPipeline(speed)
    }

    @MainActor
    func seekFFmpeg(to seconds: Double) {
        guard let session = ffmpegSession else { return }
        let clamped = duration > 0 ? max(0, min(seconds, duration)) : max(0, seconds)
        currentTime = clamped
        bufferedDurationSeconds = clamped
        isRemoteBuffering = false
        updateLatestAudioTime(clamped)
        lastCurrentTimePublishTimestamp = CACurrentMediaTime()

        let nextSeekGen = session.beginSeekFence(targetSeconds: clamped)

        bufferLock.lock()
        remoteIsSeekPendingSnapshot = false
        didNotifyFFmpegFirstFrame = false
        remoteActiveClockSnapshotPTS = clamped
        bufferLock.unlock()

        remoteFlowWorker?.reset(seekGeneration: nextSeekGen)
        clearBufferedFrames()
        remoteCadenceGuard.reset()
        lastRemoteSamplePTS = -1
        lastRemoteClockPTS = -1
        lastRemotePresentedHostTime = 0
        rawLatestAVDeltaMs = nil
        latestAVDeltaMs = nil
        didLogFirstRemoteFrame = false
        displayLayer?.sampleBufferRenderer.flush(removingDisplayedImage: false, completionHandler: nil)

        session.enqueueSeek(to: clamped, generation: nextSeekGen)
        syncDisplayLinkState()
        appendLog("[ffmpeg][seek] 跳转至 \(String(format: "%.2f", clamped))s (gen=#\(nextSeekGen))")
    }

    private func updateFFmpegQueueLagSnapshot(_ lag: Double) {
        let lead = RemoteOpticalFlowBudgetPlanner.recommendedDecodeLookaheadSeconds(pacerLagSeconds: lag)
        bufferLock.lock()
        remoteQueueLagSnapshotSeconds = lag
        remoteDecodeLeadSnapshotSeconds = lead
        bufferLock.unlock()
    }
}
