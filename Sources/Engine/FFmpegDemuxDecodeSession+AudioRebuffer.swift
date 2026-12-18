import AVFoundation
import Foundation
import os
import QuartzCore

extension FFmpegDemuxDecodeSession {
    func tryResumeFromRebufferingIfReady() {
        let flags = controlLock.withLock { $0 }
        guard flags.isRebuffering, !flags.paused, !flags.stopped else { return }

        let canResume: Bool
#if canImport(FFmpegKit)
        let vCount = videoPacketQueue.snapshotStats().count
        let vEOF = videoPacketQueue.isEOFReached()
        let aEOF = audioPacketQueue.isEOFReached()
        let vSaturated = !videoPacketQueue.hasHeadroom(reserveCount: 2, reserveBytes: 2 * 1024 * 1024)
        canResume = FFmpegRebufferGate.shouldResumeFromStarvation(
            queuedAudioSamples: flags.queuedAudioSamples,
            queuedVideoPackets: vCount,
            hasActiveAudio: hasActiveAudioOutput,
            isVideoEOF: vEOF,
            isAudioEOF: aEOF,
            stallCount: flags.rebufferCount,
            isVideoQueueSaturated: vSaturated
        )
#else
        canResume = true
#endif
        guard canResume else { return }

        let transitioned = controlLock.withLock { f -> Bool in
            guard f.isRebuffering, !f.paused, !f.stopped else { return false }
            f.isRebuffering = false
            return true
        }
        guard transitioned else { return }

        clockState.setAudioStarved(false)
        safePlayAudioNodeIfRunning()
        onBufferingStateChanged?(false)
    }

    func tryFinishInitialAudioPrebufferIfReady(forceOnEnd: Bool = false) {
        let aEOF: Bool
        let vEOF: Bool
#if canImport(FFmpegKit)
        aEOF = forceOnEnd || audioPacketQueue.isEOFReached()
        vEOF = forceOnEnd || videoPacketQueue.isEOFReached()
#else
        aEOF = true
        vEOF = true
#endif
        let nowHost = CACurrentMediaTime()
        let releaseInfo = controlLock.withLock { f -> (anchorPTS: Double?, rate: Double, timedOut: Bool)? in
            guard f.awaitingInitialAudioPrebuffer, !f.paused, !f.stopped else { return nil }
            guard f.requestedSeekGeneration == f.committedSeekGeneration else { return nil }
            let audioEnough = aEOF || f.queuedAudioSamples >= FFmpegRebufferGate.initialPrebufferAudioSamples
            guard audioEnough else { return nil }
            let videoTimedOut = f.awaitingInitialVideoReady && f.avSyncGateDeadlineHost > 0 && nowHost >= f.avSyncGateDeadlineHost
            let videoReady = !f.awaitingInitialVideoReady || vEOF || videoTimedOut
            guard videoReady else { return nil }
            f.awaitingInitialAudioPrebuffer = false
            f.awaitingInitialVideoReady = false
            let anchorTarget = f.firstReadyAudioPTS ?? f.firstReadyVideoPTS
            if let anchorTarget, anchorTarget.isFinite, anchorTarget >= 0 {
                f.isClockAnchored = true
                return (anchorTarget, f.speed, videoTimedOut)
            }
            return (nil, f.speed, videoTimedOut)
        }
        guard let releaseInfo else { return }
        if releaseInfo.timedOut {
            onLog?("[ffmpeg][sync] 视频起播闸门超时(1.8s)，先行放行音频时钟防卡死")
        }
        if let anchorPTS = releaseInfo.anchorPTS {
            clockState.reset(pts: anchorPTS, isPaused: false, rate: releaseInfo.rate)
        }
        clockState.setAudioStarved(false)
        safePlayAudioNodeIfRunning()
    }

    func pollAVSyncGateTimeoutIfNeeded() {
        let shouldRelease = controlLock.withLock { f -> Bool in
            guard f.awaitingInitialAudioPrebuffer, f.awaitingInitialVideoReady, !f.paused, !f.stopped,
                  f.requestedSeekGeneration == f.committedSeekGeneration, f.avSyncGateDeadlineHost > 0 else { return false }
            return CACurrentMediaTime() >= f.avSyncGateDeadlineHost
        }
        if shouldRelease {
            audioQueue.async { [weak self] in self?.tryFinishInitialAudioPrebufferIfReady() }
        }
    }

