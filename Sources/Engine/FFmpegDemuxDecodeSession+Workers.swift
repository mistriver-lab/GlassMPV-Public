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
    func runDemuxLoop() {
        guard openInputAndDiscoverStreams() else {
            teardownResources()
            return
        }
        if initialSeekSeconds > 0.25 {
            performSeek(to: initialSeekSeconds)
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
        var demuxBufferedVideoEndPTS: Double?
        var demuxBufferedAudioEndPTS: Double?
        var lastBufferedEmitHost = CACurrentMediaTime()
        var lastEmittedBufferedSec: Double = -1

        let emitBufferedProgress: (Bool, Bool) -> Void = { [weak self] force, reachedEOF in
            guard let self else { return }
            let now = CACurrentMediaTime()
            let buffered = FFmpegBufferedProgressCalculator.resolvedBufferedEndSeconds(
                clockSeconds: self.clockState.currentClockSeconds(),
                videoEndPTS: demuxBufferedVideoEndPTS,
                audioEndPTS: demuxBufferedAudioEndPTS,
                hasActiveAudio: self.hasActiveAudioOutput,
                didReachEOF: reachedEOF,
                duration: self.mediaDurationSeconds
            )
            let timeElapsed = now - lastBufferedEmitHost >= 0.25
            let deltaChanged = abs(buffered - lastEmittedBufferedSec) >= 0.15
            let largeJump = abs(buffered - lastEmittedBufferedSec) >= 1.0
            if force || (timeElapsed && deltaChanged) || largeJump {
                lastBufferedEmitHost = now
                lastEmittedBufferedSec = buffered
                self.onBufferedTimeUpdate?(buffered)
            }
        }

        if initialSeekSeconds > 0.25 {
            lastEmittedBufferedSec = initialSeekSeconds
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
            let flags = controlLock.withLock { $0 }
            if let seekTarget = flags.pendingSeekSeconds {
                controlLock.withLock { $0.pendingSeekSeconds = nil }
                performSeek(to: seekTarget)
                demuxBufferedVideoEndPTS = nil
                demuxBufferedAudioEndPTS = nil
                lastEmittedBufferedSec = seekTarget
                lastBufferedEmitHost = CACurrentMediaTime()
                onBufferedTimeUpdate?(seekTarget)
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
                    demuxBufferedAudioEndPTS = nil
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
                    emitBufferedProgress(false, false)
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
                    emitBufferedProgress(true, true)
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
            if streamIdx == videoStreamIdx {
                let enqueued = videoPacketQueue.enqueueClone(of: pkt) { [weak self] in
                    guard let self else { return true }
                    return self.isStopped() || self.controlLock.withLock { $0.pendingSeekSeconds != nil }
                }
                if enqueued, let streamsPtr = ctx.pointee.streams, let vSt = streamsPtr[Int(videoStreamIdx)] {
                    let tb = rationalToDouble(vSt.pointee.time_base)
                    let rawTS = pkt.pointee.pts != ffmpegNoPTS ? pkt.pointee.pts : pkt.pointee.dts
                    if rawTS != ffmpegNoPTS && tb > 0 {
                        let pktDur = pkt.pointee.duration > 0 ? Double(pkt.pointee.duration) * tb : 0
                        let pktEnd = Double(rawTS) * tb + pktDur
                        if pktEnd.isFinite && pktEnd >= 0 {
                            demuxBufferedVideoEndPTS = max(demuxBufferedVideoEndPTS ?? pktEnd, pktEnd)
                            emitBufferedProgress(false, false)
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
                                || $0.pendingAudioStreamIndex != nil
                                || $0.pendingAudioCodecSwitchStreamIdx != nil
                        }
                }
                if enqueued, let streamsPtr = ctx.pointee.streams, let aSt = streamsPtr[Int(activeAudioStreamIdx)] {
                    let tb = rationalToDouble(aSt.pointee.time_base)
                    let rawTS = pkt.pointee.pts != ffmpegNoPTS ? pkt.pointee.pts : pkt.pointee.dts
                    if rawTS != ffmpegNoPTS && tb > 0 {
                        let pktDur = pkt.pointee.duration > 0 ? Double(pkt.pointee.duration) * tb : 0
                        let pktEnd = Double(rawTS) * tb + pktDur
                        if pktEnd.isFinite && pktEnd >= 0 {
                            demuxBufferedAudioEndPTS = max(demuxBufferedAudioEndPTS ?? pktEnd, pktEnd)
                            emitBufferedProgress(false, false)
                        }
                    }
                    if flags.isRebuffering {
                        audioQueue.async { [weak self] in
                            self?.tryResumeFromRebufferingIfReady()
                        }
                    }
                }
            } else if streamIdx == activeSubtitleStreamIdx {
                processSubtitlePacket(pkt)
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

        while !isStopped() {
            if controlLock.withLock({ $0.paused || $0.isRebuffering }) && !needsSeekPreviewFrame && videoPacketQueue.currentSerial() == localSerial {
                Thread.sleep(forTimeInterval: 0.015)
                continue
            }
            guard let item = videoPacketQueue.dequeueBlocking(shouldAbort: { [weak self] in
                self?.isStopped() ?? true
            }) else {
                break
            }
            var pktPtr: UnsafeMutablePointer<AVPacket>? = item.packet
            defer {
                if pktPtr != nil { av_packet_free(&pktPtr) }
            }
            if item.serial != localSerial {
                if let vCtx = videoCodecCtx { avcodec_flush_buffers(vCtx) }
                localSerial = item.serial
                needsSeekPreviewFrame = true
            }
            if let pkt = pktPtr {
                let decodedCount = decodeSingleVideoPacket(pkt, frame: frame, packetSerial: localSerial)
                if decodedCount > 0 {
                    needsSeekPreviewFrame = false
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

            if controlLock.withLock({ $0.paused }) && audioPacketQueue.currentSerial() == localSerial {
                Thread.sleep(forTimeInterval: 0.015)
                continue
            }

            guard let item = audioPacketQueue.dequeueBlocking(shouldAbort: { [weak self] in
                self?.isStopped() ?? true
            }) else {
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
                decodeSingleAudioPacket(pkt, frame: frame, packetSerial: localSerial)
            }
        }
    }
}
#endif
