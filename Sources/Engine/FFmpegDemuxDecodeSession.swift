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

let ffmpegNoPTS: Int64 = Int64.min
let ffmpegEAGAIN: Int32 = -Int32(EAGAIN)
// AVERROR_EOF = -MKTAG('E', 'O', 'F', ' ')
let ffmpegEOF: Int32 = -Int32(0x2046_4F45)

func rationalToDouble(_ r: AVRational) -> Double {
    r.den > 0 ? Double(r.num) / Double(r.den) : 0
}
#endif

struct FFmpegMediaMetadata: Sendable {
    let width: Int
    let height: Int
    let fps: Double
    let duration: Double
    let videoCodecName: String
    let isHDR: Bool
    let isTenBit: Bool
    let transferName: String
    let colorMatrixName: String
    let audioTracks: [AudioTrackOption]
    let subtitleTracks: [SubtitleTrackOption]
    let activeAudioTrackIndex: Int?
    let activeSubtitleTrackIndex: Int?
}

final class FFmpegInterruptBox: @unchecked Sendable {
    private let cancelledLock = OSAllocatedUnfairLock(initialState: false)

    func setCancelled(_ value: Bool) {
        cancelledLock.withLock { $0 = value }
    }

    func isCancelled() -> Bool {
        cancelledLock.withLock { $0 }
    }
}

final class FFmpegClockStateBox: @unchecked Sendable {
    struct State {
        var isPaused: Bool = true
        var isAudioStarved: Bool = false
        var rate: Double = 1.0
        var anchorMediaPTS: Double = 0
        var anchorHostTime: Double = 0
        var duration: Double = 0
    }

    private let stateLock = OSAllocatedUnfairLock(initialState: State())

    func reset(pts: Double, isPaused: Bool, rate: Double, duration: Double? = nil) {
        let now = CACurrentMediaTime()
        stateLock.withLock { s in
            s.anchorMediaPTS = max(0, pts.isFinite ? pts : 0)
            s.anchorHostTime = now
            s.isPaused = isPaused
            s.isAudioStarved = false
            s.rate = max(0.25, min(3.0, rate))
            if let duration {
                s.duration = max(0, duration)
            }
        }
    }

    func setPaused(_ paused: Bool) {
        let now = CACurrentMediaTime()
        stateLock.withLock { s in
            guard s.isPaused != paused else { return }
            if paused && !s.isAudioStarved {
                let elapsed = max(0, now - s.anchorHostTime) * s.rate
                s.anchorMediaPTS = max(0, s.anchorMediaPTS + elapsed)
            }
            s.anchorHostTime = now
            s.isPaused = paused
        }
    }

    func setAudioStarved(_ starved: Bool, atPTS pinnedPTS: Double? = nil) {
        let now = CACurrentMediaTime()
        stateLock.withLock { s in
            if starved {
                if !s.isAudioStarved {
                    if let pinnedPTS, pinnedPTS.isFinite, pinnedPTS >= 0 {
                        s.anchorMediaPTS = pinnedPTS
                    } else if !s.isPaused {
                        let elapsed = max(0, now - s.anchorHostTime) * s.rate
                        s.anchorMediaPTS = max(0, s.anchorMediaPTS + elapsed)
                    }
                    s.anchorHostTime = now
                    s.isAudioStarved = true
                }
            } else if s.isAudioStarved {
                s.anchorHostTime = now
                s.isAudioStarved = false
            }
        }
    }

    func setRate(_ newRate: Double) {
        let now = CACurrentMediaTime()
        let clamped = max(0.25, min(3.0, newRate))
        stateLock.withLock { s in
            if !s.isPaused && !s.isAudioStarved {
                let elapsed = max(0, now - s.anchorHostTime) * s.rate
                s.anchorMediaPTS = max(0, s.anchorMediaPTS + elapsed)
            }
            s.anchorHostTime = now
            s.rate = clamped
        }
    }

    func nudgeTowardAudioPTS(_ audioPTS: Double) {
        let now = CACurrentMediaTime()
        stateLock.withLock { s in
            guard !s.isPaused, audioPTS.isFinite else { return }
            let predicted = s.isAudioStarved
                ? s.anchorMediaPTS
                : s.anchorMediaPTS + max(0, now - s.anchorHostTime) * s.rate
            let diff = audioPTS - predicted
            if abs(diff) > 0.08 {
                s.anchorMediaPTS = audioPTS
                s.anchorHostTime = now
            } else if abs(diff) > 0.015 {
                s.anchorMediaPTS = predicted + diff * 0.25
                s.anchorHostTime = now
            }
        }
    }

