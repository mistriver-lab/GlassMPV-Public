import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import os
import QuartzCore

#if canImport(FFmpegKit)
import FFmpegKit
import Libavcodec
import Libavformat
import Libavutil
import Libswresample
import Libswscale

extension FFmpegDemuxDecodeSession {
    private func emitBufferedProgressIfNeeded(
        tracker: inout FFmpegDemuxBufferProgressTracker,
        force: Bool,
        reachedEOF: Bool
    ) {
        if let buffered = tracker.nextBufferedEndToEmit(
            nowHostTime: CACurrentMediaTime(),
            clockSeconds: clockState.currentClockSeconds(),
            hasActiveAudio: hasActiveAudioOutput,
            didReachEOF: reachedEOF,
            duration: mediaDurationSeconds,
            force: force
        ) {
            onBufferedTimeUpdate?(buffered)
        }
    }

    func runDemuxLoop() {
        guard openInputAndDiscoverStreams() else {
            teardownResources()
            return
        }
        if initialSeekSeconds > 0.25 {
            performSeek(to: initialSeekSeconds, targetGeneration: 0)
        }
        if !initialPaused {
            audioQueue.async { [weak self] in
                self?.ensureAudioEngineStarted()
            }
        }

        guard let pkt = av_packet_alloc() else {
            onError?("FFmpeg 解封装内存分配失败")
            teardownResources()
            return
        }
        let workerGroup = DispatchGroup()
        workerGroup.enter()
        videoDecodeQueue.async { [weak self] in
            defer { workerGroup.leave() }
            self?.runVideoDecodeLoop()
        }
        if hasActiveAudioOutput {
            workerGroup.enter()
            audioDecodeQueue.async { [weak self] in
                defer { workerGroup.leave() }
                self?.runAudioDecodeLoop()
            }
        } else {
            audioPacketQueue.markEOF()
        }

        var didReachEOF = false
        var didLogPauseMemoryGuard = false
        var lastPerfLogHost = CACurrentMediaTime()
        var lastPerfDecodedFrames = snapshotDecodedVideoFrames()
        var progressTracker = FFmpegDemuxBufferProgressTracker(nowHostTime: CACurrentMediaTime())

        if initialSeekSeconds > 0.25 {
            progressTracker.lastEmittedBufferedSeconds = initialSeekSeconds
            onBufferedTimeUpdate?(initialSeekSeconds)
        }

        defer {
            var p: UnsafeMutablePointer<AVPacket>? = pkt
            av_packet_free(&p)
            if didReachEOF && !isStopped() {
                videoPacketQueue.markEOF()
                audioPacketQueue.markEOF()
            } else {
                videoPacketQueue.close()
                audioPacketQueue.close()
            }
            workerGroup.wait()
            if didReachEOF && !isStopped() {
                onEndOfStream?()
            }
            teardownResources()
        }

        while !isStopped() {
            let pendingSeek: (target: Double, generation: UInt64)? = controlLock.withLock { f in
                guard let target = f.pendingSeekSeconds else { return nil }
                let gen = f.pendingSeekGeneration ?? f.requestedSeekGeneration
                f.pendingSeekSeconds = nil
                f.pendingSeekGeneration = nil
                return (target, gen)
            }
            if let pendingSeek {
                performSeek(to: pendingSeek.target, targetGeneration: pendingSeek.generation)
                progressTracker.resetForSeek(to: pendingSeek.target, nowHostTime: CACurrentMediaTime())
                onBufferedTimeUpdate?(pendingSeek.target)
                continue
            }
            let flags = controlLock.withLock { $0 }
            if flags.requestedSeekGeneration != flags.committedSeekGeneration {
                Thread.sleep(forTimeInterval: 0.004)
                continue
            }
            if let audioIdx = flags.pendingAudioStreamIndex {
                controlLock.withLock {
                    $0.pendingAudioStreamIndex = nil
                    if audioIdx >= 0, audioIdx < audioStreamIndices.count {
                        let targetStream = audioStreamIndices[audioIdx]
                        if targetStream != activeAudioStreamIdx {
                            $0.pendingAudioCodecSwitchStreamIdx = targetStream
                            $0.audioGeneration &+= 1
                            $0.queuedAudioSamples = 0
                        }
                    }
                }
                if let targetStream = controlLock.withLock({ $0.pendingAudioCodecSwitchStreamIdx }) {
                    activeAudioStreamIdx = targetStream
                    updateStreamDiscardFlags()
                    audioPacketQueue.flush()
                    flushAudioPlayer()
                    progressTracker.audioEndPTS = nil
                }
            }
            if flags.disableSubtitleStream {
                controlLock.withLock { $0.disableSubtitleStream = false }
                closeSubtitleCodec()
            } else if let subIdx = flags.pendingSubtitleStreamIndex {
                controlLock.withLock { $0.pendingSubtitleStreamIndex = nil }
                switchSubtitleStream(toStreamIndex: Int32(subIdx))
            }

            if flags.paused && flags.isClockAnchored {
                let hasVideoSpace = videoPacketQueue.hasHeadroom(reserveCount: 2, reserveBytes: 4 * 1024 * 1024)
                let hasAudioSpace = !hasActiveAudioOutput
                    || audioPacketQueue.hasHeadroom(reserveCount: 16, reserveBytes: 512 * 1024)
                let memNowMB = DeviceDiagnosticsSampler.currentMemoryFootprintMB()
                let memGuarded = FFmpegPacketQueueBudget.shouldPauseBackgroundCaching(
                    currentMemoryMB: memNowMB,
                    ceilingMB: Self.pauseMemoryCeilingMB,
                    queuedVideoPackets: videoPacketQueue.snapshotStats().count,
                    memoryWarningActive: flags.memoryWarningPausedCaching
                )
                if memGuarded && !didLogPauseMemoryGuard {
                    didLogPauseMemoryGuard = true
                    onLog?(String(format: "[ffmpeg][mem-guard] 内存达安全水位(%.1fMB)，暂缓暂停预缓存", memNowMB))
                }
                if !hasVideoSpace || !hasAudioSpace || memGuarded {
                    emitBufferedProgressIfNeeded(tracker: &progressTracker, force: false, reachedEOF: false)
                    Thread.sleep(forTimeInterval: memGuarded ? 0.050 : 0.025)
                    continue
                }
            } else {
                didLogPauseMemoryGuard = false
            }

            guard let ctx = fmtCtx else { break }
            let readRet = av_read_frame(ctx, pkt)
            if readRet < 0 {
                if readRet == ffmpegEOF {
                    didReachEOF = true
                    emitBufferedProgressIfNeeded(tracker: &progressTracker, force: true, reachedEOF: true)
                    if flags.isRebuffering {
                        audioQueue.async { [weak self] in
                            self?.tryResumeFromRebufferingIfReady()
                        }
                    }
                } else if !isStopped() {
                    onLog?("[ffmpeg][warn] 读取数据包结束/异常 (code=\(readRet))")
                }
                break
            }

            let streamIdx = pkt.pointee.stream_index
            let nbStreams = Int(ctx.pointee.nb_streams)
            if streamIdx == videoStreamIdx {
                if flags.videoDecodingSuspended || controlLock.withLock({ $0.videoDecodingSuspended }) {
                    av_packet_unref(pkt)
                    continue
                }
                let enqueued = videoPacketQueue.enqueueClone(of: pkt) { [weak self] in
                    guard let self else { return true }
                    return self.isStopped() || self.controlLock.withLock {
                        $0.pendingSeekSeconds != nil || $0.requestedSeekGeneration != $0.committedSeekGeneration
                    }
                }
                if enqueued,
                   let streamsPtr = ctx.pointee.streams,
                   Int(videoStreamIdx) >= 0,
                   Int(videoStreamIdx) < nbStreams,
                   let vSt = streamsPtr[Int(videoStreamIdx)] {
                    let tb = rationalToDouble(vSt.pointee.time_base)
                    let rawTS = pkt.pointee.pts != ffmpegNoPTS ? pkt.pointee.pts : pkt.pointee.dts
                    if rawTS != ffmpegNoPTS && tb > 0 {
                        let pktDur = pkt.pointee.duration > 0 ? Double(pkt.pointee.duration) * tb : 0
                        let pktEnd = Double(rawTS) * tb + pktDur
                        if pktEnd.isFinite && pktEnd >= 0 {
                            progressTracker.videoEndPTS = max(progressTracker.videoEndPTS ?? pktEnd, pktEnd)
                            emitBufferedProgressIfNeeded(tracker: &progressTracker, force: false, reachedEOF: false)
                        }
                    }
                    if flags.isRebuffering {
                        audioQueue.async { [weak self] in
                            self?.tryResumeFromRebufferingIfReady()
                        }
                    }
                }
            } else if streamIdx == activeAudioStreamIdx {
                let enqueued = audioPacketQueue.enqueueClone(of: pkt) { [weak self] in
                    guard let self else { return true }
                    return self.isStopped()
                        || self.controlLock.withLock {
                            $0.pendingSeekSeconds != nil
                                || $0.requestedSeekGeneration != $0.committedSeekGeneration
                                || $0.pendingAudioStreamIndex != nil
                                || $0.pendingAudioCodecSwitchStreamIdx != nil
                        }
                }
                if enqueued,
                   let streamsPtr = ctx.pointee.streams,
                   Int(activeAudioStreamIdx) >= 0,
                   Int(activeAudioStreamIdx) < nbStreams,
                   let aSt = streamsPtr[Int(activeAudioStreamIdx)] {
                    let tb = rationalToDouble(aSt.pointee.time_base)
                    let rawTS = pkt.pointee.pts != ffmpegNoPTS ? pkt.pointee.pts : pkt.pointee.dts
                    if rawTS != ffmpegNoPTS && tb > 0 {
                        let pktDur = pkt.pointee.duration > 0 ? Double(pkt.pointee.duration) * tb : 0
                        let pktEnd = Double(rawTS) * tb + pktDur
                        if pktEnd.isFinite && pktEnd >= 0 {
                            progressTracker.audioEndPTS = max(progressTracker.audioEndPTS ?? pktEnd, pktEnd)
                            emitBufferedProgressIfNeeded(tracker: &progressTracker, force: false, reachedEOF: false)
                        }
                    }
                    if flags.isRebuffering {
                        audioQueue.async { [weak self] in
                            self?.tryResumeFromRebufferingIfReady()
                        }
                    }
                }
            } else if streamIdx == activeSubtitleStreamIdx {
                if let streamsPtr = ctx.pointee.streams,
                   Int(streamIdx) >= 0,
                   Int(streamIdx) < nbStreams,
                   let sSt = streamsPtr[Int(streamIdx)] {
                    let tb = rationalToDouble(sSt.pointee.time_base)
                    let rawTS = pkt.pointee.pts != ffmpegNoPTS ? pkt.pointee.pts : pkt.pointee.dts
                    let pktEnd: Double? = (rawTS != ffmpegNoPTS && tb > 0)
                        ? (Double(rawTS) * tb + (pkt.pointee.duration > 0 ? Double(pkt.pointee.duration) * tb : 15.0))
                        : nil
                    subtitlePacketCache.enqueue(
                        cloneOf: pkt,
                        streamIndex: streamIdx,
                        endSeconds: pktEnd,
                        clockSeconds: clockState.currentClockSeconds()
                    )
                }
                autoreleasepool {
                    processSubtitlePacket(pkt)
                }
            } else if subtitleStreamIndices.contains(streamIdx),
                      let streamsPtr = ctx.pointee.streams,
                      Int(streamIdx) >= 0,
                      Int(streamIdx) < nbStreams,
                      let sSt = streamsPtr[Int(streamIdx)] {
                let tb = rationalToDouble(sSt.pointee.time_base)
                let rawTS = pkt.pointee.pts != ffmpegNoPTS ? pkt.pointee.pts : pkt.pointee.dts
                let pktEnd: Double? = (rawTS != ffmpegNoPTS && tb > 0)
                    ? (Double(rawTS) * tb + (pkt.pointee.duration > 0 ? Double(pkt.pointee.duration) * tb : 15.0))
                    : nil
                subtitlePacketCache.enqueue(
                    cloneOf: pkt,
                    streamIndex: streamIdx,
                    endSeconds: pktEnd,
                    clockSeconds: clockState.currentClockSeconds()
                )
            }
            av_packet_unref(pkt)

            let now = CACurrentMediaTime()
            if now - lastPerfLogHost >= 5.0 {
                let elapsed = max(0.001, now - lastPerfLogHost)
                let curFrames = snapshotDecodedVideoFrames()
                let vDecFPS = Double(max(0, curFrames - lastPerfDecodedFrames)) / elapsed
                lastPerfDecodedFrames = curFrames
                lastPerfLogHost = now
                let vStats = videoPacketQueue.snapshotStats()
                let aStats = audioPacketQueue.snapshotStats()
                let aBufMs = Int((Double(controlLock.withLock { $0.queuedAudioSamples }) / 48.0).rounded())
                let clockSec = clockState.currentClockSeconds()
                onLog?(String(
                    format: "[ffmpeg][perf] vPkt=%d(%.1fMB) aPkt=%d aBuf=%dms vDec=%.1ffps clock=%.2fs",
                    vStats.count, Double(vStats.bytes) / (1024.0 * 1024.0),
                    aStats.count, aBufMs, vDecFPS, clockSec
                ))
            }
        }
    }

