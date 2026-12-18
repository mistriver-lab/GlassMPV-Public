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
    func openVideoCodec(codecPar: UnsafeMutablePointer<AVCodecParameters>) -> Bool {
        guard let codec = avcodec_find_decoder(codecPar.pointee.codec_id),
              let ctx = avcodec_alloc_context3(codec) else {
            return false
        }
        guard avcodec_parameters_to_context(ctx, codecPar) >= 0 else {
            var freeCtx: UnsafeMutablePointer<AVCodecContext>? = ctx
            avcodec_free_context(&freeCtx)
            return false
        }
        var hwRef: UnsafeMutablePointer<AVBufferRef>?
        let hwRet = av_hwdevice_ctx_create(&hwRef, AV_HWDEVICE_TYPE_VIDEOTOOLBOX, nil, nil, 0)
        if hwRet >= 0, let hwRef {
            self.hwDeviceCtx = hwRef
            ctx.pointee.hw_device_ctx = av_buffer_ref(hwRef)
            ctx.pointee.thread_count = 2
            ctx.pointee.get_format = { _, pixFmts in
                guard let pixFmts else { return AV_PIX_FMT_NONE }
                var i = 0
                while pixFmts[i] != AV_PIX_FMT_NONE {
                    if pixFmts[i] == AV_PIX_FMT_VIDEOTOOLBOX {
                        return AV_PIX_FMT_VIDEOTOOLBOX
                    }
                    i += 1
                }
                return pixFmts[0]
            }
        } else {
            ctx.pointee.thread_count = 0
        }
        guard avcodec_open2(ctx, codec, nil) >= 0 else {
            var freeCtx: UnsafeMutablePointer<AVCodecContext>? = ctx
            avcodec_free_context(&freeCtx)
            return false
        }
        self.videoCodecCtx = ctx
        onLog?("[ffmpeg][vdec] 视频解码器就绪 (\(hwRef != nil ? "VideoToolbox硬解优先" : "软解")): \(avcodec_get_name(codecPar.pointee.codec_id).map { String(cString: $0) } ?? "unknown")")
        return true
    }

    func reopenVideoCodec() -> Bool {
        if videoCodecCtx != nil { avcodec_free_context(&videoCodecCtx) }
        if hwDeviceCtx != nil { av_buffer_unref(&hwDeviceCtx) }
        guard let streamsPtr = fmtCtx?.pointee.streams, Int(videoStreamIdx) >= 0,
              let vSt = streamsPtr[Int(videoStreamIdx)], let vPar = vSt.pointee.codecpar else { return false }
        return openVideoCodec(codecPar: vPar)
    }

    func openAudioCodec(streamIndex: Int32) -> Bool {
        resetAudioCodecContextOnly()
        guard let streamsPtr = fmtCtx?.pointee.streams,
              let st = streamsPtr[Int(streamIndex)],
              let par = st.pointee.codecpar,
              let codec = avcodec_find_decoder(par.pointee.codec_id),
              let ctx = avcodec_alloc_context3(codec) else {
            return false
        }
        guard avcodec_parameters_to_context(ctx, par) >= 0,
              avcodec_open2(ctx, codec, nil) >= 0 else {
            var freeCtx: UnsafeMutablePointer<AVCodecContext>? = ctx
            avcodec_free_context(&freeCtx)
            return false
        }
        self.audioCodecCtx = ctx
        self.activeAudioStreamIdx = streamIndex
        self.hasActiveAudioOutput = true
        return true
    }

    func resetAudioCodecContextOnly() {
        if swrCtx != nil {
            swr_free(&swrCtx)
            swrCtx = nil
        }
        swrInSampleRate = 0
        swrInChannels = 0
        swrInFormat = AV_SAMPLE_FMT_NONE
        if audioCodecCtx != nil {
            avcodec_free_context(&audioCodecCtx)
        }
    }

    func closeAudioCodec() {
        resetAudioCodecContextOnly()
        activeAudioStreamIdx = -1
        hasActiveAudioOutput = false
    }

    func switchAudioStream(toOptionIndex optionIndex: Int) {
        guard optionIndex >= 0, optionIndex < audioStreamIndices.count else { return }
        let targetStream = audioStreamIndices[optionIndex]
        guard targetStream != activeAudioStreamIdx else { return }
        audioCoalescer.reset()
        flushAudioPlayer()
        _ = openAudioCodec(streamIndex: targetStream)
        updateStreamDiscardFlags()
        onLog?("[ffmpeg][audio] 切换音轨 -> stream #\(targetStream)")
    }

    func updateStreamDiscardFlags() {
        guard let ctx = fmtCtx, let streamsPtr = ctx.pointee.streams else { return }
        let count = Int(ctx.pointee.nb_streams)
        for i in 0..<count {
            guard let st = streamsPtr[i] else { continue }
            let idx = Int32(i)
            let keep = (idx == videoStreamIdx || idx == activeAudioStreamIdx || subtitleStreamIndices.contains(idx))
            st.pointee.discard = keep ? AVDISCARD_DEFAULT : AVDISCARD_ALL
        }
    }

    func switchSubtitleStream(toStreamIndex streamIndex: Int32) {
        closeSubtitleCodec()
        guard subtitleStreamIndices.contains(streamIndex),
              let streamsPtr = fmtCtx?.pointee.streams,
              let st = streamsPtr[Int(streamIndex)],
              let par = st.pointee.codecpar,
              let codec = avcodec_find_decoder(par.pointee.codec_id),
              let ctx = avcodec_alloc_context3(codec) else {
            return
        }
        guard avcodec_parameters_to_context(ctx, par) >= 0 else {
            var freeCtx: UnsafeMutablePointer<AVCodecContext>? = ctx
            avcodec_free_context(&freeCtx)
            return
        }
        ctx.pointee.pkt_timebase = st.pointee.time_base
        guard avcodec_open2(ctx, codec, nil) >= 0 else {
            var freeCtx: UnsafeMutablePointer<AVCodecContext>? = ctx
            avcodec_free_context(&freeCtx)
            return
        }
        subtitleCodecCtx = ctx
        activeSubtitleStreamIdx = streamIndex
        updateStreamDiscardFlags()
        let replayGen = controlLock.withLock { $0.subtitleGeneration }
        let cachedPackets = subtitlePacketCache.snapshotPackets(for: streamIndex)
        for pkt in cachedPackets {
            if !isStopped(), controlLock.withLock({ $0.subtitleGeneration }) == replayGen {
                processSubtitlePacket(pkt)
            }
            var tmp: UnsafeMutablePointer<AVPacket>? = pkt
            av_packet_free(&tmp)
        }
        let codecName = avcodec_get_name(par.pointee.codec_id).map { String(cString: $0) } ?? "unknown"
        let isBmp = isBitmapSubtitleCodec(par.pointee.codec_id)
        onLog?("[ffmpeg][sub] 启用内封字幕流 #\(streamIndex) (codec=\(codecName), bitmap=\(isBmp), tb=\(st.pointee.time_base.num)/\(st.pointee.time_base.den)，已回放缓存 \(cachedPackets.count) 包)")
    }

    func closeSubtitleCodec() {
        if subtitleCodecCtx != nil {
            avcodec_free_context(&subtitleCodecCtx)
        }
        activeSubtitleStreamIdx = -1
        updateStreamDiscardFlags()
    }

    @discardableResult
    func decodeSingleVideoPacket(
        _ pkt: UnsafeMutablePointer<AVPacket>,
        frame: UnsafeMutablePointer<AVFrame>,
        packetSerial: UInt64,
        seekGeneration: UInt64
    ) -> (emitted: Int, errorCode: Int32) {
        guard let vCtx = videoCodecCtx,
              let streamsPtr = fmtCtx?.pointee.streams,
              let vStream = streamsPtr[Int(videoStreamIdx)] else { return (0, 0) }
        let sendRet = avcodec_send_packet(vCtx, pkt)
        guard sendRet >= 0 else { return (0, sendRet == ffmpegEAGAIN ? 0 : sendRet) }
        let tb = rationalToDouble(vStream.pointee.time_base)
        var emittedFrames = 0
        var lastErr: Int32 = 0
        while !isStopped()
                && videoPacketQueue.currentSerial() == packetSerial
                && controlLock.withLock({ $0.requestedSeekGeneration == seekGeneration && $0.committedSeekGeneration == seekGeneration }) {
            let recvRet = avcodec_receive_frame(vCtx, frame)
            if recvRet == ffmpegEAGAIN || recvRet == ffmpegEOF { break }
            if recvRet < 0 { lastErr = recvRet; break }
            let rawTS = frame.pointee.best_effort_timestamp != ffmpegNoPTS
                ? frame.pointee.best_effort_timestamp
                : frame.pointee.pts
            let pts = rawTS != ffmpegNoPTS ? max(0, Double(rawTS) * tb) : clockState.currentClockSeconds()
            if shouldDiscardVideoFrameForSeekPreroll(pts: pts) {
                av_frame_unref(frame)
                continue
            }

            if let pixelBuffer = extractOrConvertPixelBuffer(from: frame) {
                propagateStreamColorAttachmentsIfNeeded(on: pixelBuffer)
                let stillCurrent = controlLock.withLock { f -> Bool in
                    guard f.requestedSeekGeneration == seekGeneration,
                          f.committedSeekGeneration == seekGeneration else { return false }
                    if f.firstReadyVideoPTS == nil { f.firstReadyVideoPTS = pts }
                    f.lastDecodedVideoPTS = pts
                    return true
                }
                guard stillCurrent else { av_frame_unref(frame); break }
                anchorClockIfNeeded(at: pts)
                hasReportedFirstFrame = true
                emittedFrames += 1
                incrementDecodedVideoFrames()
                onVideoFrame?(pts, RemoteSendablePixelBuffer(buffer: pixelBuffer), seekGeneration)

                while !isStopped() && videoPacketQueue.currentSerial() == packetSerial {
                    let st = controlLock.withLock {
                        (paused: $0.paused, valid: $0.requestedSeekGeneration == seekGeneration && $0.committedSeekGeneration == seekGeneration, speed: max(1.0, $0.speed))
                    }
                    if st.paused || !st.valid { break }
                    let canQueueMore = canAcceptMoreVideoFrames?() ?? true
                    let clockNow = clockState.currentClockSeconds()
                    if canQueueMore && (pts - clockNow <= 0.30 * st.speed) { break }
                    Thread.sleep(forTimeInterval: 0.004)
                }
            }
            av_frame_unref(frame)
        }
        return (emittedFrames, emittedFrames > 0 ? 0 : lastErr)
    }

    func extractOrConvertPixelBuffer(from frame: UnsafeMutablePointer<AVFrame>) -> CVPixelBuffer? {
        if frame.pointee.format == AV_PIX_FMT_VIDEOTOOLBOX.rawValue,
           let rawPixPtr = frame.pointee.data.3 {
            let pb = Unmanaged<CVPixelBuffer>.fromOpaque(UnsafeRawPointer(rawPixPtr)).takeUnretainedValue()
            return pb
        }
        let w = Int(frame.pointee.width)
        let h = Int(frame.pointee.height)
        guard w >= 2, h >= 2 else { return nil }
        let srcFmt = AVPixelFormat(rawValue: frame.pointee.format)
        if swsCtx == nil || swsWidth != w || swsHeight != h || swsSrcFmt != srcFmt {
            if swsCtx != nil {
                sws_freeContext(swsCtx)
                swsCtx = nil
            }
            swsCtx = sws_getContext(
                Int32(w), Int32(h), srcFmt,
                Int32(w), Int32(h), AV_PIX_FMT_NV12,
                Int32(2), /* SWS_BILINEAR */ nil, nil, nil
            )
            swsWidth = w
            swsHeight = h
            swsSrcFmt = srcFmt
        }
        guard let swsCtx, let pb = createNV12Buffer(width: w, height: h) else { return nil }
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        guard let yBase = CVPixelBufferGetBaseAddressOfPlane(pb, 0),
              let uvBase = CVPixelBufferGetBaseAddressOfPlane(pb, 1) else {
            return nil
        }
        let yStride = Int32(CVPixelBufferGetBytesPerRowOfPlane(pb, 0))
        let uvStride = Int32(CVPixelBufferGetBytesPerRowOfPlane(pb, 1))
        let srcPtrs: [UnsafePointer<UInt8>?] = (0..<4).map { idx in
            frame.pointee.extended_data.flatMap { UnsafePointer($0[idx]) }
        }
        let ls = frame.pointee.linesize
        let srcStrides: [Int32] = [ls.0, ls.1, ls.2, ls.3]
        var dstPtrs: [UnsafeMutablePointer<UInt8>?] = [
            yBase.assumingMemoryBound(to: UInt8.self),
            uvBase.assumingMemoryBound(to: UInt8.self)
        ]
        let dstStrides: [Int32] = [yStride, uvStride]
        let scaled = sws_scale(swsCtx, srcPtrs, srcStrides, 0, Int32(h), &dstPtrs, dstStrides)
        return scaled > 0 ? pb : nil
    }

    func createNV12Buffer(width: Int, height: Int) -> CVPixelBuffer? {
        if swPixelPool == nil || swPixelPoolWidth != width || swPixelPoolHeight != height {
            swPixelPool = nil
            let poolAttrs: [String: Any] = [
                kCVPixelBufferPoolMinimumBufferCountKey as String: 4,
                kCVPixelBufferPoolMaximumBufferAgeKey as String: 3.0
            ]
            let bufAttrs: [String: Any] = [
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferPixelFormatTypeKey as String: NSNumber(value: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange),
                kCVPixelBufferIOSurfacePropertiesKey as String: [:],
                kCVPixelBufferMetalCompatibilityKey as String: true
            ]
            var pool: CVPixelBufferPool?
            if CVPixelBufferPoolCreate(kCFAllocatorDefault, poolAttrs as CFDictionary, bufAttrs as CFDictionary, &pool) == kCVReturnSuccess {
                swPixelPool = pool
                swPixelPoolWidth = width
                swPixelPoolHeight = height
            }
        }
        guard let pool = swPixelPool else { return nil }
        var out: CVPixelBuffer?
        let st = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &out)
        return st == kCVReturnSuccess ? out : nil
    }

    func propagateStreamColorAttachmentsIfNeeded(on buffer: CVPixelBuffer) {
        if CVBufferCopyAttachment(buffer, kCVImageBufferColorPrimariesKey, nil) == nil {
            let primaries: CFString = (streamColorPrimaries == Int32(AVCOL_PRI_BT2020.rawValue))
                ? kCVImageBufferColorPrimaries_ITU_R_2020
                : kCVImageBufferColorPrimaries_ITU_R_709_2
            CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, primaries, .shouldPropagate)
        }
        if CVBufferCopyAttachment(buffer, kCVImageBufferTransferFunctionKey, nil) == nil {
            let tf: CFString
            if streamColorTRC == Int32(AVCOL_TRC_SMPTE2084.rawValue) {
                tf = kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ
            } else if streamColorTRC == Int32(AVCOL_TRC_ARIB_STD_B67.rawValue) {
                tf = kCVImageBufferTransferFunction_ITU_R_2100_HLG
            } else {
                tf = kCVImageBufferTransferFunction_ITU_R_709_2
            }
            CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, tf, .shouldPropagate)
        }
        if CVBufferCopyAttachment(buffer, kCVImageBufferYCbCrMatrixKey, nil) == nil {
            let matrix: CFString = (streamColorSpace == Int32(AVCOL_SPC_BT2020_NCL.rawValue))
                ? kCVImageBufferYCbCrMatrix_ITU_R_2020
                : kCVImageBufferYCbCrMatrix_ITU_R_709_2
            CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, matrix, .shouldPropagate)
        }
    }

    func decodeSingleAudioPacket(
        _ pkt: UnsafeMutablePointer<AVPacket>,
        frame: UnsafeMutablePointer<AVFrame>,
        packetSerial: UInt64,
        seekGeneration: UInt64
    ) {
        guard let aCtx = audioCodecCtx,
              let streamsPtr = fmtCtx?.pointee.streams,
              let aStream = streamsPtr[Int(activeAudioStreamIdx)] else { return }
        guard avcodec_send_packet(aCtx, pkt) >= 0 else { return }
        let tb = rationalToDouble(aStream.pointee.time_base)

        while !isStopped()
                && audioPacketQueue.currentSerial() == packetSerial
                && controlLock.withLock({ $0.requestedSeekGeneration == seekGeneration && $0.committedSeekGeneration == seekGeneration }) {
            let recvRet = avcodec_receive_frame(aCtx, frame)
            if recvRet == ffmpegEAGAIN || recvRet == ffmpegEOF || recvRet < 0 {
                break
            }
            let sampleRate = max(8000, frame.pointee.sample_rate > 0 ? frame.pointee.sample_rate : aCtx.pointee.sample_rate)
            let chCount = max(1, frame.pointee.ch_layout.nb_channels)
            let inFmt = AVSampleFormat(rawValue: frame.pointee.format)
            if swrCtx == nil || swrInSampleRate != sampleRate || swrInChannels != chCount || swrInFormat != inFmt {
                if swrCtx != nil { swr_free(&swrCtx); swrCtx = nil }
                var outLayout = AVChannelLayout()
                av_channel_layout_default(&outLayout, 2)
                var inLayout = frame.pointee.ch_layout
                if inLayout.nb_channels <= 0 {
                    av_channel_layout_default(&inLayout, chCount)
                }
                var newSwr: OpaquePointer?
                let st = swr_alloc_set_opts2(
                    &newSwr,
                    &outLayout, AV_SAMPLE_FMT_FLTP, 48_000,
                    &inLayout, inFmt, sampleRate,
                    0, nil
                )
                av_channel_layout_uninit(&outLayout)
                if st >= 0, let newSwr, swr_init(newSwr) >= 0 {
                    swrCtx = newSwr
                    swrInSampleRate = sampleRate
                    swrInChannels = chCount
                    swrInFormat = inFmt
                }
            }

            if let swrCtx {
                let delay = swr_get_delay(swrCtx, Int64(sampleRate))
                let outSamples = Int(av_rescale_rnd(delay + Int64(frame.pointee.nb_samples), 48_000, Int64(sampleRate), AV_ROUND_UP))
                if outSamples > 0 {
                    if swrScratchLeft.count < outSamples {
                        swrScratchLeft = [Float](repeating: 0, count: outSamples)
                        swrScratchRight = [Float](repeating: 0, count: outSamples)
                    }
                    let converted: Int32 = swrScratchLeft.withUnsafeMutableBufferPointer { lBuf in
                        swrScratchRight.withUnsafeMutableBufferPointer { rBuf in
                            var outPlanes: [UnsafeMutablePointer<UInt8>?] = [
                                UnsafeMutableRawPointer(lBuf.baseAddress)?.assumingMemoryBound(to: UInt8.self),
                                UnsafeMutableRawPointer(rBuf.baseAddress)?.assumingMemoryBound(to: UInt8.self)
                            ]
                            let planeCount = max(1, Int(av_sample_fmt_is_planar(inFmt) != 0 ? chCount : 1))
                            let inPlanes: [UnsafePointer<UInt8>?] = (0..<min(8, planeCount)).map { idx in
                                frame.pointee.extended_data.flatMap { UnsafePointer($0[idx]) }
                            }
                            return swr_convert(swrCtx, &outPlanes, Int32(outSamples), inPlanes, frame.pointee.nb_samples)
                        }
                    }
                    if converted > 0 {
                        let rawTS = frame.pointee.best_effort_timestamp != ffmpegNoPTS ? frame.pointee.best_effort_timestamp : frame.pointee.pts
                        let audioPTS = rawTS != ffmpegNoPTS ? max(0, Double(rawTS) * tb) : clockState.currentClockSeconds()
                        let chunks = swrScratchLeft.withUnsafeBufferPointer { lBuf in
                            swrScratchRight.withUnsafeBufferPointer { rBuf in
                                guard let lBase = lBuf.baseAddress, let rBase = rBuf.baseAddress else { return [FFmpegAudioPCMChunk]() }
                                return audioCoalescer.append(left: lBase, right: rBase, count: Int(converted), pts: audioPTS)
                            }
                        }
                        for chunk in chunks {
                            if shouldDiscardAudioChunkForSeekPreroll(startPTS: chunk.startPTS) { continue }
                            let dec = controlLock.withLock { f -> (valid: Bool, allowAnchor: Bool) in
                                guard f.requestedSeekGeneration == seekGeneration, f.committedSeekGeneration == seekGeneration else { return (false, false) }
                                if f.firstReadyAudioPTS == nil { f.firstReadyAudioPTS = chunk.startPTS }
                                return (true, !f.awaitingInitialVideoReady)
                            }
                            guard dec.valid else { break }
                            if dec.allowAnchor { anchorClockIfNeeded(at: chunk.startPTS) }
                            while !isStopped() && audioPacketQueue.currentSerial() == packetSerial {
                                let state = controlLock.withLock {
                                    (valid: $0.requestedSeekGeneration == seekGeneration && $0.committedSeekGeneration == seekGeneration,
                                     samples: $0.queuedAudioSamples, videoPTS: $0.lastDecodedVideoPTS,
                                     isRebuffering: $0.isRebuffering, rebufferCount: $0.rebufferCount)
                                }
                                guard state.valid else { break }
                                let targetMinSamples = state.isRebuffering ? FFmpegRebufferGate.resumeAudioThreshold(forStallCount: state.rebufferCount) : 0
                                if !FFmpegBackpressurePolicy.shouldThrottleAudioDecode(
                                    queuedAudioSamples: state.samples, lastVideoPTS: state.videoPTS,
                                    clockPTS: clockState.currentClockSeconds(), targetMinimumSamples: targetMinSamples
                                ) { break }
                                Thread.sleep(forTimeInterval: 0.005)
                            }
                            guard !isStopped() && audioPacketQueue.currentSerial() == packetSerial else { break }
                            let gen = controlLock.withLock { f -> UInt64? in
                                guard f.requestedSeekGeneration == seekGeneration, f.committedSeekGeneration == seekGeneration else { return nil }
                                f.queuedAudioSamples += chunk.frameCount
                                return f.audioGeneration
                            }
                            guard let gen else { break }
                            audioQueue.async { [weak self] in self?.scheduleAudioChunk(chunk, generation: gen) }
                        }
                    }
                }
            }
            av_frame_unref(frame)
        }
    }

    func processSubtitlePacket(_ pkt: UnsafeMutablePointer<AVPacket>) {
        guard let sCtx = subtitleCodecCtx,
              let streamsPtr = fmtCtx?.pointee.streams,
              let sStream = streamsPtr[Int(activeSubtitleStreamIdx)] else { return }
        var sub = AVSubtitle()
        sub.pts = ffmpegNoPTS
        var gotSub: Int32 = 0
        let ret = avcodec_decode_subtitle2(sCtx, &sub, &gotSub, pkt)
        guard ret >= 0, gotSub != 0 else { return }
        defer { avsubtitle_free(&sub) }

        let tb = rationalToDouble(sStream.pointee.time_base)
        let isBmp = isBitmapSubtitleCodec(sCtx.pointee.codec_id)
        let timing = FFmpegSubtitleTimingPolicy.resolveTiming(
            subPTS: sub.pts,
            pktPTS: pkt.pointee.pts,
            pktDTS: pkt.pointee.dts,
            noPTSValue: ffmpegNoPTS,
            timeBase: tb,
            avTimeBase: Double(AV_TIME_BASE),
            fallbackClockSeconds: clockState.currentClockSeconds(),
            startDisplayTimeMs: sub.start_display_time,
            endDisplayTimeMs: sub.end_display_time,
            pktDuration: pkt.pointee.duration,
            isBitmapCodec: isBmp
        )
        let startTime = timing.startTime
        let expiresAt = timing.expiresAt

        let emitGen = controlLock.withLock { $0.subtitleGeneration }
        let count = Int(sub.num_rects)
        if count == 0 {
            if isBmp {
                onSubtitleBitmap?(FFmpegSubtitleBitmapFrame.clearMarker(atPTS: startTime), emitGen)
            }
            return
        }

        let subEncoding = controlLock.withLock { $0.subtitleEncoding }
        var lines: [String] = []
        var bitmaps: [FFmpegSubtitleBitmapFrame] = []
        for idx in 0..<count {
            guard let rect = sub.rects?[idx]?.pointee else { continue }
            if rect.type == SUBTITLE_ASS, let assPtr = rect.ass {
                let raw = Self.decodeFFmpegSubtitleCString(assPtr, encoding: subEncoding)
                let cleaned = extractDialogueTextFromFFmpegASS(raw)
                if !cleaned.isEmpty {
                    lines.append(contentsOf: cleaned.split(separator: "\n").map(String.init))
                }
            } else if rect.type == SUBTITLE_TEXT, let txtPtr = rect.text {
                let raw = Self.decodeFFmpegSubtitleCString(txtPtr, encoding: subEncoding)
                let cleaned = SubtitleParser.cleanFormattedText(raw)
                if !cleaned.isEmpty {
                    lines.append(contentsOf: cleaned.split(separator: "\n").map(String.init))
                }
            } else if rect.type == SUBTITLE_BITMAP,
                      let bitmapFrame = extractBitmapSubtitleFrame(
                          rect: rect,
                          canvasWidth: Int(sCtx.pointee.width),
                          canvasHeight: Int(sCtx.pointee.height),
                          startTime: startTime,
                          expiresAt: expiresAt
                      ) {
                bitmaps.append(bitmapFrame)
            }
        }
        if !lines.isEmpty {
            onSubtitleLines?(lines, startTime, expiresAt, emitGen)
        }
        if let mergedBitmap = FFmpegSubtitleBitmapFrame.merged(bitmaps) {
            onSubtitleBitmap?(mergedBitmap, emitGen)
        }
    }

    func extractBitmapSubtitleFrame(
        rect: AVSubtitleRect,
        canvasWidth: Int,
        canvasHeight: Int,
        startTime: Double,
        expiresAt: Double
    ) -> FFmpegSubtitleBitmapFrame? {
        let rw = Int(rect.w)
        let rh = Int(rect.h)
        let stride = Int(rect.linesize.0)
        guard rw > 0, rh > 0, rw <= 4096, rh <= 4096, stride >= rw,
              let pxBase = rect.data.0,
              let palBase = rect.data.1 else {
            return nil
        }
        let palPtr = UnsafeRawPointer(palBase).assumingMemoryBound(to: UInt32.self)
        let maxColors = max(1, Int(rect.nb_colors))
        var rgba = Data(count: rw * rh * 4)
        rgba.withUnsafeMutableBytes { dstRaw in
            guard let dst = dstRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            for row in 0..<rh {
                let srcRow = pxBase.advanced(by: row * stride)
                let dstRow = dst.advanced(by: row * rw * 4)
                for col in 0..<rw {
                    let palIdx = min(Int(srcRow[col]), maxColors - 1)
                    let argb = palPtr[palIdx]
                    let off = col * 4
                    dstRow[off] = UInt8((argb >> 16) & 0xFF)
                    dstRow[off + 1] = UInt8((argb >> 8) & 0xFF)
                    dstRow[off + 2] = UInt8(argb & 0xFF)
                    dstRow[off + 3] = UInt8((argb >> 24) & 0xFF)
                }
            }
        }
        return FFmpegSubtitleBitmapFrame(
            rgbaData: rgba,
            width: rw,
            height: rh,
            x: Int(rect.x),
            y: Int(rect.y),
            canvasWidth: max(canvasWidth > 0 ? canvasWidth : 1920, Int(rect.x) + rw),
            canvasHeight: max(canvasHeight > 0 ? canvasHeight : 1080, Int(rect.y) + rh),
            startTime: startTime,
            expiresAt: expiresAt
        )
    }

    static func decodeFFmpegSubtitleCString(_ ptr: UnsafePointer<CChar>, encoding: SubtitleTextEncodingOption = .auto) -> String {
        let len = strlen(ptr)
        guard len > 0 else { return "" }
        let data = Data(bytes: ptr, count: len)
        return encoding.decode(data)
    }

    func extractDialogueTextFromFFmpegASS(_ raw: String) -> String {
        SubtitleParser.extractFFmpegASSDialogueText(raw)
    }

    func metadataValue(for key: String, in dict: OpaquePointer?) -> String? {
        guard let dict else { return nil }
        return key.withCString { cKey in
            guard let entry = av_dict_get(dict, cKey, nil, 0),
                  let valPtr = entry.pointee.value else {
                return nil
            }
            return String(cString: valPtr).trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    func isBitmapSubtitleCodec(_ codecID: AVCodecID) -> Bool {
        switch codecID {
        case AV_CODEC_ID_HDMV_PGS_SUBTITLE, AV_CODEC_ID_DVD_SUBTITLE, AV_CODEC_ID_DVB_SUBTITLE:
            return true
        default:
            return false
        }
    }

    func isSupportedSubtitleCodec(_ codecID: AVCodecID) -> Bool {
        if isBitmapSubtitleCodec(codecID) {
            return true
        }
        switch codecID {
        case AV_CODEC_ID_ASS, AV_CODEC_ID_SSA, AV_CODEC_ID_SUBRIP, AV_CODEC_ID_TEXT, AV_CODEC_ID_WEBVTT, AV_CODEC_ID_MOV_TEXT, AV_CODEC_ID_SRT:
            return true
        default:
            return false
        }
    }

    func selectBestAudioOptionIndex(in ctx: UnsafeMutablePointer<AVFormatContext>) -> Int? {
        let bestIdx = av_find_best_stream(ctx, AVMEDIA_TYPE_AUDIO, -1, -1, nil, 0)
        if bestIdx >= 0, let pos = audioStreamIndices.firstIndex(of: bestIdx) {
            return pos
        }
        return nil
    }

    func teardownResources() {
        audioQueue.sync {
            stopAudioEngine()
        }
        closeSubtitleCodec()
        subtitlePacketCache.flush()
        closeAudioCodec()
        if swsCtx != nil {
            sws_freeContext(swsCtx)
            swsCtx = nil
        }
        swPixelPool = nil
        if videoCodecCtx != nil {
            avcodec_free_context(&videoCodecCtx)
        }
        if hwDeviceCtx != nil {
            av_buffer_unref(&hwDeviceCtx)
        }
        if fmtCtx != nil {
            avformat_close_input(&fmtCtx)
        }
    }
}
#endif