    func currentClockSeconds() -> Double {
        let now = CACurrentMediaTime()
        return stateLock.withLock { s in
            let raw: Double
            if s.isPaused || s.isAudioStarved {
                raw = s.anchorMediaPTS
            } else {
                raw = s.anchorMediaPTS + max(0, now - s.anchorHostTime) * s.rate
            }
            if s.duration > 0 {
                return min(s.duration, max(0, raw))
            }
            return max(0, raw)
        }
    }
}

final class FFmpegDemuxDecodeSession: @unchecked Sendable {
    static func runtimeLibraryVersions() -> String {
#if canImport(FFmpegKit)
        return "avformat=\(avformat_version()),avcodec=\(avcodec_version()),avutil=\(avutil_version())"
#else
        return "unavailable"
#endif
    }

    private let url: URL
    private let headers: [String: String]
    let initialSeekSeconds: Double
    let initialPaused: Bool
    private let initialSpeed: Double

    let decodeQueue = DispatchQueue(label: "com.glassmpv.ffmpeg.demux", qos: .userInitiated)
    let videoDecodeQueue = DispatchQueue(label: "com.glassmpv.ffmpeg.vdec", qos: .userInitiated)
    let audioDecodeQueue = DispatchQueue(label: "com.glassmpv.ffmpeg.adec", qos: .userInteractive)
    let audioQueue = DispatchQueue(label: "com.glassmpv.ffmpeg.audio", qos: .userInteractive)
    let interruptBox = FFmpegInterruptBox()
    let clockState = FFmpegClockStateBox()
    let controlLock = OSAllocatedUnfairLock(initialState: ControlFlags())

    struct ControlFlags {
        var stopped: Bool = false
        var paused: Bool = true
        var isRebuffering: Bool = false
        var memoryWarningPausedCaching: Bool = false
        var pendingSeekSeconds: Double?
        var pendingAudioStreamIndex: Int?
        var pendingAudioCodecSwitchStreamIdx: Int32?
        var pendingSubtitleStreamIndex: Int?
        var disableSubtitleStream: Bool = false
        var queuedAudioSamples: Int = 0
        var audioGeneration: UInt64 = 0
        var isClockAnchored: Bool = false
        var decodedVideoFrames: Int = 0
        var speed: Double = 1.0
    }

    var onReady: (@Sendable (FFmpegMediaMetadata) -> Void)?
    var onVideoFrame: (@Sendable (_ pts: Double, _ box: RemoteSendablePixelBuffer) -> Void)?
    var canAcceptMoreVideoFrames: (@Sendable () -> Bool)?
    var onSubtitleLines: (@Sendable (_ lines: [String], _ startTime: Double, _ expiresAt: Double) -> Void)?
    var onSubtitleBitmap: (@Sendable (_ bitmap: FFmpegSubtitleBitmapFrame?) -> Void)?
    var onError: (@Sendable (String) -> Void)?
    var onLog: (@Sendable (String) -> Void)?
    var onEndOfStream: (@Sendable () -> Void)?
    var onBufferedTimeUpdate: (@Sendable (Double) -> Void)?
    var onBufferingStateChanged: (@Sendable (Bool) -> Void)?