    private func runVideoDecodeLoop() {
        guard let frame = av_frame_alloc() else { return }
        defer {
            var f: UnsafeMutablePointer<AVFrame>? = frame
            av_frame_free(&f)
        }
        var localSerial = videoPacketQueue.currentSerial()
        var needsSeekPreviewFrame = true
        var consecutiveDecodeErrors = 0
        var lastDecoderRecoveryHost: CFTimeInterval = 0

        while !isStopped() {
            let vState = controlLock.withLock {
                (suspended: $0.videoDecodingSuspended, paused: $0.paused, seekPending: $0.requestedSeekGeneration != $0.committedSeekGeneration)
            }
            if vState.suspended {
                Thread.sleep(forTimeInterval: 0.025)
                continue
            }
            if vState.seekPending {
                Thread.sleep(forTimeInterval: 0.005)
                continue
            }
            if vState.paused && !needsSeekPreviewFrame && videoPacketQueue.currentSerial() == localSerial {
                Thread.sleep(forTimeInterval: 0.015)
                continue
            }
            guard let item = videoPacketQueue.dequeueBlocking(shouldAbort: { [weak self] in
                guard let self else { return true }
                return self.isStopped() || self.controlLock.withLock { $0.requestedSeekGeneration != $0.committedSeekGeneration }
            }) else {
                if !isStopped(), controlLock.withLock({ $0.requestedSeekGeneration != $0.committedSeekGeneration }) {
                    Thread.sleep(forTimeInterval: 0.005)
                    continue
                }
                break
            }
            var pktPtr: UnsafeMutablePointer<AVPacket>? = item.packet
            defer {
                if pktPtr != nil { av_packet_free(&pktPtr) }
            }
            if item.serial != localSerial {
                let shouldReopen = controlLock.withLock { f -> Bool in
                    let r = f.needsVideoCodecReopen
                    f.needsVideoCodecReopen = false
                    return r
                }
                if shouldReopen {
                    _ = reopenVideoCodec()
                } else if let vCtx = videoCodecCtx {
                    avcodec_flush_buffers(vCtx)
                }
                consecutiveDecodeErrors = 0
                localSerial = item.serial
                needsSeekPreviewFrame = true
            } else if controlLock.withLock({ let r = $0.needsVideoCodecReopen; $0.needsVideoCodecReopen = false; return r }) {
                _ = reopenVideoCodec()
                consecutiveDecodeErrors = 0
            }
            if let pkt = pktPtr {
                let activeGen = controlLock.withLock { $0.committedSeekGeneration }
                let decodeRes = autoreleasepool {
                    decodeSingleVideoPacket(pkt, frame: frame, packetSerial: localSerial, seekGeneration: activeGen)
                }
                if decodeRes.emitted > 0 {
                    needsSeekPreviewFrame = false
                    consecutiveDecodeErrors = 0
                } else if decodeRes.errorCode != 0 {
                    consecutiveDecodeErrors += 1
                    if consecutiveDecodeErrors == 1 {
                        onLog?("[ffmpeg][vdec][warn] 视频解码错误 (code=\(decodeRes.errorCode))")
                    }
                    if consecutiveDecodeErrors >= 6 {
                        let now = CACurrentMediaTime()
                        if now - lastDecoderRecoveryHost >= 2.0 {
                            lastDecoderRecoveryHost = now
                            consecutiveDecodeErrors = 0
                            let targetPTS = clockState.currentClockSeconds()
                            onLog?(String(format: "[ffmpeg][vdec][recover] VideoToolbox 会话疑似失效 (code=%d)，自动重建解码器并同步至 t=%.2fs", decodeRes.errorCode, targetPTS))
                            _ = reopenVideoCodec()
                            onVideoDecoderNeedsResync?(targetPTS)
                        }
                    }
                }
            }
        }
    }

