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
        var lastPerfLogHost = CACurrentMediaTime()
        var lastPerfDecodedFrames = snapshotDecodedVideoFrames()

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
                Thread.sleep(forTimeInterval: 0.015)
                continue
            }

            guard let ctx = fmtCtx else { break }
            let readRet = av_read_frame(ctx, pkt)
            if readRet < 0 {
                if readRet == ffmpegEOF {
                    didReachEOF = true
                } else if !isStopped() {
                    onLog?("[ffmpeg][warn] 读取数据包结束/异常 (code=\(readRet))")
                }
                break
            }

            let streamIdx = pkt.pointee.stream_index
            if streamIdx == videoStreamIdx {
                _ = videoPacketQueue.enqueueClone(of: pkt) { [weak self] in
                    guard let self else { return true }
                    return self.isStopped() || self.controlLock.withLock { $0.pendingSeekSeconds != nil }
                }
            } else if streamIdx == activeAudioStreamIdx {
                _ = audioPacketQueue.enqueueClone(of: pkt) { [weak self] in
                    guard let self else { return true }
                    return self.isStopped()
                        || self.controlLock.withLock { $0.pendingSeekSeconds != nil || $0.pendingAudioCodecSwitchStreamIdx != nil }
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
            if controlLock.withLock({ $0.paused }) && !needsSeekPreviewFrame && videoPacketQueue.currentSerial() == localSerial {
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