    var audioEngine: AVAudioEngine?
    var audioPlayerNode: AVAudioPlayerNode?
    var audioTimePitch: AVAudioUnitTimePitch?
    var audioOutputFormat: AVAudioFormat?
    var isAudioEngineStarted = false
    var audioCoalescer = FFmpegAudioPCMCoalescer()
    var swrScratchLeft: [Float] = []
    var swrScratchRight: [Float] = []
    var lastDecodedVideoPTS: Double = -1

#if canImport(FFmpegKit)
    static let networkInitOnce: Void = {
        avformat_network_init()
    }()
    private static let queueBudget = FFmpegPacketQueueBudget.recommended()
    static let pauseMemoryCeilingMB = FFmpegPacketQueueBudget.pauseCacheMemoryCeilingMB()
    let videoPacketQueue = FFmpegPacketQueue(maxCount: queueBudget.videoMaxCount, maxBytes: queueBudget.videoMaxBytes)
    let audioPacketQueue = FFmpegPacketQueue(maxCount: queueBudget.audioMaxCount, maxBytes: queueBudget.audioMaxBytes)
    var fmtCtx: UnsafeMutablePointer<AVFormatContext>?
    var videoCodecCtx: UnsafeMutablePointer<AVCodecContext>?
    var audioCodecCtx: UnsafeMutablePointer<AVCodecContext>?
    var subtitleCodecCtx: UnsafeMutablePointer<AVCodecContext>?
    var hwDeviceCtx: UnsafeMutablePointer<AVBufferRef>?
    var swsCtx: UnsafeMutablePointer<SwsContext>?
    var swsWidth: Int = 0
    var swsHeight: Int = 0
    var swsSrcFmt: AVPixelFormat = AV_PIX_FMT_NONE
    var swrCtx: OpaquePointer?
    var swrInSampleRate: Int32 = 0
    var swrInChannels: Int32 = 0
    var swrInFormat: AVSampleFormat = AV_SAMPLE_FMT_NONE
    var swPixelPool: CVPixelBufferPool?
    var swPixelPoolWidth: Int = 0
    var swPixelPoolHeight: Int = 0

    var videoStreamIdx: Int32 = -1
    var audioStreamIndices: [Int32] = []
    var activeAudioStreamIdx: Int32 = -1
    var subtitleStreamIndices: [Int32] = []
    var activeSubtitleStreamIdx: Int32 = -1
    var hasReportedFirstFrame = false
    var hasActiveAudioOutput = false
    var mediaDurationSeconds: Double = 0
    var streamColorPrimaries: Int32 = 0
    var streamColorTRC: Int32 = 0
    var streamColorSpace: Int32 = 0
#endif

    init(
        url: URL,
        headers: [String: String] = [:],
        startAt: Double = 0,
        autoPlay: Bool = true,
        speed: Double = 1.0
    ) {
        self.url = url
        self.headers = headers
        self.initialSeekSeconds = max(0, startAt.isFinite ? startAt : 0)
        self.initialPaused = !autoPlay
        self.initialSpeed = max(0.25, min(3.0, speed))
        controlLock.withLock { f in
            f.paused = !autoPlay
            f.speed = self.initialSpeed
        }
        clockState.reset(pts: self.initialSeekSeconds, isPaused: true, rate: self.initialSpeed)
    }

    func anchorClockIfNeeded(at pts: Double) {
        guard pts.isFinite && pts >= 0 else { return }
        let anchorInfo: (paused: Bool, rate: Double)? = controlLock.withLock { f in
            guard !f.isClockAnchored else { return nil }
            f.isClockAnchored = true
            return (paused: f.paused, rate: f.speed)
        }
        if let anchorInfo {
            clockState.reset(pts: pts, isPaused: anchorInfo.paused, rate: anchorInfo.rate)
        }
    }

    func start() {
#if canImport(FFmpegKit)
        _ = Self.networkInitOnce
        decodeQueue.async { [weak self] in
            self?.runDemuxLoop()
        }
#else
        onError?("当前构建未链接 FFmpegKit，无法启用非原生容器解码")
#endif
    }

    func setPaused(_ paused: Bool) {
        let state = controlLock.withLock { f -> (shouldUpdateClock: Bool, clearedRebuffer: Bool) in
            f.paused = paused
            let cleared = paused && f.isRebuffering
            if paused {
                f.isRebuffering = false
            } else {
                f.memoryWarningPausedCaching = false
            }
            return (paused || f.isClockAnchored, cleared)
        }
        if state.clearedRebuffer {
            onBufferingStateChanged?(false)
        }
        if state.shouldUpdateClock {
            clockState.setPaused(paused)
        }
        audioQueue.async { [weak self] in
            guard let self else { return }
            if paused {
                self.audioPlayerNode?.pause()
            } else {
                let rebuffering = self.controlLock.withLock { $0.isRebuffering }
                if !rebuffering {
                    self.safePlayAudioNodeIfRunning()
                }
            }
        }
    }

    func handleMemoryWarning() {
        let shouldLog = controlLock.withLock { f -> Bool in
            let first = !f.memoryWarningPausedCaching
            f.memoryWarningPausedCaching = true
            return first
        }
        if shouldLog {
            onLog?("[ffmpeg][mem-warn] 收到系统内存警告，暂停后台缓存扩充")
        }
    }