    func scheduleAudioChunk(_ chunk: FFmpegAudioPCMChunk, generation: UInt64) {
        let frames = chunk.frameCount
        guard frames > 0 else { return }
        let valid = controlLock.withLock { f in !f.stopped && f.audioGeneration == generation }
        guard valid else { return }
        ensureAudioEngineStarted()
        guard let fmt = audioOutputFormat,
              let node = audioPlayerNode,
              let pcmBuf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(frames)),
              let chData = pcmBuf.floatChannelData else {
            controlLock.withLock { f in
                if f.audioGeneration == generation { f.queuedAudioSamples = max(0, f.queuedAudioSamples - frames) }
            }
            return
        }
        chunk.left.withUnsafeBufferPointer { srcL in
            if let base = srcL.baseAddress { chData[0].update(from: base, count: frames) }
        }
        chunk.right.withUnsafeBufferPointer { srcR in
            if let base = srcR.baseAddress { chData[1].update(from: base, count: frames) }
        }
        pcmBuf.frameLength = AVAudioFrameCount(frames)
        let stateFlags = controlLock.withLock { $0 }
        let isRebufferingNow = stateFlags.isRebuffering
        let isInitialPrebuffer = stateFlags.awaitingInitialAudioPrebuffer
        if !isRebufferingNow && !isInitialPrebuffer {
            clockState.setAudioStarved(false)
        }
        node.scheduleBuffer(pcmBuf, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            guard let self else { return }
            let state = self.controlLock.withLock { f -> (shouldNudge: Bool, isNowStarved: Bool) in
                guard f.audioGeneration == generation else { return (false, false) }
                f.queuedAudioSamples = max(0, f.queuedAudioSamples - frames)
                let active = f.isClockAnchored && !f.paused && !f.stopped && !f.isRebuffering && !f.awaitingInitialAudioPrebuffer
                return (active, active && f.queuedAudioSamples == 0)
            }
            if state.shouldNudge {
                self.clockState.nudgeTowardAudioPTS(chunk.endPTS)
            }
            if state.isNowStarved {
                let isNormalEOF: Bool
#if canImport(FFmpegKit)
                isNormalEOF = self.videoPacketQueue.isEOFReached() && self.audioPacketQueue.isEOFReached()
#else
                isNormalEOF = true
#endif
                if !isNormalEOF {
                    let enteredRebuffer = self.controlLock.withLock { f -> Bool in
                        guard f.audioGeneration == generation, !f.paused, !f.stopped, !f.isRebuffering, !f.awaitingInitialAudioPrebuffer else {
                            return false
                        }
                        f.isRebuffering = true
                        f.rebufferCount += 1
                        return true
                    }
                    self.clockState.setAudioStarved(true, atPTS: chunk.endPTS)
                    if enteredRebuffer {
                        self.audioQueue.async { [weak self] in
                            self?.audioPlayerNode?.pause()
                        }
                        self.onBufferingStateChanged?(true)
                    }
                }
            }
        }
        if isRebufferingNow {
            tryResumeFromRebufferingIfReady()
        } else if isInitialPrebuffer {
            tryFinishInitialAudioPrebufferIfReady()
        } else if !controlLock.withLock({ $0.paused || $0.stopped }) {
            safePlayAudioNodeIfRunning()
        }
    }

    func resumeAudioOutputAfterUnpause() {
        controlLock.withLock { f in
            if f.awaitingInitialAudioPrebuffer && f.awaitingInitialVideoReady && !f.paused && !f.stopped {
                f.avSyncGateDeadlineHost = CACurrentMediaTime() + 1.8
            }
        }
        tryFinishInitialAudioPrebufferIfReady()
        tryResumeFromRebufferingIfReady()
        let flags = controlLock.withLock { $0 }
        guard !flags.paused, !flags.stopped else { return }
        if !flags.isRebuffering && !flags.awaitingInitialAudioPrebuffer {
            clockState.setAudioStarved(false)
            safePlayAudioNodeIfRunning()
            if hasActiveAudioOutput && (audioEngine?.isRunning != true || audioPlayerNode?.isPlaying != true) {
                onLog?("[ffmpeg][audio] 恢复播放后音频节点未运行 (engineRunning=\(audioEngine?.isRunning ?? false), nodePlaying=\(audioPlayerNode?.isPlaying ?? false))")
            }
        } else {
            onLog?("[ffmpeg][audio] 恢复播放等待预缓冲 (rebuf=\(flags.isRebuffering), initPrebuf=\(flags.awaitingInitialAudioPrebuffer), aBuf=\(flags.queuedAudioSamples))")
        }
    }

    func recoverAndStartAudioEngine(initialError: Error) {
        onLog?("[ffmpeg][audio] AVAudioEngine 启动失败 (\(initialError.localizedDescription))，激活会话并重建引擎")
        AudioSessionHelper.activateMoviePlayback(context: "ffmpeg.recover", onLog: onLog)
        stopAudioEngine()
        setupAudioEngineIfNeeded()
        if let engine = audioEngine {
            do {
                try engine.start()
                isAudioEngineStarted = engine.isRunning
            } catch {
                isAudioEngineStarted = false
                onLog?("[ffmpeg][audio] AVAudioEngine 重建启动仍失败: \(error.localizedDescription)")
            }
        }
    }

    @discardableResult
    func applyLifecycleEvent(_ event: FFmpegLifecycleEvent) -> FFmpegLifecycleEffects {
        let effects = controlLock.withLock { f -> FFmpegLifecycleEffects in
            if case .userResume = event {
                f.memoryWarningPausedCaching = false
            }
            return f.lifecycle.reduce(event)
        }
        if let buffering = effects.shouldNotifyBuffering {
            onBufferingStateChanged?(buffering)
        }
        if effects.shouldClearAudioStarved {
            clockState.setAudioStarved(false)
        }
        if let starvedPTS = effects.shouldSetAudioStarvedAtPTS {
            clockState.setAudioStarved(true, atPTS: starvedPTS)
        }
        if let clockPaused = effects.shouldUpdateClockPaused {
            clockState.setPaused(clockPaused)
        }
#if canImport(FFmpegKit)
        if effects.shouldFlushVideoPacketQueue {
            _ = videoPacketQueue.flush()
        }
#endif
        if effects.shouldRebuildAudioEngine {
            let shouldResume = effects.shouldResumeAudioOutput
            audioQueue.async { [weak self] in
                self?.rebuildAudioEngineAfterSystemChange(shouldResume: shouldResume)
            }
        } else if effects.shouldPauseAudioNode {
            audioQueue.async { [weak self] in
                self?.audioPlayerNode?.pause()
            }
        } else if effects.shouldResumeAudioOutput {
            audioQueue.async { [weak self] in
                self?.resumeAudioOutputAfterUnpause()
            }
        }
        if effects.shouldResyncVideoDecoder {
            onVideoDecoderNeedsResync?(clockState.currentClockSeconds())
        }
        return effects
    }

    func installAudioSystemObservers(for engine: AVAudioEngine) {
        removeAudioSystemObservers()
        let nc = NotificationCenter.default
        let configToken = nc.addObserver(
            forName: NSNotification.Name.AVAudioEngineConfigurationChange,
            object: engine,
            queue: nil
        ) { [weak self] _ in
            self?.handleAudioEngineConfigurationChange()
        }
        let resetToken = nc.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.handleMediaServicesReset()
        }
        audioObserverLock.lock()
        audioObserverTokens = [configToken, resetToken]
        audioObserverLock.unlock()
    }

    func removeAudioSystemObservers() {
        audioObserverLock.lock()
        let existing = audioObserverTokens
        audioObserverTokens.removeAll()
        audioObserverLock.unlock()
        let nc = NotificationCenter.default
        existing.forEach { nc.removeObserver($0) }
    }

    func handleAudioEngineConfigurationChange() {
        onLog?("[ffmpeg][audio] 检测到 AVAudioEngine 路由/配置变更，自动重建音频引擎")
        _ = applyLifecycleEvent(.audioEngineConfigurationChanged)
    }

    func handleMediaServicesReset() {
        onLog?("[ffmpeg][system] 检测到 iOS 媒体服务重置 (mediaServicesWereReset)，重建音频并重同步视频解码器")
        _ = applyLifecycleEvent(.mediaServicesReset)
    }

    func rebuildAudioEngineAfterSystemChange(shouldResume: Bool) {
        guard !controlLock.withLock({ $0.stopped }) else { return }
        AudioSessionHelper.activateMoviePlayback(context: "ffmpeg.rebuild", onLog: onLog)
        stopAudioEngine()
        setupAudioEngineIfNeeded()
        if shouldResume {
            resumeAudioOutputAfterUnpause()
        }
    }
}
