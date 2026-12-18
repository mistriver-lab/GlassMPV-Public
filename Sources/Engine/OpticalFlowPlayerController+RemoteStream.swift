import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import QuartzCore
import UIKit

extension OpticalFlowPlayerController {
    @MainActor
    func startRemoteStreamSession(
        url: URL,
        httpHeaders: [String: String],
        isHLS: Bool,
        targetFPS: OpticalFlowTargetFPS,
        startAt: Double,
        autoPlay: Bool,
        enableInterpolation: Bool,
        token: UUID
    ) {
        let playbackURL: URL
        let options: [String: Any]?
        didTriggerUnsupportedContainerFallback = false
        if !httpHeaders.isEmpty {
            let detectedHLS = isHLS
                || url.pathExtension.lowercased() == "m3u8"
                || url.absoluteString.lowercased().contains(".m3u8")
            playbackURL = LocalHTTPStreamProxy.shared.registerStream(
                url: url,
                headers: httpHeaders,
                isHLS: detectedHLS,
                onCookieUpdate: onRemoteCookieRefresh,
                onLog: { [weak self] message in
                    Task { @MainActor [weak self] in
                        guard let self, self.isTokenValid(token) else { return }
                        self.appendLog(message)
                    }
                },
                onUnsupportedContainer: { [weak self] containerLabel in
                    Task { @MainActor [weak self] in
                        guard let self,
                              self.isTokenValid(token),
                              !self.didTriggerUnsupportedContainerFallback else {
                            return
                        }
                        self.didTriggerUnsupportedContainerFallback = true
                        self.onRemoteVideoTrackUnplayable?("当前视频流实测为 \(containerLabel)，iOS 原生解码不支持")
                    }
                }
            )
            options = nil
            appendLog("[remote] 已启用 127.0.0.1 本地 HTTP 反向代理透传请求头 (isHLS=\(detectedHLS), host=\(url.host ?? "unknown"), ext=\(playbackURL.pathExtension))")
        } else {
            playbackURL = url
            options = nil
        }
        let asset = AVURLAsset(url: playbackURL, options: options)
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 35.0
        item.canUseNetworkResourcesForLiveStreamingWhilePaused = true
        let pixelAttrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: NSNumber(value: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange),
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        let videoOutput = AVPlayerItemVideoOutput(pixelBufferAttributes: pixelAttrs)
        item.add(videoOutput)
        self.remoteVideoOutput = videoOutput

        let player = AVPlayer(playerItem: item)
        player.automaticallyWaitsToMinimizeStalling = true
        player.rate = 0
        self.audioPlayer = player

        self.remoteTimeControlObserver?.invalidate()
        self.remoteTimeControlObserver = player.observe(\.timeControlStatus, options: [.old, .new]) { [weak self] observedPlayer, _ in
            let newStatus = observedPlayer.timeControlStatus
            let reason = observedPlayer.reasonForWaitingToPlay?.rawValue ?? "none"
            let nowSec = observedPlayer.currentTime().seconds
            let loadedRanges = observedPlayer.currentItem?.loadedTimeRanges.map(\.timeRangeValue) ?? []
            Task { @MainActor [weak self] in
                guard let self, self.isTokenValid(token) else { return }
                let waitingNow = (newStatus == .waitingToPlayAtSpecifiedRate
                    && !self.isPaused
                    && self.isPipelineReadyToPlay)
                if !waitingNow {
                    self.remoteBufferingDebounceHolder.task?.cancel()
                    self.remoteBufferingDebounceHolder.task = nil
                    if self.isRemoteBuffering {
                        self.isRemoteBuffering = false
                    }
                    return
                }
                guard self.remoteBufferingDebounceHolder.task == nil, !self.isRemoteBuffering else {
                    return
                }
                self.remoteBufferingDebounceHolder.task = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(350))
                    guard let self,
                          !Task.isCancelled,
                          self.isTokenValid(token),
                          !self.isPaused,
                          self.isPipelineReadyToPlay,
                          self.audioPlayer?.timeControlStatus == .waitingToPlayAtSpecifiedRate else {
                        return
                    }
                    self.remoteBufferingDebounceHolder.task = nil
                    self.isRemoteBuffering = true
                    self.networkBytesPerSecond = LocalHTTPStreamProxy.shared.currentDownloadBytesPerSecond()
                    self.rawBufferStallCount += 1
                    var aheadSec = 0.0
                    if nowSec.isFinite {
                        for range in loadedRanges {
                            let start = range.start.seconds
                            let end = start + range.duration.seconds
                            if start.isFinite && end.isFinite && nowSec >= start - 0.5 && nowSec <= end {
                                aheadSec = max(aheadSec, end - nowSec)
                            }
                        }
                    }
                    if self.rawBufferStallCount <= 8 {
                        let proxyDiag = LocalHTTPStreamProxy.shared.proxyDiagnosticSummary()
                        self.appendLog("[remote][stall] 缓冲等待(#\(self.rawBufferStallCount)): reason=\(reason), bufferedAhead=\(String(format: "%.1f", aheadSec))s | proxy=[\(proxyDiag)]")
                    }
                }
            }
        }

        if let prevEnd = endObserverHolder.observer {
            NotificationCenter.default.removeObserver(prevEnd)
            endObserverHolder.observer = nil
        }
        endObserverHolder.observer = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isTokenValid(token) else { return }
                if self.isLoopingEnabled {
                    self.seek(to: 0)
                } else {
                    self.pause()
                    self.onPlaybackFinished?()
                }
            }
        }

        self.remoteLoadedRangesObserver?.invalidate()
        self.remoteLoadedRangesObserver = item.observe(\.loadedTimeRanges, options: [.new]) { [weak self] observedItem, _ in
            Task { @MainActor [weak self] in
                guard let self, self.isTokenValid(token), self.audioPlayer?.currentItem === observedItem else { return }
                self.updateBufferedDurationFromAVPlayerItem(observedItem, currentSeconds: self.currentTime)
            }
        }

        let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
        self.timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            let seconds = time.seconds.isFinite ? time.seconds : 0
            Task { @MainActor [weak self] in
                guard let self, self.isTokenValid(token) else { return }
                self.currentTime = seconds
                let currentItem = self.audioPlayer?.currentItem
                let itemDur = currentItem?.duration.seconds ?? 0
                if itemDur.isFinite, itemDur > 0 {
                    self.duration = itemDur
                }
                self.updateBufferedDurationFromAVPlayerItem(currentItem, currentSeconds: seconds)
                self.networkBytesPerSecond = LocalHTTPStreamProxy.shared.currentDownloadBytesPerSecond()
            }
        }

        Task { @MainActor [weak self] in
            while let self, self.isTokenValid(token), self.isLoadingPipeline {
                self.networkBytesPerSecond = LocalHTTPStreamProxy.shared.currentDownloadBytesPerSecond()
                try? await Task.sleep(nanoseconds: 350_000_000)
            }
        }

        bufferLock.lock()
        remoteInterpolationActiveFlag = enableInterpolation
        bufferLock.unlock()
        if enableInterpolation {
            let queueLimits = OpticalFlowResolutionPlanner.recommendedQueueLimits(
                targetFPS: targetFPS.effectiveTargetFPS(sourceFPS: 24.0)
            )
            updateQueueLimits(maxQueued: queueLimits.maxQueued, prebuffer: queueLimits.prebuffer)
            remotePacerLagSeconds = RemoteOpticalFlowBudgetPlanner.recommendedPacerLagSeconds(
                sourceFPS: 24.0,
                averageInterpolationMs: 0,
                targetFPS: targetFPS
            )
            remoteDecodeLeadSeconds = 0
            remoteLookaheadHits = 0
            remoteLookaheadMisses = 0
            remoteConsecutiveLookaheadMissTicks = 0
            remoteDisplayTickCount = 0
            remoteDisplayTickAccumMs = 0
            lastLookaheadLogHost = 0
            bufferLock.lock()
            remoteQueueLagSnapshotSeconds = remotePacerLagSeconds
            bufferLock.unlock()
            self.remoteFlowWorker = makeRemoteFlowWorker(targetFPS: targetFPS, sourceFPS: 24.0, token: token)
        } else {
            self.remoteFlowWorker = nil
        }

        if startAt > 0.25 {
            remoteClockGuard.beginSeek(targetPTS: startAt)
            setRemoteSeekPendingSnapshots(isPending: true, resetClockAndLead: true)
        }
        self.remoteStatusObserver = item.observe(\.status, options: [.initial, .new]) { [weak self] observedItem, _ in
            let status = observedItem.status
            let errText = observedItem.error.map { Self.formatDetailedError($0) }
            let presSize = observedItem.presentationSize
            let itemDuration = observedItem.duration.seconds
            Task { @MainActor [weak self] in
                guard let self, self.isTokenValid(token) else { return }
                switch status {
                case .readyToPlay:
                    if itemDuration.isFinite && itemDuration > 0 {
                        self.duration = itemDuration
                    }
                    if presSize.width > 0 && presSize.height > 0 && self.videoWidth == 0 {
                        self.videoWidth = Int(presSize.width.rounded())
                        self.videoHeight = Int(presSize.height.rounded())
                    }
                    if let videoTrack = (try? await observedItem.asset.loadTracks(withMediaType: .video))?.first {
                        let nominal = (try? await videoTrack.load(.nominalFrameRate)) ?? 0
                        let natSize = (try? await videoTrack.load(.naturalSize)) ?? .zero
                        let fmts = (try? await videoTrack.load(.formatDescriptions)) ?? []
                        guard self.isTokenValid(token) else { return }
                        if self.videoWidth == 0 && natSize.width > 0 && natSize.height > 0 {
                            self.videoWidth = Int(abs(natSize.width).rounded())
                            self.videoHeight = Int(abs(natSize.height).rounded())
                        }
                        if nominal > 1 {
                            self.sourceFPS = Double(nominal)
                            self.interpolatedFPS = self.isInterpolationEnabled
                                ? self.effectiveTargetFPS.effectiveTargetFPS(sourceFPS: Double(nominal))
                                : Double(nominal)
                        } else if self.sourceFPS <= 0 {
                            self.sourceFPS = 24.0
                            self.interpolatedFPS = self.isInterpolationEnabled
                                ? self.effectiveTargetFPS.effectiveTargetFPS(sourceFPS: 24.0)
                                : 24.0
                        }
                        if let firstDesc = fmts.first {
                            let resolvedSize = (presSize.width > 0 && presSize.height > 0) ? presSize : natSize
                            let metrics = Self.extractTrackMetrics(from: firstDesc, naturalSize: resolvedSize)
                            self.setColorFallbackMetadata(from: firstDesc, trackMetrics: metrics)
                            self.videoCodec = metrics.codec
                            if metrics.bitDepth != "--" || self.bitDepthLabel == "--" {
                                self.bitDepthLabel = metrics.bitDepth
                            }
                            self.isHDRContent = metrics.isHDR
                            self.isDolbyVisionContent = metrics.isDolbyVision
                            self.rawHDRTransferName = metrics.transferName
                            self.isHDRActive = metrics.isHDR && self.isEDREnabled
                            self.hdrLabel = PlaybackHUDMetrics.formatHDRTag(
                                isHDRContent: metrics.isHDR,
                                transferName: metrics.transferName,
                                isHDRActive: self.isHDRActive,
                                isDolbyVision: metrics.isDolbyVision
                            )
                            self.appendLog("[remote] 轨道格式: \(HEVCFormatNormalizer.describeFormat(firstDesc)), pres=\(Int(presSize.width))×\(Int(presSize.height)), nat=\(Int(natSize.width))×\(Int(natSize.height))")
                        }
                    } else if self.sourceFPS <= 0 {
                        self.sourceFPS = 24.0
                        self.interpolatedFPS = self.isInterpolationEnabled
                            ? self.effectiveTargetFPS.effectiveTargetFPS(sourceFPS: 24.0)
                            : 24.0
                    }

                    if startAt > 0.25 {
                        let targetCM = CMTime(seconds: startAt, preferredTimescale: 600)
                        let remoteSeekTolerance = CMTime(seconds: 0.5, preferredTimescale: 600)
                        _ = await player.seek(to: targetCM, toleranceBefore: remoteSeekTolerance, toleranceAfter: remoteSeekTolerance)
                        guard self.isTokenValid(token) else { return }
                        if self.remoteClockGuard.isSeekPending {
                            self.remoteClockGuard.completeSeek()
                            self.setRemoteSeekPendingSnapshots(isPending: false, resetClockAndLead: true)
                        }
                    }
                    if let worker = self.remoteFlowWorker {
                        let srcRate = self.sourceFPS > 1 ? self.sourceFPS : 24.0
                        let tier = self.effectiveTargetFPS
                        let newLimits = OpticalFlowResolutionPlanner.recommendedQueueLimits(
                            targetFPS: tier.effectiveTargetFPS(sourceFPS: srcRate)
                        )
                        self.updateQueueLimits(maxQueued: newLimits.maxQueued, prebuffer: newLimits.prebuffer)
                        self.remotePacerLagSeconds = RemoteOpticalFlowBudgetPlanner.recommendedPacerLagSeconds(
                            sourceFPS: srcRate,
                            averageInterpolationMs: 0,
                            targetFPS: tier
                        )
                        worker.reconfigure(targetFPS: tier, sourceFPS: srcRate)
                    }
                    self.onRemoteAssetReady?(observedItem.asset, observedItem)
                    if let audibleGroup = try? await observedItem.asset.loadMediaSelectionGroup(for: .audible),
                       self.isTokenValid(token) {
                        self.activeAudibleGroup = audibleGroup
                        self.availableAudioTracks = audibleGroup.options.enumerated().map { idx, opt in
                            let title = opt.displayName.isEmpty ? "音轨 \(idx + 1)" : opt.displayName
                            let lang = opt.locale?.identifier ?? opt.extendedLanguageTag ?? "und"
                            return AudioTrackOption(id: idx, displayName: title, languageCode: lang)
                        }
                        let selected = observedItem.currentMediaSelection.selectedMediaOption(in: audibleGroup)
                        self.selectedAudioTrackIndex = selected.flatMap { audibleGroup.options.firstIndex(of: $0) }
                            ?? (audibleGroup.options.isEmpty ? nil : 0)
                    }
                    self.isLoadingPipeline = false
                    self.pipelineStatusText = ""
                    self.isPipelineReadyToPlay = true
                    self.syncDisplayLinkState()
                    if autoPlay {
                        self.startActiveClockIfNeeded()
                    }
                    self.appendLog("[remote] 云端视频流已就绪 (\(self.videoWidth)×\(self.videoHeight), srcFPS=\(String(format: "%.2f", self.sourceFPS)))")
                    self.scheduleRemoteVideoWatchdog(token: token)

                case .failed:
                    let detail = errText ?? "未知网络或解码错误"
                    self.appendLog("[remote][error] 流媒体加载失败: \(detail)")
                    if self.onRemoteStreamFailed?(detail) == true {
                        return
                    }
                    LocalHTTPStreamProxy.shared.cancelActiveChunkCaches()
                    if let out = self.remoteVideoOutput {
                        self.audioPlayer?.currentItem?.remove(out)
                    }
                    self.audioPlayer?.pause()
                    self.audioPlayer?.replaceCurrentItem(with: nil)
                    self.isLoadingPipeline = false
                    self.pipelineStatusText = ""
                    self.isPaused = true
                    self.syncDisplayLinkState()
                    self.errorMessage = "云端流媒体打开失败（\(detail)）。如使用夸克原画直链，可尝试切回「夸克 4K / 1080P」或刷新直链重试。"

                case .unknown:
                    break
                @unknown default:
                    break
                }
            }
        }
    }

    @MainActor
    func makeRemoteFlowWorker(
        targetFPS: OpticalFlowTargetFPS, sourceFPS: Double, token: UUID,
        seekGenerationValidator: (@Sendable (UInt64) -> Bool)? = nil, onFirstBatchEnqueued: (@Sendable (UInt64, Double) -> Void)? = nil
    ) -> RemoteStreamOpticalFlowWorker {
        let nativeSize = displayContainer?.window?.windowScene?.screen.nativeBounds.size
            ?? UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .first?.screen.nativeBounds.size
            ?? CGSize(width: 2304, height: 1296)
        let screenLong = max(Int(nativeSize.width.rounded()), Int(nativeSize.height.rounded()))
        let screenShort = min(Int(nativeSize.width.rounded()), Int(nativeSize.height.rounded()))
        return RemoteStreamOpticalFlowWorker(
            targetFPS: targetFPS,
            sourceFPS: sourceFPS,
            playbackSpeed: Double(playbackSpeed),
            spatial2x: enableSpatial2xUpscale,
            preferQualityEnhancementCoop: videoEnhancementPreset == .animeLineArt,
            useArchivedLowResHighFPS: !labHighFPSLowResFallbackEnabled,
            enginePreference: interpolationEnginePreference,
            screenMaxLongSide: screenLong > 0 ? screenLong : 2304,
            screenMaxShortSide: screenShort > 0 ? screenShort : 1296,
            onTargetDowngrade: { [weak self] lowerTier, reason in
                Task { @MainActor [weak self] in
                    guard let self, self.isTokenValid(token) else { return }
                    self.handleRemoteTargetDowngrade(lowerTier: lowerTier, reason: reason)
                }
            },
            onSpatial2xChange: { [weak self] active in
                Task { @MainActor [weak self] in
                    guard let self, self.isTokenValid(token) else { return }
                    if self.enableSpatial2xUpscale != active { self.enableSpatial2xUpscale = active }
                    if !active { self.pipState.onSpatial2xHardwareRejected?("当前机型硬件不支持 ANE 时空联合 2× 超分") }
                }
            },
            onAnomaly: { [weak self] event in
                Task { @MainActor [weak self] in
                    guard let self, self.isTokenValid(token) else { return }
                    switch event.fallbackReason {
                    case .sceneCut:
                        self.rawSceneCutCount += 1
                    case .flashStrobe:
                        self.rawSceneCutCount += 1
                        self.rawFlashBypassCount += 1
                    case .flowCollapse:
                        self.rawSceneCutCount += 1
                        self.rawFlowCollapseCount += 1
                    case .none:
                        break
                    }
                    if event.outlierRatio > self.rawPeakOutlierRatio {
                        self.rawPeakOutlierRatio = event.outlierRatio
                    }
                    if event.fbInconsistentRatio > self.rawPeakFBInconsistentRatio {
                        self.rawPeakFBInconsistentRatio = event.fbInconsistentRatio
                    }
                    if event.fallbackReason != .none || event.nonFiniteCount > 0 || event.outlierRatio > 0.20 {
                        self.rawFlowAnomalyCount += 1
                        let count = self.rawFlowAnomalyCount
                        if count <= 20 || count % 10 == 0 {
                            self.appendLog(
                                String(
                                    format: "[remote][flow-anom] (#%d) reason=%@ rawSAD=%.3f warpSAD=%.3f dLuma=%.3f flash=%.1f%% fbBad=%.1f%% outlier=%.1f%% nonFinite=%d maxMag=%.3f",
                                    count,
                                    event.fallbackReason.rawValue,
                                    event.rawSAD,
                                    event.warpedSAD,
                                    event.meanLumaDelta,
                                    event.signedFlashRatio * 100.0,
                                    event.fbInconsistentRatio * 100.0,
                                    event.outlierRatio * 100.0,
                                    event.nonFiniteCount,
                                    event.maxFlowMagnitude
                                )
                            )
                        }
                    }
                }
            },
            onInputDrop: { [weak self] droppedCount in
                Task { @MainActor [weak self] in
                    guard let self, self.isTokenValid(token) else { return }
                    self.rawDropInputOverflowCount += Int64(droppedCount)
                }
            },
            onLog: { [weak self] message in
                Task { @MainActor [weak self] in
                    guard let self, self.isTokenValid(token) else { return }
                    self.appendLog(message)
                }
            }
        ) { [weak self] frames, delta, avgMs, label in
            self?.enqueueRemoteInterpolatedFrames(frames, interpolatedDelta: delta, avgMs: avgMs, backendLabel: label, token: token, seekGenerationValidator: seekGenerationValidator, onFirstBatchEnqueued: onFirstBatchEnqueued)
        }
    }

    func enqueueRemoteInterpolatedFrames(
        _ frames: [RemoteOpticalFlowOutputFrame], interpolatedDelta: Int, avgMs: Double, backendLabel: String, token: UUID,
        seekGenerationValidator: (@Sendable (UInt64) -> Bool)? = nil, onFirstBatchEnqueued: (@Sendable (UInt64, Double) -> Void)? = nil
    ) {
        guard isTokenValid(token) else { return }
        let hasFlowWarped = frames.contains {
            switch $0.payload {
            case .flowWarped, .metalFlowWarped:
                return true
            case .pixelBuffer, .detailAssistedPixelBuffer:
                return false
            }
        }
        let hasMetalFlowWarped = frames.contains {
            if case .metalFlowWarped = $0.payload { return true }
            return false
        }
        let batchSeekGen = frames.first?.seekGeneration ?? 0
        bufferLock.lock()
        guard remoteInterpolationActiveFlag, !remoteIsSeekPendingSnapshot else {
            bufferLock.unlock()
            return
        }
        if let validator = seekGenerationValidator {
            guard validator(batchSeekGen) else {
                bufferLock.unlock()
                return
            }
        } else if remoteActiveClockSnapshotPTS >= 0,
                  let first = frames.first,
                  abs(first.pts - remoteActiveClockSnapshotPTS) > 8.0 {
            bufferLock.unlock()
            return
        }
        let targetFPSForCap = Double(maxQueuedFrames) * 2.0
        let queueCap = hasFlowWarped
            ? RemoteOpticalFlowBudgetPlanner.recommendedFlowQueueCap(
                targetFPS: targetFPSForCap,
                maxQueued: maxQueuedFrames
            )
            : RemoteOpticalFlowBudgetPlanner.recommendedRemoteANEQueueCap(
                targetFPS: targetFPSForCap,
                maxQueued: maxQueuedFrames,
                pacerLagSeconds: remoteQueueLagSnapshotSeconds,
                decodeLeadSeconds: remoteDecodeLeadSnapshotSeconds
            )
        let effectiveLagSnapshot = RemoteOpticalFlowBudgetPlanner.effectivePacerLagSeconds(
            pacerLagSeconds: remoteQueueLagSnapshotSeconds,
            decodeLeadSeconds: remoteDecodeLeadSnapshotSeconds
        )
        let pacerNowSnapshot: Double? = remoteActiveClockSnapshotPTS >= 0
            ? max(0, remoteActiveClockSnapshotPTS - effectiveLagSnapshot)
            : nil
        let batchSize = max(1, Int(ceil(max(24.0, min(120.0, targetFPSForCap)) / 24.0)))
        let hardBurstCap = queueCap + max(6, batchSize * 2)
        let incoming = frames.map { (pts: $0.pts, buffer: $0.payload) }
        let enqueueResult = OpticalFlowFramePacer.enqueueWithHeadPreservation(
            incoming,
            into: &remoteFrameQueue,
            softCap: queueCap,
            hardBurstCap: hardBurstCap,
            pacerNow: pacerNowSnapshot
        )
        if let maxEnqueued = enqueueResult.maxEnqueuedPTS, maxEnqueued > lastEnqueuedPTS {
            lastEnqueuedPTS = maxEnqueued
        }
        let headPTSForSync = remoteFrameQueue.first?.pts ?? frames.first?.pts
        let isVideoReadyBatch = (interpolatedDelta > 0) || (backendLabel != "远程·ANE准备中")
        bufferLock.unlock()
        if isVideoReadyBatch, let headPTSForSync {
            onFirstBatchEnqueued?(batchSeekGen, headPTSForSync)
        }
        let droppedFromQueue = enqueueResult.overflowDropped

        Task { @MainActor [weak self] in
            guard let self, self.isTokenValid(token), self.isInterpolationEnabled else { return }
            if droppedFromQueue > 0 {
                self.rawDropQueueOverflowCount += Int64(droppedFromQueue)
                self.rawDroppedFrames += Int64(droppedFromQueue)
            }
            if interpolatedDelta > 0 {
                self.rawInterpolatedFrameCount += interpolatedDelta
                self.rawAverageInterpolationMs = avgMs
                if avgMs > 0 {
                    let safeSrc = self.sourceFPS > 1.0 ? self.sourceFPS : 24.0
                    let targetLag = hasMetalFlowWarped
                        ? RemoteOpticalFlowBudgetPlanner.recommendedMetalFlowPacerLagSeconds(
                            sourceFPS: safeSrc,
                            averageFlowMs: avgMs
                        )
                        : RemoteOpticalFlowBudgetPlanner.recommendedPacerLagSeconds(
                            sourceFPS: safeSrc,
                            averageInterpolationMs: avgMs,
                            targetFPS: self.effectiveTargetFPS
                        )
                    let clampedLag = (hasFlowWarped && !hasMetalFlowWarped) ? min(targetLag, 0.110) : targetLag
                    self.remotePacerLagSeconds = self.remotePacerLagSeconds * 0.8 + clampedLag * 0.2
                }
                self.flushPublishedTelemetryIfNeeded()
            }
            if !backendLabel.isEmpty && self.activeBackendLabel != backendLabel {
                self.activeBackendLabel = backendLabel
            }
        }
    }

    @MainActor
    func scheduleRemoteVideoWatchdog(token: UUID) {
        remoteWatchdogHolder.task?.cancel()
        remoteWatchdogHolder.task = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3.5))
            guard let self,
                  !Task.isCancelled,
                  self.isTokenValid(token),
                  !self.isPaused,
                  self.isPipelineReadyToPlay,
                  self.rawPresentedFrameCount == 0 else {
                return
            }
            self.appendLog("[remote][warn] 云端流已起播音频但 3.5s 内未收到视频解码帧，触发自动切流/提示兜底")
            self.onRemoteVideoTrackUnplayable?("音频已起播但视频轨未输出画面（可能为非原生封装或编码不兼容）")
        }
    }

    @MainActor
    func handleRemoteDisplayTick(on layer: AVSampleBufferDisplayLayer) {
        guard !isPaused, let output = remoteVideoOutput, let player = audioPlayer else { return }
        let hostTime = CACurrentMediaTime()
        defer {
            remoteDisplayTickCount += 1
            remoteDisplayTickAccumMs += max(0, (CACurrentMediaTime() - hostTime) * 1000.0)
        }
        let hostItemTime = output.itemTime(forHostTime: hostTime)
        let currentItemTime = player.currentTime()
        let queryTime = hostItemTime.isValid ? hostItemTime : currentItemTime
        let wantsLookahead = RemoteOpticalFlowBudgetPlanner.isDecodeLookaheadEnabled
            && isInterpolationEnabled
            && remoteFlowWorker != nil
            && !remoteClockGuard.isSeekPending
        let lookaheadLead = currentLookaheadLeadSeconds(wantsLookahead: wantsLookahead)
        let safeSrcForCap = sourceFPS > 1.0 ? sourceFPS : 24.0
        let batchEstimate = currentEstimatedOutputBatchSize(sourceFPS: safeSrcForCap)
        bufferLock.lock()
        let preTickQueuedCount = remoteFrameQueue.count
        let preTickMaxQueued = maxQueuedFrames
        let preTickLagSnapshot = remoteQueueLagSnapshotSeconds
        let preTickLeadSnapshot = remoteDecodeLeadSnapshotSeconds
        bufferLock.unlock()
        let pullQueueCap = RemoteOpticalFlowBudgetPlanner.recommendedRemoteANEQueueCap(
            targetFPS: Double(preTickMaxQueued) * 2.0,
            maxQueued: preTickMaxQueued,
            pacerLagSeconds: preTickLagSnapshot,
            decodeLeadSeconds: preTickLeadSnapshot
        )
        let throttlePull = wantsLookahead && RemoteOpticalFlowBudgetPlanner.shouldThrottleLookaheadPull(
            queuedFrames: preTickQueuedCount,
            queueCap: pullQueueCap,
            batchSize: batchEstimate
        )
        var pulledBuffer: CVPixelBuffer?
        var samplePTS = currentItemTime.seconds
        if !throttlePull {
            if wantsLookahead, lookaheadLead > 0.001, queryTime.isValid {
                let lookaheadTime = CMTimeAdd(queryTime, CMTime(seconds: lookaheadLead, preferredTimescale: 90_000))
                if lookaheadTime.isValid && output.hasNewPixelBuffer(forItemTime: lookaheadTime) {
                    var displayItemTime = CMTime.invalid
                    if let pb = output.copyPixelBuffer(forItemTime: lookaheadTime, itemTimeForDisplay: &displayItemTime) {
                        pulledBuffer = pb
                        remoteLookaheadHits += 1
                        remoteConsecutiveLookaheadMissTicks = 0
                        let resolved = displayItemTime.isValid ? displayItemTime.seconds : lookaheadTime.seconds
                        if resolved.isFinite {
                            samplePTS = resolved
                        }
                    } else {
                        remoteConsecutiveLookaheadMissTicks += 1
                    }
                } else {
                    remoteConsecutiveLookaheadMissTicks += 1
                    let shouldFallback = RemoteOpticalFlowBudgetPlanner.shouldFallbackFromLookaheadToCurrentTime(
                        presentedCount: rawPresentedFrameCount, lookaheadHits: remoteLookaheadHits,
                        didLogFirstFrameAfterReset: didLogFirstRemoteFrame, consecutiveLookaheadMissTicks: remoteConsecutiveLookaheadMissTicks
                    )
                    if shouldFallback, queryTime.isValid, output.hasNewPixelBuffer(forItemTime: queryTime) {
                        var displayItemTime = CMTime.invalid
                        if let pb = output.copyPixelBuffer(forItemTime: queryTime, itemTimeForDisplay: &displayItemTime) {
                            pulledBuffer = pb
                            remoteLookaheadMisses += 1
                            let resolved = displayItemTime.isValid ? displayItemTime.seconds : queryTime.seconds
                            if resolved.isFinite {
                                samplePTS = resolved
                            }
                        }
                    }
                }
            } else if queryTime.isValid && output.hasNewPixelBuffer(forItemTime: queryTime) {
                var displayItemTime = CMTime.invalid
                if let pb = output.copyPixelBuffer(forItemTime: queryTime, itemTimeForDisplay: &displayItemTime) {
                    pulledBuffer = pb
                    let resolved = displayItemTime.isValid ? displayItemTime.seconds : queryTime.seconds
                    if resolved.isFinite {
                        samplePTS = resolved
                    }
                }
            }
        }
        if let pb = pulledBuffer {
            backfillHDRColorAttachmentsIfNeeded(on: pb)
            lastRemoteRawSourceBuffer = pb
            if videoWidth == 0 || videoHeight == 0 {
                videoWidth = CVPixelBufferGetWidth(pb)
                videoHeight = CVPixelBufferGetHeight(pb)
            }
            if !didLogFirstRemoteFrame {
                didLogFirstRemoteFrame = true
                remoteWatchdogHolder.task?.cancel()
                let w = CVPixelBufferGetWidth(pb)
                let h = CVPixelBufferGetHeight(pb)
                let fmt = Self.fourCCString(CVPixelBufferGetPixelFormatType(pb))
                appendLog("[remote] 首帧视频解码缓冲就绪: \(w)×\(h), fmt=\(fmt)")
            }
            inspectDecodedBufferColorOnceIfNeeded(pb, token: sessionToken)
        }

        guard samplePTS.isFinite else { return }

        if !isInterpolationEnabled || remoteFlowWorker == nil {
            if remoteClockGuard.isSeekPending {
                if remoteClockGuard.seekTargetPTS >= 0,
                   abs(samplePTS - remoteClockGuard.seekTargetPTS) <= 2.5 {
                    remoteClockGuard.completeSeek()
                } else {
                    return
                }
            }
            if let pb = pulledBuffer,
               (samplePTS < lastRemoteSamplePTS - 0.50 || abs(samplePTS - lastRemoteSamplePTS) > 0.002) {
                lastRemoteSamplePTS = samplePTS
                lastRemotePresentedHostTime = hostTime
                presentFrame(pb, ptsSeconds: samplePTS, on: layer)
            }
            return
        }

        let mediaClock = (hostItemTime.isValid && hostItemTime.seconds.isFinite) ? hostItemTime.seconds : currentItemTime.seconds
        let isActivelyPlaying = (player.timeControlStatus == .playing)
        let tickDecision = remoteClockGuard.evaluateTick(
            mediaClock: mediaClock,
            pulledSamplePTS: pulledBuffer != nil ? samplePTS : nil,
            isActivelyPlaying: isActivelyPlaying
        )

        let activeClockPTS: Double
        var didSubmitSample = false
        switch tickDecision {
        case .ignorePendingSeek:
            return
        case .resetPipelineAndContinue(let resolvedClockPTS, let shouldSubmitSample):
            clearBufferedFrames()
            remoteCadenceGuard.reset()
            remoteFlowWorker?.reset()
            lastRemotePresentedHostTime = 0
            lastRemoteClockPTS = resolvedClockPTS
            remoteDecodeLeadSeconds = 0
            rawLatestAVDeltaMs = nil
            latestAVDeltaMs = nil
            remoteConsecutiveLookaheadMissTicks = 0
            lastRemoteSamplePTS = (shouldSubmitSample && pulledBuffer != nil) ? samplePTS : -1
            appendLog("[remote][seek] 检测到播放时钟跳变，已重置光流管线 (clock=\(String(format: "%.2f", resolvedClockPTS))s)")
            if shouldSubmitSample, let pb = pulledBuffer, let worker = remoteFlowWorker {
                didSubmitSample = true
                worker.submitFrame(pts: samplePTS, box: RemoteSendablePixelBuffer(buffer: pb))
            }
            activeClockPTS = resolvedClockPTS
        case .normal(let resolvedClockPTS, let shouldSubmitSample):
            lastRemoteClockPTS = resolvedClockPTS
            if shouldSubmitSample, let pb = pulledBuffer, let worker = remoteFlowWorker {
                lastRemoteSamplePTS = samplePTS
                didSubmitSample = true
                worker.submitFrame(pts: samplePTS, box: RemoteSendablePixelBuffer(buffer: pb))
            }
            activeClockPTS = resolvedClockPTS
        }
        if didSubmitSample && wantsLookahead && mediaClock.isFinite {
            let maxLeadCap = 0.25 * max(1.0, min(3.0, Double(playbackSpeed)))
            let achieved = max(0, min(maxLeadCap, samplePTS - mediaClock))
            remoteDecodeLeadSeconds = remoteDecodeLeadSeconds <= 0
                ? achieved
                : (remoteDecodeLeadSeconds * 0.85 + achieved * 0.15)
        }
        let effectiveLag = RemoteOpticalFlowBudgetPlanner.effectivePacerLagSeconds(
            pacerLagSeconds: remotePacerLagSeconds,
            decodeLeadSeconds: wantsLookahead ? remoteDecodeLeadSeconds : 0
        )
        let pacerNow = max(0, activeClockPTS - effectiveLag)

        var skippedStaleBurst = false
        bufferLock.lock()
        remoteQueueLagSnapshotSeconds = remotePacerLagSeconds
        remoteDecodeLeadSnapshotSeconds = wantsLookahead ? remoteDecodeLeadSeconds : 0
        remoteActiveClockSnapshotPTS = activeClockPTS
        remoteIsSeekPendingSnapshot = remoteClockGuard.isSeekPending
        if remoteFrameQueue.count > 2, pacerNow - remoteFrameQueue[0].pts > 0.40 {
            while remoteFrameQueue.count > 2, remoteFrameQueue[0].pts < pacerNow - 0.06 {
                remoteFrameQueue.removeFirst()
                skippedStaleBurst = true
            }
        }
        let lateGraceSeconds = currentRemoteLateGraceSeconds()
        let gentleCatchupLag = OpticalFlowFramePacer.recommendedGentleCatchupLagSeconds(isInterpolationEnabled: true, targetFPS: effectiveTargetFPS)
        let paceResult = OpticalFlowFramePacer.dequeueNextFrame(
            from: &remoteFrameQueue,
            now: pacerNow,
            isInterpolationEnabled: true,
            maxLateGraceSeconds: lateGraceSeconds,
            gentleCatchupLagSeconds: gentleCatchupLag
        )
        let isQueueEmptyAfterPop = remoteFrameQueue.isEmpty
        bufferLock.unlock()

        if wantsLookahead {
            if lastLookaheadLogHost <= 0 {
                lastLookaheadLogHost = hostTime
            } else if hostTime - lastLookaheadLogHost >= 15.0 {
                let elapsed = max(0.001, hostTime - lastLookaheadLogHost)
                let tickHz = Double(remoteDisplayTickCount) / elapsed
                let avgTickMs = remoteDisplayTickCount > 0 ? (remoteDisplayTickAccumMs / Double(remoteDisplayTickCount)) : 0
                appendLog(String(
                    format: "[remote][sync] lookahead hit=%d miss=%d lead=%.0fms lag=%.0fms effLag=%.0fms tickHz=%.1f tickMs=%.2f",
                    remoteLookaheadHits, remoteLookaheadMisses,
                    remoteDecodeLeadSeconds * 1000.0, remotePacerLagSeconds * 1000.0,
                    effectiveLag * 1000.0, tickHz, avgTickMs
                ))
                remoteLookaheadHits = 0
                remoteLookaheadMisses = 0
                remoteDisplayTickCount = 0
                remoteDisplayTickAccumMs = 0
                lastLookaheadLogHost = hostTime
            }
        }

        if skippedStaleBurst || paceResult.droppedCount > 0 {
            if paceResult.droppedCount > 0 {
                rawDroppedFrames += Int64(paceResult.droppedCount)
                rawDropLateCount += Int64(paceResult.droppedCount)
            }
        }
        if let payload = paceResult.frame,
           let mediaPTS = paceResult.presentedPTS,
           remoteCadenceGuard.shouldAcceptQueueFrame(mediaPTS: mediaPTS) {
            rawLatestAVDeltaMs = (mediaPTS - activeClockPTS) * 1000.0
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
        } else if let pb = pulledBuffer,
                  remoteCadenceGuard.shouldAcceptDirectFallback(
                      samplePTS: samplePTS,
                      hostTime: hostTime,
                      queueIsEmpty: isQueueEmptyAfterPop,
                      interpolatedCount: rawInterpolatedFrameCount,
                      lastPresentedHostTime: lastRemotePresentedHostTime
                  ) {
            lastRemotePresentedHostTime = hostTime
            presentFrame(pb, ptsSeconds: hostTime, on: layer)
        } else if paceResult.droppedCount > 0 {
            flushPublishedTelemetryIfNeeded()
        }
    }

    @MainActor
    var canHotToggleInterpolation: Bool {
        guard currentURL != nil, isPipelineReadyToPlay, errorMessage == nil else { return false }
        if isFFmpegStream { return ffmpegSession != nil }
        return isRemoteStream && audioPlayer != nil && remoteVideoOutput != nil
    }

    @MainActor
    func setRemoteInterpolationEnabled(_ enabled: Bool, targetFPS: OpticalFlowTargetFPS, spatial2x: Bool = false) {
        if isFFmpegStream { setFFmpegInterpolationEnabled(enabled, targetFPS: targetFPS, spatial2x: spatial2x); return }
        let safeSrc = sourceFPS > 1.0 ? sourceFPS : 24.0
        if !enabled {
            bufferLock.lock()
            remoteInterpolationActiveFlag = false
            remoteDecodeLeadSnapshotSeconds = 0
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
            remoteClockGuard.reset()
            lastRemoteSamplePTS = -1
            lastRemoteClockPTS = -1
            remoteDecodeLeadSeconds = 0
            rawLatestAVDeltaMs = nil
            latestAVDeltaMs = nil
            lastRemotePresentedHostTime = 0
            interpolatedFPS = safeSrc
            rawActualOutputFPS = safeSrc
            actualOutputFPS = safeSrc
            activeBackendLabel = "远程硬解直通"
            if videoEnhancementPreset == .off {
                displayContainer?.setMetalOverlayActive(false)
                metalEnhancerStorage?.releaseScalerResources()
            }
            if isPaused, let layer = displayLayer {
                let currentOutputFrame: CVPixelBuffer? = {
                    guard let out = remoteVideoOutput, let t = audioPlayer?.currentTime(), t.isValid else {
                        return nil
                    }
                    let pb = out.copyPixelBuffer(forItemTime: t, itemTimeForDisplay: nil)
                    if let pb {
                        backfillHDRColorAttachmentsIfNeeded(on: pb)
                        lastRemoteRawSourceBuffer = pb
                    }
                    return pb
                }()
                if let refreshFrame = lastRemoteRawSourceBuffer ?? currentOutputFrame ?? lastRawPresentedBuffer {
                    presentFrame(refreshFrame, ptsSeconds: max(0, currentTime), on: layer, isRefresh: true)
                }
            }
            syncDisplayLinkState()
            flushPublishedTelemetryIfNeeded(force: true)
            appendLog("[remote][switch] 云端流在线热关闭补帧，已释放光流会话并切回原画直通")
            return
        }

        isInterpolationEnabled = true
        bufferLock.lock()
        remoteInterpolationActiveFlag = true
        remoteDecodeLeadSnapshotSeconds = 0
        remoteActiveClockSnapshotPTS = -1
        remoteIsSeekPendingSnapshot = false
        bufferLock.unlock()
        requestedTargetFPS = targetFPS
        effectiveTargetFPS = targetFPS
        let is4K = SuperResolutionPolicy.isAlready4K(width: videoWidth, height: videoHeight)
        enableSpatial2xUpscale = spatial2x && targetFPS.allowsSpatial2x && !is4K
        let resolvedFPS = targetFPS.effectiveTargetFPS(sourceFPS: safeSrc)
        interpolatedFPS = resolvedFPS
        let newLimits = OpticalFlowResolutionPlanner.recommendedQueueLimits(targetFPS: resolvedDisplayTargetRateForCurrentSpeed(baseTargetRate: resolvedFPS))
        updateQueueLimits(maxQueued: newLimits.maxQueued, prebuffer: newLimits.prebuffer)
        remotePacerLagSeconds = RemoteOpticalFlowBudgetPlanner.recommendedPacerLagSeconds(
            sourceFPS: safeSrc,
            averageInterpolationMs: 0,
            targetFPS: targetFPS
        )
        remoteDecodeLeadSeconds = 0
        rawLatestAVDeltaMs = nil
        latestAVDeltaMs = nil
        remoteConsecutiveLookaheadMissTicks = 0
        remoteDisplayTickCount = 0
        remoteDisplayTickAccumMs = 0
        clearBufferedFrames()
        lastRemoteSamplePTS = -1
        lastRemoteClockPTS = -1
        lastRemotePresentedHostTime = 0
        remoteCadenceGuard.reset()
        remoteClockGuard.reset()
        remoteSeekGeneration &+= 1
        remoteFlowWorker = makeRemoteFlowWorker(
            targetFPS: targetFPS,
            sourceFPS: safeSrc,
            token: currentSessionToken()
        )
        activeBackendLabel = "远程·ANE准备中"
        if isPaused, let layer = displayLayer, let refreshFrame = lastRemoteRawSourceBuffer ?? lastRawPresentedBuffer {
            presentFrame(refreshFrame, ptsSeconds: max(0, currentTime), on: layer, isRefresh: true)
        }
        syncDisplayLinkState()
        flushPublishedTelemetryIfNeeded(force: true)
        appendLog("[remote][switch] 云端流在线热开启补帧: \(targetFPS.shortBadge)")
    }

    @MainActor
    func updateTargetConfiguration(targetFPS: OpticalFlowTargetFPS, spatial2x: Bool) {
        if isFFmpegStream { updateFFmpegTargetConfiguration(targetFPS: targetFPS, spatial2x: spatial2x); return }
        requestedTargetFPS = targetFPS
        effectiveTargetFPS = targetFPS
        let is4K = SuperResolutionPolicy.isAlready4K(width: videoWidth, height: videoHeight)
        let allowedSpatial = isInterpolationEnabled && spatial2x && targetFPS.allowsSpatial2x && !is4K
        enableSpatial2xUpscale = allowedSpatial
        let safeSrc = sourceFPS > 1.0 ? sourceFPS : 24.0
        interpolatedFPS = isInterpolationEnabled
            ? targetFPS.effectiveTargetFPS(sourceFPS: safeSrc)
            : safeSrc
        syncDisplayLinkState()

        if isRemoteStream {
            if isInterpolationEnabled {
                let resolvedTargetFPS = targetFPS.effectiveTargetFPS(sourceFPS: safeSrc)
                let newLimits = OpticalFlowResolutionPlanner.recommendedQueueLimits(targetFPS: resolvedDisplayTargetRateForCurrentSpeed(baseTargetRate: resolvedTargetFPS))
                updateQueueLimits(maxQueued: newLimits.maxQueued, prebuffer: newLimits.prebuffer)
                remotePacerLagSeconds = RemoteOpticalFlowBudgetPlanner.recommendedPacerLagSeconds(
                    sourceFPS: safeSrc,
                    averageInterpolationMs: 0,
                    targetFPS: targetFPS
                )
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
            appendLog("[remote][switch] 云端流在线切换目标档位: \(targetFPS.shortBadge) (内核=\(interpolationEnginePreference.shortBadge), spatial2x=\(allowedSpatial))")
            return
        }

#if !targetEnvironment(simulator)
        if isInterpolationEnabled,
           currentURL != nil,
           !isPaused,
           !isLoadingPipeline,
           errorMessage == nil,
           !readIsReaderEOF() {
            let resolvedTargetFPS = targetFPS.effectiveTargetFPS(sourceFPS: safeSrc)
            let newLimits = OpticalFlowResolutionPlanner.recommendedQueueLimits(targetFPS: resolvedTargetFPS)
            if newLimits.maxQueued > readMaxQueuedFrames() {
                updateQueueLimits(maxQueued: newLimits.maxQueued, prebuffer: newLimits.prebuffer)
            }
            enqueuePendingUserSwitch(target: targetFPS, spatial2x: allowedSpatial)
            appendLog("[ane][switch] 请求在线切换目标档位: \(targetFPS.shortBadge) (spatial2x=\(allowedSpatial))")
            return
        }
#endif

        if let url = currentURL {
            load(
                url: url,
                spatial2x: spatial2x,
                targetFPS: targetFPS,
                startAt: currentTime,
                autoPlay: !isPaused,
                enableInterpolation: isInterpolationEnabled
            )
        }
    }

    @MainActor
    func setInterpolationEnginePreference(_ preference: InterpolationEnginePreference) {
        let changed = (interpolationEnginePreference != preference)
        interpolationEnginePreference = preference
        guard changed, isRemoteStream, isInterpolationEnabled, remoteFlowWorker != nil else {
            return
        }
        let safeSrc = sourceFPS > 1.0 ? sourceFPS : 24.0
        clearBufferedFrames()
        lastRemoteSamplePTS = -1
        lastRemoteClockPTS = -1
        lastRemotePresentedHostTime = 0
        remoteCadenceGuard.reset()
        remoteClockGuard.reset()
        remoteSeekGeneration &+= 1
        remoteFlowWorker?.reconfigure(
            targetFPS: effectiveTargetFPS,
            sourceFPS: safeSrc,
            enginePreference: preference
        )
        activeBackendLabel = preference == .aneNeural ? "远程·ANE准备中" : "远程·GPU准备中"
        appendLog("[remote][switch] 在线热切换补帧内核引擎 -> \(preference.displayName)")
    }
}