    func setSpeed(_ speed: Double) {
        let clamped = max(0.25, min(3.0, speed))
        controlLock.withLock { $0.speed = clamped }
        clockState.setRate(clamped)
        audioQueue.async { [weak self] in
            self?.audioTimePitch?.rate = Float(clamped)
            self?.audioTimePitch?.bypass = abs(clamped - 1.0) < 0.01
        }
    }

    func seek(to seconds: Double) {
        let target = max(0, seconds.isFinite ? seconds : 0)
        let speed = controlLock.withLock { f -> Double in
            f.pendingSeekSeconds = target
            f.queuedAudioSamples = 0
            f.audioGeneration &+= 1
            f.isClockAnchored = false
            f.memoryWarningPausedCaching = false
            return f.speed
        }
        clockState.reset(pts: target, isPaused: true, rate: speed)
    }

    func selectAudioTrack(optionIndex: Int) {
#if canImport(FFmpegKit)
        controlLock.withLock { f in
            f.pendingAudioStreamIndex = optionIndex
        }
#else
        _ = optionIndex
#endif
    }

    func selectSubtitleTrack(streamIndex: Int?) {
#if canImport(FFmpegKit)
        controlLock.withLock { f in
            if let streamIndex {
                f.pendingSubtitleStreamIndex = streamIndex
                f.disableSubtitleStream = false
            } else {
                f.pendingSubtitleStreamIndex = nil
                f.disableSubtitleStream = true
            }
        }
#else
        _ = streamIndex
#endif
    }

    func currentPlaybackClockSeconds() -> Double {
        clockState.currentClockSeconds()
    }

    func stop() {
        interruptBox.setCancelled(true)
        controlLock.withLock {
            $0.stopped = true
            $0.isRebuffering = false
        }
#if canImport(FFmpegKit)
        videoPacketQueue.close()
        audioPacketQueue.close()
#endif
        audioQueue.async { [weak self] in
            self?.stopAudioEngine()
        }
    }

    private func setupAudioEngineIfNeeded() {
        guard audioEngine == nil else { return }
        let engine = AVAudioEngine()
        let node = AVAudioPlayerNode()
        let pitch = AVAudioUnitTimePitch()
        let speed = controlLock.withLock { $0.speed }
        pitch.rate = Float(speed)
        pitch.bypass = abs(speed - 1.0) < 0.01
        guard let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: false) else {
            return
        }
        engine.attach(node)
        engine.attach(pitch)
        engine.connect(node, to: pitch, format: fmt)
        engine.connect(pitch, to: engine.mainMixerNode, format: fmt)
        audioEngine = engine
        audioPlayerNode = node
        audioTimePitch = pitch
        audioOutputFormat = fmt
    }

    func ensureAudioEngineStarted() {
        setupAudioEngineIfNeeded()
        guard let engine = audioEngine else { return }
        if isAudioEngineStarted && engine.isRunning {
            return
        }
        do {
            try engine.start()
            isAudioEngineStarted = engine.isRunning
        } catch {
            isAudioEngineStarted = false
        }
    }

    func safePlayAudioNodeIfRunning() {
        ensureAudioEngineStarted()
        guard let engine = audioEngine,
              engine.isRunning,
              let node = audioPlayerNode,
              node.engine === engine else {
            return
        }
        if !node.isPlaying {
            node.play()
        }
    }

    func flushAudioPlayer() {
        controlLock.withLock { f in
            f.queuedAudioSamples = 0
            f.audioGeneration &+= 1
        }
        audioQueue.async { [weak self] in
            guard let self else { return }
            self.audioPlayerNode?.stop()
            let canPlay = self.controlLock.withLock { !$0.paused && !$0.isRebuffering && !$0.stopped }
            if canPlay {
                self.safePlayAudioNodeIfRunning()
            }
        }
    }

    func stopAudioEngine() {
        controlLock.withLock { f in
            f.queuedAudioSamples = 0
            f.audioGeneration &+= 1
        }
        audioPlayerNode?.stop()
        audioEngine?.stop()
        audioEngine = nil
        audioPlayerNode = nil
        audioTimePitch = nil
        audioOutputFormat = nil
        isAudioEngineStarted = false
    }

