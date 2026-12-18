import Foundation
import QuartzCore
#if canImport(FFmpegKit)
import FFmpegKit
#endif

extension FFmpegDemuxDecodeSession {
    private var hasActiveAudioOutputFlag: Bool {
#if canImport(FFmpegKit)
        return hasActiveAudioOutput
#else
        return false
#endif
    }

    @discardableResult
    func beginSeekFence(targetSeconds seconds: Double) -> UInt64 {
        let target = max(0, seconds.isFinite ? seconds : 0)
        let hasAudio = hasActiveAudioOutputFlag
        let result = controlLock.withLock { f -> (gen: UInt64, speed: Double) in
            f.requestedSeekGeneration &+= 1
            f.pendingSeekSeconds = nil
            f.pendingSeekGeneration = nil
            f.queuedAudioSamples = 0
            f.audioGeneration &+= 1
            f.isClockAnchored = false
            f.isRebuffering = false
            f.awaitingInitialAudioPrebuffer = hasAudio
            f.awaitingInitialVideoReady = hasAudio
            f.firstReadyVideoPTS = nil
            f.firstReadyAudioPTS = nil
            f.avSyncGateDeadlineHost = 0
            f.rebufferCount = 0
            f.lastDecodedVideoPTS = -1
            f.memoryWarningPausedCaching = false
            return (f.requestedSeekGeneration, f.speed)
        }
        clockState.reset(pts: target, isPaused: true, rate: result.speed)
        audioQueue.async { [weak self] in self?.audioPlayerNode?.pause() }
        return result.gen
    }

    func enqueueSeek(to seconds: Double, generation: UInt64) {
        let target = max(0, seconds.isFinite ? seconds : 0)
        controlLock.withLock { f in
            guard f.requestedSeekGeneration == generation else { return }
            f.pendingSeekSeconds = target
            f.pendingSeekGeneration = generation
        }
    }

    func seek(to seconds: Double) {
        let gen = beginSeekFence(targetSeconds: seconds)
        enqueueSeek(to: seconds, generation: gen)
    }

    func matchesActiveSeekGeneration(_ generation: UInt64) -> Bool {
        controlLock.withLock { $0.requestedSeekGeneration == generation }
    }

    func markVideoReadyForStart(generation: UInt64, firstVideoPTS: Double) {
        let shouldCheck = controlLock.withLock { f -> Bool in
            guard f.requestedSeekGeneration == generation, f.awaitingInitialVideoReady else { return false }
            if firstVideoPTS.isFinite && firstVideoPTS >= 0 { f.firstReadyVideoPTS = firstVideoPTS }
            f.awaitingInitialVideoReady = false
            return f.awaitingInitialAudioPrebuffer && !f.paused && !f.stopped
        }
        if shouldCheck {
            audioQueue.async { [weak self] in self?.tryFinishInitialAudioPrebufferIfReady() }
        }
    }

    func resetVideoReadyGateForWorkerReconfigure() {
        let hasAudio = hasActiveAudioOutputFlag
        controlLock.withLock { f in
            guard hasAudio, f.awaitingInitialAudioPrebuffer else { return }
            f.awaitingInitialVideoReady = true
            f.firstReadyVideoPTS = nil
            f.avSyncGateDeadlineHost = CACurrentMediaTime() + 1.8
        }
    }

#if canImport(FFmpegKit)
    func performSeek(to targetSeconds: Double, targetGeneration: UInt64) {
        guard let ctx = fmtCtx else {
            controlLock.withLock { $0.committedSeekGeneration = targetGeneration }
            return
        }
        let speed = controlLock.withLock { f -> Double in
            f.isClockAnchored = false
            f.isRebuffering = false
            f.awaitingInitialAudioPrebuffer = hasActiveAudioOutput
            f.awaitingInitialVideoReady = hasActiveAudioOutput
            f.firstReadyVideoPTS = nil
            f.firstReadyAudioPTS = nil
            f.avSyncGateDeadlineHost = 0
            f.rebufferCount = 0
            f.lastDecodedVideoPTS = -1
            let prerollTarget = FFmpegSeekPrerollPolicy.initialPrerollTarget(for: targetSeconds)
            f.videoSeekPrerollTargetSeconds = prerollTarget
            f.audioSeekPrerollTargetSeconds = prerollTarget
            return f.speed
        }
        onBufferingStateChanged?(false)
        clockState.reset(pts: targetSeconds, isPaused: true, rate: speed)
        let targetTS = Int64(targetSeconds * Double(AV_TIME_BASE))
        let ret = av_seek_frame(ctx, -1, targetTS, AVSEEK_FLAG_BACKWARD)
        if ret >= 0 {
            _ = videoPacketQueue.flush()
            _ = audioPacketQueue.flush()
            subtitlePacketCache.flush()
            if let sCtx = subtitleCodecCtx { avcodec_flush_buffers(sCtx) }
            flushAudioPlayer()
        } else {
            onLog?("[ffmpeg][seek][warn] av_seek_frame 失败 (ret=\(ret), target=\(String(format: "%.2f", targetSeconds))s)，释放同步闸门防死锁")
            controlLock.withLock { f in
                f.videoSeekPrerollTargetSeconds = nil
                f.audioSeekPrerollTargetSeconds = nil
                f.awaitingInitialVideoReady = false
                f.awaitingInitialAudioPrebuffer = false
            }
        }
        let subGen = controlLock.withLock { f -> UInt64 in
            f.committedSeekGeneration = targetGeneration
            if ret >= 0 && f.awaitingInitialAudioPrebuffer && f.awaitingInitialVideoReady {
                f.avSyncGateDeadlineHost = CACurrentMediaTime() + 1.8
            }
            return f.subtitleGeneration
        }
        onSubtitleLines?([], 0, 0, subGen)
        onSubtitleBitmap?(nil, subGen)
    }
#endif

    func shouldDiscardVideoFrameForSeekPreroll(pts: Double) -> Bool {
        let target = controlLock.withLock { $0.videoSeekPrerollTargetSeconds }
        if FFmpegSeekPrerollPolicy.shouldDiscardFrame(
            pts: pts,
            targetSeconds: target,
            toleranceSeconds: FFmpegSeekPrerollPolicy.videoPrerollToleranceSeconds
        ) {
            return true
        }
        if target != nil {
            controlLock.withLock { $0.videoSeekPrerollTargetSeconds = nil }
        }
        return false
    }

    func shouldDiscardAudioChunkForSeekPreroll(startPTS: Double) -> Bool {
        let target = controlLock.withLock { $0.audioSeekPrerollTargetSeconds }
        if FFmpegSeekPrerollPolicy.shouldDiscardFrame(
            pts: startPTS,
            targetSeconds: target,
            toleranceSeconds: FFmpegSeekPrerollPolicy.audioPrerollToleranceSeconds
        ) {
            return true
        }
        if target != nil {
            controlLock.withLock { $0.audioSeekPrerollTargetSeconds = nil }
        }
        return false
    }
}