    private func runAudioDecodeLoop() {
        guard let frame = av_frame_alloc() else { return }
        defer {
            var f: UnsafeMutablePointer<AVFrame>? = frame
            av_frame_free(&f)
        }
        var localSerial = audioPacketQueue.currentSerial()

        while !isStopped() {
            if let pendingStream = controlLock.withLock({ f -> Int32? in
                let target = f.pendingAudioCodecSwitchStreamIdx
                f.pendingAudioCodecSwitchStreamIdx = nil
                return target
            }) {
                audioCoalescer.reset()
                _ = openAudioCodec(streamIndex: pendingStream)
                updateStreamDiscardFlags()
                onLog?("[ffmpeg][audio] 切换音轨 -> stream #\(pendingStream)")
            }

            let aState = controlLock.withLock { (paused: $0.paused, seekPending: $0.requestedSeekGeneration != $0.committedSeekGeneration) }
            if aState.seekPending {
                Thread.sleep(forTimeInterval: 0.005)
                continue
            }
            if aState.paused && audioPacketQueue.currentSerial() == localSerial {
                Thread.sleep(forTimeInterval: 0.015)
                continue
            }

            guard let item = audioPacketQueue.dequeueBlocking(shouldAbort: { [weak self] in
                guard let self else { return true }
                return self.isStopped() || self.controlLock.withLock { $0.requestedSeekGeneration != $0.committedSeekGeneration }
            }) else {
                if !isStopped(), controlLock.withLock({ $0.requestedSeekGeneration != $0.committedSeekGeneration }) {
                    Thread.sleep(forTimeInterval: 0.005)
                    continue
                }
                break
            }
            var pktPtr: UnsafeMutablePointer<AVPacket>? = item.packet
            defer {
                if pktPtr != nil { av_packet_free(&pktPtr) }
            }
            if item.serial != localSerial {
                if let aCtx = audioCodecCtx { avcodec_flush_buffers(aCtx) }
                audioCoalescer.reset()
                localSerial = item.serial
            }
            if let pkt = pktPtr {
                let activeGen = controlLock.withLock { $0.committedSeekGeneration }
                autoreleasepool {
                    decodeSingleAudioPacket(pkt, frame: frame, packetSerial: localSerial, seekGeneration: activeGen)
                }
            }
        }
        if !isStopped(), let trailing = audioCoalescer.flush() {
            let gen = controlLock.withLock { f -> UInt64 in
                f.queuedAudioSamples += trailing.frameCount
                return f.audioGeneration
            }
            audioQueue.async { [weak self] in
                self?.scheduleAudioChunk(trailing, generation: gen)
            }
        }
        if !isStopped() {
            audioQueue.async { [weak self] in
                self?.tryFinishInitialAudioPrebufferIfReady(forceOnEnd: true)
                self?.tryResumeFromRebufferingIfReady()
            }
        }
    }
}
#endif