#if canImport(FFmpegKit)
    func isStopped() -> Bool {
        controlLock.withLock { $0.stopped }
    }

    func incrementDecodedVideoFrames() {
        controlLock.withLock { $0.decodedVideoFrames += 1 }
    }

    func snapshotDecodedVideoFrames() -> Int {
        controlLock.withLock { $0.decodedVideoFrames }
    }

    func openInputAndDiscoverStreams() -> Bool {
        var ctx = avformat_alloc_context()
        guard ctx != nil else {
            onError?("无法创建 FFmpeg 解封装上下文")
            return false
        }
        ctx?.pointee.interrupt_callback.opaque = Unmanaged.passUnretained(interruptBox).toOpaque()
        ctx?.pointee.interrupt_callback.callback = { opaque in
            guard let opaque else { return 0 }
            let box = Unmanaged<FFmpegInterruptBox>.fromOpaque(opaque).takeUnretainedValue()
            return box.isCancelled() ? 1 : 0
        }

        var opts: OpaquePointer?
        if !url.isFileURL {
            av_dict_set(&opts, "reconnect", "1", 0)
            av_dict_set(&opts, "reconnect_streamed", "1", 0)
            av_dict_set(&opts, "reconnect_delay_max", "5", 0)
            av_dict_set(&opts, "rw_timeout", "10000000", 0)
            av_dict_set(&opts, "probesize", "2000000", 0)
            av_dict_set(&opts, "analyzeduration", "2000000", 0)
            if !headers.isEmpty {
                let headerStr = headers.map { "\($0.key): \($0.value)\r\n" }.joined()
                av_dict_set(&opts, "headers", headerStr, 0)
                if let ua = headers["User-Agent"] ?? headers["user-agent"] {
                    av_dict_set(&opts, "user_agent", ua, 0)
                }
            }
        }

        onLog?("[ffmpeg] 开始连接解封装: \(url.lastPathComponent)")
        let inputSpec = url.isFileURL ? url.path : url.absoluteString
        let openRet = inputSpec.withCString { cStr in
            avformat_open_input(&ctx, cStr, nil, &opts)
        }
        av_dict_free(&opts)
        guard openRet >= 0, let openedCtx = ctx else {
            if ctx != nil { avformat_close_input(&ctx) }
            onError?("FFmpeg 打开媒体流失败 (code=\(openRet))")
            return false
        }
        self.fmtCtx = openedCtx

        let infoRet = avformat_find_stream_info(openedCtx, nil)
        guard infoRet >= 0 else {
            onError?("FFmpeg 未能解析媒体轨道信息 (code=\(infoRet))")
            return false
        }

        let bestVideo = av_find_best_stream(openedCtx, AVMEDIA_TYPE_VIDEO, -1, -1, nil, 0)
        guard bestVideo >= 0, let streamsPtr = openedCtx.pointee.streams else {
            onError?("未检测到可解码的视频轨道")
            return false
        }
        self.videoStreamIdx = bestVideo

        var audioOpts: [AudioTrackOption] = []
        var subOpts: [SubtitleTrackOption] = []
        let nbStreams = Int(openedCtx.pointee.nb_streams)
        for i in 0..<nbStreams {
            guard let st = streamsPtr[i], let par = st.pointee.codecpar else { continue }
            let lang = metadataValue(for: "language", in: st.pointee.metadata) ?? "und"
            let title = metadataValue(for: "title", in: st.pointee.metadata)
            if par.pointee.codec_type == AVMEDIA_TYPE_AUDIO {
                let codecName = avcodec_get_name(par.pointee.codec_id).map { String(cString: $0).uppercased() } ?? "AUDIO"
                let ch = max(1, Int(par.pointee.ch_layout.nb_channels))
                let label = title?.isEmpty == false ? "\(title!) (\(codecName) \(ch)ch)" : "音轨 \(audioOpts.count + 1) · \(lang.uppercased()) (\(codecName) \(ch)ch)"
                let optIdx = audioOpts.count
                audioOpts.append(AudioTrackOption(id: optIdx, displayName: label, languageCode: lang))
                audioStreamIndices.append(Int32(i))
            } else if par.pointee.codec_type == AVMEDIA_TYPE_SUBTITLE, isSupportedSubtitleCodec(par.pointee.codec_id) {
                let isBitmap = isBitmapSubtitleCodec(par.pointee.codec_id)
                let subLabel = title?.isEmpty == false ? title! : "内封字幕 \(subOpts.count + 1) (\(lang))"
                subOpts.append(
                    SubtitleTrackOption(
                        id: "ffmpeg-sub:\(i)",
                        displayName: subLabel,
                        detail: isBitmap ? "FFmpeg 内封图形(PGS/VobSub) · \(lang)" : "FFmpeg 内封 · \(lang)",
                        source: .embedded(optionIndex: i, languageCode: lang, displayName: subLabel)
                    )
                )
                subtitleStreamIndices.append(Int32(i))
            }
        }

        guard let vStream = streamsPtr[Int(bestVideo)], let vPar = vStream.pointee.codecpar else {
            onError?("视频流参数缺失")
            return false
        }
        guard openVideoCodec(codecPar: vPar) else {
            onError?("视频解码器初始化失败")
            return false
        }

        if let bestAudioIdx = selectBestAudioOptionIndex(in: openedCtx), bestAudioIdx < audioStreamIndices.count {
            _ = openAudioCodec(streamIndex: audioStreamIndices[bestAudioIdx])
        } else if !audioStreamIndices.isEmpty {
            _ = openAudioCodec(streamIndex: audioStreamIndices[0])
        }

        let activeAudOptIdx = audioStreamIndices.firstIndex(of: activeAudioStreamIdx)
        let activeSubIdx: Int? = nil

        let rate = vStream.pointee.avg_frame_rate.den > 0 && vStream.pointee.avg_frame_rate.num > 0
            ? rationalToDouble(vStream.pointee.avg_frame_rate)
            : (vStream.pointee.r_frame_rate.den > 0 && vStream.pointee.r_frame_rate.num > 0 ? rationalToDouble(vStream.pointee.r_frame_rate) : 24.0)
        let safeFPS = (rate.isFinite && rate > 1.0 && rate <= 240.0) ? rate : 24.0
        let durSec = openedCtx.pointee.duration > 0 ? Double(openedCtx.pointee.duration) / Double(AV_TIME_BASE) : 0
        self.mediaDurationSeconds = durSec
        clockState.reset(pts: initialSeekSeconds, isPaused: true, rate: initialSpeed, duration: durSec)
        updateStreamDiscardFlags()

        let vp = vPar.pointee
        streamColorPrimaries = Int32(vp.color_primaries.rawValue)
        streamColorTRC = Int32(vp.color_trc.rawValue)
        streamColorSpace = Int32(vp.color_space.rawValue)
        let isPQ = (vp.color_trc == AVCOL_TRC_SMPTE2084)
        let isHLG = (vp.color_trc == AVCOL_TRC_ARIB_STD_B67)
        let isTenBit = (vp.format == AV_PIX_FMT_YUV420P10LE.rawValue || vp.format == AV_PIX_FMT_P010LE.rawValue)
        let vCodecName = avcodec_get_name(vp.codec_id).map { String(cString: $0) } ?? "ffmpeg"

        let meta = FFmpegMediaMetadata(
            width: max(2, Int(vp.width)),
            height: max(2, Int(vp.height)),
            fps: safeFPS,
            duration: durSec,
            videoCodecName: vCodecName,
            isHDR: isPQ || isHLG,
            isTenBit: isTenBit,
            transferName: isPQ ? "SMPTE_ST_2084_PQ" : (isHLG ? "ARIB_STD_B67_HLG" : "BT.709"),
            colorMatrixName: vp.color_space == AVCOL_SPC_BT2020_NCL ? "ITU_R_2020" : "ITU_R_709_2",
            audioTracks: audioOpts,
            subtitleTracks: subOpts,
            activeAudioTrackIndex: activeAudOptIdx,
            activeSubtitleTrackIndex: activeSubIdx
        )
        onLog?("[ffmpeg] 解封装就绪: \(meta.width)×\(meta.height) @ \(String(format: "%.2f", safeFPS))fps codec=\(vCodecName) audioTracks=\(audioOpts.count) subTracks=\(subOpts.count) dur=\(String(format: "%.1f", durSec))s")
        onReady?(meta)
        return true
    }

#else
    func teardownResources() {
        audioQueue.sync {
            stopAudioEngine()
        }
    }
#endif
}
