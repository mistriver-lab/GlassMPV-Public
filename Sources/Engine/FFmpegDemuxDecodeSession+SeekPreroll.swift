import Foundation
#if canImport(FFmpegKit)
import FFmpegKit
#endif

extension FFmpegDemuxDecodeSession {
#if canImport(FFmpegKit)
    func performSeek(to targetSeconds: Double) {
        guard let ctx = fmtCtx else { return }
        let speed = controlLock.withLock { f -> Double in
            f.isClockAnchored = false
            f.isRebuffering = false
            f.awaitingInitialAudioPrebuffer = hasActiveAudioOutput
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
        }
        let subGen = controlLock.withLock { $0.subtitleGeneration }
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
