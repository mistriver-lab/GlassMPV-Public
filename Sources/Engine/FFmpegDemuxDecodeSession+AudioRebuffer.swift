import AVFoundation
import Foundation
import os

extension FFmpegDemuxDecodeSession {
    func tryResumeFromRebufferingIfReady() {
        let flags = controlLock.withLock { $0 }
        guard flags.isRebuffering, !flags.paused, !flags.stopped else { return }

        let canResume: Bool
#if canImport(FFmpegKit)
        let vCount = videoPacketQueue.snapshotStats().count
        let vEOF = videoPacketQueue.isEOFReached()
        let aEOF = audioPacketQueue.isEOFReached()
        canResume = FFmpegRebufferGate.shouldResumeFromStarvation(
            queuedAudioSamples: flags.queuedAudioSamples,
            queuedVideoPackets: vCount,
            hasActiveAudio: hasActiveAudioOutput,
            isVideoEOF: vEOF,
            isAudioEOF: aEOF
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
        ensureAudioEngineStarted()
        if isAudioEngineStarted, !(audioPlayerNode?.isPlaying ?? true) {
            audioPlayerNode?.play()
        }
        onBufferingStateChanged?(false)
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
        let isRebufferingNow = controlLock.withLock { $0.isRebuffering }
        if !isRebufferingNow {
            clockState.setAudioStarved(false)
        }
        node.scheduleBuffer(pcmBuf, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            guard let self else { return }
            let state = self.controlLock.withLock { f -> (shouldNudge: Bool, isNowStarved: Bool) in
                guard f.audioGeneration == generation else { return (false, false) }
                f.queuedAudioSamples = max(0, f.queuedAudioSamples - frames)
                let active = f.isClockAnchored && !f.paused && !f.stopped && !f.isRebuffering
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
                        guard f.audioGeneration == generation, !f.paused, !f.stopped, !f.isRebuffering else {
                            return false
                        }
                        f.isRebuffering = true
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
        } else if !controlLock.withLock({ $0.paused }) && !node.isPlaying && isAudioEngineStarted {
            node.play()
        }
    }
}
