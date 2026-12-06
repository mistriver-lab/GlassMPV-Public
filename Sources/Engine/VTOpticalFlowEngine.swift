import AVFoundation
import Combine
import CoreMedia
import CoreVideo
import Metal
import QuartzCore
import SwiftUI
import UIKit
import VideoToolbox


struct AudioTrackOption: Identifiable, Equatable, Hashable, Sendable {
    let id: Int
    let displayName: String
    let languageCode: String
}

/// Apple Silicon ANE 硬件光流真补帧播放控制器（基于 VideoToolbox VTFrameProcessor）
final class OpticalFlowPlayerController: ObservableObject, PlaybackBackendControlling, @unchecked Sendable {
    @Published @MainActor var isPaused: Bool = true
    @Published @MainActor var currentTime: Double = 0
    @Published @MainActor var duration: Double = 0
    @Published @MainActor var sourceFPS: Double = 0
    @Published @MainActor var interpolatedFPS: Double = 0
    @Published @MainActor var actualOutputFPS: Double = 0
    @Published @MainActor var videoWidth: Int = 0
    @Published @MainActor var videoHeight: Int = 0
    @Published @MainActor var videoCodec: String = ""
    @Published @MainActor var bitDepthLabel: String = "--"
    @Published @MainActor var hdrLabel: String = "SDR"
    @Published @MainActor var isHDRActive: Bool = false
    @Published @MainActor var droppedFrames: Int64 = 0
    @Published @MainActor var errorMessage: String?
    @Published @MainActor var isHardwareSupported: Bool = false
    @Published @MainActor var enableSpatial2xUpscale: Bool = false
    @Published @MainActor var interpolatedFrameCount: Int = 0
    @Published @MainActor var failedInterpolationCount: Int = 0
    @Published @MainActor var presentedFrameCount: Int = 0
    @Published @MainActor var lastInterpolationError: String?
    @Published @MainActor var diagnosticLogs: [String] = []
    @Published @MainActor var isLoadingPipeline: Bool = false
    @Published @MainActor var pipelineStatusText: String = ""
    @Published @MainActor var skippedInterpolationCount: Int = 0
    @Published @MainActor var averageInterpolationMs: Double = 0
    @Published @MainActor var clockSourceLabel: String = "AVPlayer音频"
    @Published @MainActor var activeBackendLabel: String = "--"
    @Published @MainActor var videoTransform: CGAffineTransform = .identity
    @Published @MainActor var requestedTargetFPS: OpticalFlowTargetFPS = .x2
    @Published @MainActor var effectiveTargetFPS: OpticalFlowTargetFPS = .x2
    @Published @MainActor var interpolationEnginePreference: InterpolationEnginePreference = .aneNeural
    @Published @MainActor var latestAVDeltaMs: Double? = nil
    @Published @MainActor var isInterpolationEnabled: Bool = true
    @Published @MainActor var isAspectFill: Bool = false
    @Published @MainActor var isEDREnabled: Bool = true
    @Published @MainActor var isDolbyVisionContent: Bool = false
    @Published @MainActor var isHDRContent: Bool = false
    @Published @MainActor var videoEnhancementPreset: VideoEnhancementPreset = .off
    @Published @MainActor var audioEnhancementPreset: AudioEnhancementPreset = .standard
    @Published @MainActor var videoEnhancementStrength: VideoEnhancementStrength = .standard
    @Published @MainActor var isComparingOriginalQuality: Bool = false
    @Published @MainActor var qualityCompareMode: VideoEnhancementCompareMode = .off
    @Published @MainActor var activeQualityPipelineLabel: String = "关闭"
    @Published @MainActor var averageQualityEnhanceMs: Double = 0
    @Published @MainActor var publishedQueueDepth: Int = 0
    @Published @MainActor var publishedMemoryMB: Double = 0
    @Published @MainActor var isRemoteOutputStalled: Bool = false
    @Published @MainActor var isRemoteBuffering: Bool = false
    @Published @MainActor var bufferedDurationSeconds: Double = 0
    @Published @MainActor var networkBytesPerSecond: Double = 0
    @Published @MainActor var sceneCutCount: Int = 0
    @Published @MainActor var flashBypassCount: Int = 0
    @Published @MainActor var flowCollapseCount: Int = 0
    @Published @MainActor var flowAnomalyCount: Int = 0
    @Published @MainActor var bufferStallCount: Int = 0
    @Published @MainActor var peakOutlierRatio: Float = 0
    @Published @MainActor var peakFBInconsistentRatio: Float = 0
    @Published @MainActor var dropLateCount: Int64 = 0
    @Published @MainActor var dropBusyCount: Int64 = 0
    @Published @MainActor var dropInputOverflowCount: Int64 = 0
    @Published @MainActor var dropQueueOverflowCount: Int64 = 0
    @Published @MainActor var activePixelFormatLabel: String = "--"
    @Published @MainActor var activeColorPipelineLabel: String = "BT.709 SDR"
    @Published @MainActor var displayTitle: String = ""
    @Published @MainActor var activeStreamLabel: String = ""
    @Published @MainActor var isRemoteStream: Bool = false
    @Published @MainActor var availableAudioTracks: [AudioTrackOption] = []
    @Published @MainActor var selectedAudioTrackIndex: Int? = nil
    var activeAudibleGroup: AVMediaSelectionGroup?
    @MainActor var rawHDRTransferName: String? = nil
    @MainActor var metalEnhancerStorage: MetalVideoEnhancer? = nil
    @MainActor var rawDroppedFrames: Int64 = 0
    @MainActor var rawInterpolatedFrameCount: Int = 0
    @MainActor var rawPresentedFrameCount: Int = 0
    @MainActor var rawSkippedInterpolationCount: Int = 0
    @MainActor var rawAverageInterpolationMs: Double = 0
    @MainActor var rawActualOutputFPS: Double = 0
    @MainActor var rawLatestAVDeltaMs: Double? = nil
    @MainActor var rawQualityEnhanceMs: Double = 0
    @MainActor var rawSceneCutCount: Int = 0
    @MainActor var rawFlashBypassCount: Int = 0
    @MainActor var rawFlowCollapseCount: Int = 0
    @MainActor var rawFlowAnomalyCount: Int = 0
    @MainActor var rawBufferStallCount: Int = 0
    @MainActor var rawPeakOutlierRatio: Float = 0
    @MainActor var rawPeakFBInconsistentRatio: Float = 0
    @MainActor var rawDropLateCount: Int64 = 0
    @MainActor var rawDropBusyCount: Int64 = 0
    @MainActor var rawDropInputOverflowCount: Int64 = 0
    @MainActor var rawDropQueueOverflowCount: Int64 = 0
    @MainActor var lastTelemetryPublishTimestamp: CFTimeInterval = 0
    @MainActor var lastMemorySampleTimestamp: CFTimeInterval = 0
    var lastRawPresentedBuffer: CVPixelBuffer?
    var lastRawPresentedPTS: Double = 0
    var previousDistinctPresentedBuffer: CVPixelBuffer?
    var lastCapturedFrameContext: CapturedInterpolationFrameContext?
    var currentHTTPHeaders: [String: String] = [:]
    var remoteVideoOutput: AVPlayerItemVideoOutput?
    var remoteFlowWorker: RemoteStreamOpticalFlowWorker?
    var lastRemoteSamplePTS: Double = -1
    @MainActor var lastRemoteClockPTS: Double = -1
    @MainActor var remotePacerLagSeconds: Double = 0.110
    @MainActor var remoteDecodeLeadSeconds: Double = 0
    @MainActor var remoteLookaheadHits: Int = 0
    @MainActor var remoteLookaheadMisses: Int = 0
    @MainActor var remoteConsecutiveLookaheadMissTicks: Int = 0
    @MainActor var remoteDisplayTickCount: Int = 0
    @MainActor var remoteDisplayTickAccumMs: Double = 0
    @MainActor var lastLookaheadLogHost: CFTimeInterval = 0
    @MainActor var lastRemotePresentedHostTime: CFTimeInterval = 0
    @MainActor var remoteCadenceGuard = RemoteDisplayCadenceGuard()
    @MainActor var remoteClockGuard = RemoteClockContinuityGuard()
    @MainActor var remoteSeekGeneration: UInt64 = 0
    var lastRemoteRawSourceBuffer: CVPixelBuffer?
    let remoteBufferingDebounceHolder = RemoteWatchdogHolder()
    var remoteStatusObserver: NSKeyValueObservation?
    var remoteTimeControlObserver: NSKeyValueObservation?
    var remoteLoadedRangesObserver: NSKeyValueObservation?
    var onRemoteCookieRefresh: (@Sendable (String) -> Void)?
    var onRemoteVideoTrackUnplayable: (@MainActor (String) -> Void)?
    var onRemoteStreamFailed: (@MainActor (String) -> Bool)?
    var onRemoteAssetReady: (@MainActor (_ asset: AVAsset, _ playerItem: AVPlayerItem) -> Void)?
    var onLocalAssetReady: (@MainActor (_ asset: AVAsset, _ url: URL) -> Void)?
    var onPlaybackFinished: (@MainActor () -> Void)?
    var didLogFirstRemoteFrame: Bool = false
    var didTriggerUnsupportedContainerFallback: Bool = false
    var isFFmpegStream: Bool = false
    var forceFFmpegNextLoad: Bool = false
    var didNotifyFFmpegFirstFrame: Bool = false
    var ffmpegSession: FFmpegDemuxDecodeSession?
    var ffmpegSubtitleTrackHandler: (@MainActor ([SubtitleTrackOption]) -> Void)?
    var ffmpegLiveSubtitleHandler: (@MainActor ([String], Double, Double) -> Void)?
    var ffmpegBitmapSubtitleHandler: (@MainActor (FFmpegSubtitleBitmapFrame?) -> Void)?
    final class RemoteWatchdogHolder: @unchecked Sendable {
        var task: Task<Void, Never>?
    }
    let remoteWatchdogHolder = RemoteWatchdogHolder()
    final class EndObserverHolder: @unchecked Sendable {
        var observer: NSObjectProtocol?
        deinit {
            if let observer {
                NotificationCenter.default.removeObserver(observer)
            }
        }
    }
    let endObserverHolder = EndObserverHolder()
    var activeActivityIncludesLatencyCritical: Bool = false
    var labHighFPSLowResFallbackEnabled: Bool = false
    @Published var isPictureInPictureActive: Bool = false

    @MainActor
    func setLabHighFPSLowResFallbackEnabled(_ enabled: Bool) {
        labHighFPSLowResFallbackEnabled = enabled
        remoteFlowWorker?.updateLabHighFPSLowResFallback(!enabled)
    }
    @MainActor var pipState = OpticalFlowPiPRuntimeState()

    @MainActor
    var metalEnhancer: MetalVideoEnhancer {
        if let existing = metalEnhancerStorage {
            return existing
        }
        let created = MetalVideoEnhancer()
        metalEnhancerStorage = created
        return created
    }

    @MainActor var backendKind: PlaybackBackendKind { isFFmpegStream ? .ffmpegKSPlayer : .nativeAVFoundation }
    @MainActor var capabilities: PlaybackBackendCapabilities { isFFmpegStream ? .ffmpegNativeHybrid : .nativeAVFoundation }

    @MainActor
    var sourceWidth: Int { videoWidth }

    @MainActor
    var sourceHeight: Int { videoHeight }

    @MainActor
    var droppedFrameCount: Int64 { droppedFrames }

    @MainActor
    func setPaused(_ paused: Bool) {
        if paused {
            if !isPaused { pause() }
        } else {
            if isPaused { togglePlayPause() }
        }
    }

    @MainActor
    var shaderHealthSummary: String {
        let dev = MTLCreateSystemDefaultDevice()
        let metallibOK = dev.map { MetalShaderLibrary.isPrecompiledLibraryAvailable(device: $0) } ?? false
        let enhancerErr = metalEnhancerStorage?.shaderInitError ?? "none"
        let edrState = (displayContainer?.isMetalEDRActive ?? false) ? "EDR(rgba16Float)" : "SDR(bgra8Unorm)"
        return "metallib=\(metallibOK ? "OK" : "MISSING") | enhancerErr=\(enhancerErr) | layer=\(edrState) | pixFmt=\(activePixelFormatLabel) | color=\(activeColorPipelineLabel)"
    }

    @MainActor
    var targetSummaryBadge: String {
        effectiveTargetFPS == requestedTargetFPS
            ? effectiveTargetFPS.shortBadge
            : "\(requestedTargetFPS.shortBadge)→\(effectiveTargetFPS.shortBadge)"
    }

    @MainActor var isLoopingEnabled: Bool = true

    @MainActor
    static let logTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()

    @MainActor
    var capabilityDescription: String {
#if targetEnvironment(simulator)
        return "Simulator (硬件光流仅真机可用)"
#else
        let lowLatencySupported = VTLowLatencyFrameInterpolationConfiguration.isSupported
        let frcSupported = VTFrameRateConversionConfiguration.isSupported
        switch (lowLatencySupported, frcSupported) {
        case (true, true):
            return "真机支持 ANE 光流 (LowLatency+FRC)"
        case (true, false):
            return "真机支持 ANE 光流 (LowLatency)"
        case (false, true):
            return "真机支持 ANE 光流 (FRC)"
        case (false, false):
            return "当前设备不支持 ANE 光流"
        }
#endif
    }

    struct TrackColorFallbackMetadata {
        var isHDR: Bool = false
        var isDolbyVision: Bool = false
        var colorPrimaries: CFString?
        var transferFunction: CFString?
        var ycbcrMatrix: CFString?
        var masteringDisplayColorVolume: CFData?
        var contentLightLevelInfo: CFData?
        var ambientViewingEnvironment: CFData?
    }

    let bufferLock = NSLock()
    let tokenLock = NSLock()
    let audioClockLock = NSLock()
    let passthroughCacheLock = NSLock()
    var passthroughRequiredURLKeys: Set<String> = []
    var colorFallbackMetadata = TrackColorFallbackMetadata()
    var pendingUserSwitch: (target: OpticalFlowTargetFPS, spatial2x: Bool)?
    var didInspectFirstDecodedColor: Bool = false
    var frameQueue: [(pts: Double, buffer: CVPixelBuffer)] = []
    var remoteFrameQueue: [(pts: Double, buffer: RemoteOpticalFlowPayload)] = []
    var pendingFirstFrame: (pts: Double, buffer: CVPixelBuffer)?
    var didAttachDisplayLayer: Bool = false
    var isReaderEOF: Bool = false
    var lastEnqueuedPTS: Double = 0
    var maxQueuedFrames = 24
    var remoteQueueLagSnapshotSeconds: Double = 0.110
    var remoteDecodeLeadSnapshotSeconds: Double = 0
    var remoteActiveClockSnapshotPTS: Double = -1
    var remoteIsSeekPendingSnapshot: Bool = false
    var prebufferFrameTarget = 6
    var remoteInterpolationActiveFlag: Bool = false
    var ffmpegVideoWidthSnapshot: Int = 0

    weak var displayContainer: SampleBufferDisplayContainerView?
    weak var displayLayer: AVSampleBufferDisplayLayer?
    var displayTimebase: CMTimebase?
    var audioPlayer: AVPlayer?
    var timeObserver: Any?
    var displayLink: CADisplayLink?
    @MainActor var syntheticClock = OpticalFlowSyntheticClock()
    @MainActor var usesSyntheticClock: Bool = false
    @MainActor var lastCurrentTimePublishTimestamp: CFTimeInterval = 0

    var currentURL: URL?
    var sessionToken = UUID()
    var playbackSpeed: Float = 1.0
    var latestAudioTimeSeconds: Double = 0
    @MainActor var isPipelineReadyToPlay: Bool = false
    var presentedTimestamps: [CFTimeInterval] = []
    var lastFPSPublishTimestamp: CFTimeInterval = 0
    @MainActor var lastDisplayTickHostTime: CFTimeInterval = 0
    final class PlaybackActivityTokenHolder: @unchecked Sendable {
        var token: (any NSObjectProtocol)?
    }
    let playbackActivityHolder = PlaybackActivityTokenHolder()

    @MainActor
    func attach(to container: SampleBufferDisplayContainerView) {
        self.displayContainer = container
        container.onProMotionTick = { [weak self] in self?.onDisplayTick() }
        container.onProMotionLinkStateChanged = { [weak self] in self?.syncDisplayLinkState() }
        container.onLayoutBoundsChanged = { [weak self] in self?.refreshDisplayedFrameForQualityChange() }
        container.applyVideoTransform(videoTransform)
        container.setAspectFill(isAspectFill)
        container.setEDREnabled(isEDREnabled)
        attach(to: container.displayLayer)
        syncDisplayLinkState()
    }

    @MainActor
    func notifyHUDTransitioning(duration: CFTimeInterval = 0.35) {
        metalEnhancerStorage?.markHUDTransitioning(duration: duration)
    }

    @MainActor
    func setAspectFill(_ enabled: Bool) {
        isAspectFill = enabled
        displayContainer?.setAspectFill(enabled)
    }

    @MainActor
    func setEDREnabled(_ enabled: Bool) {
        isEDREnabled = enabled
        displayContainer?.setEDREnabled(enabled)
        _ = displayContainer?.configureMetalEDR(isHDRContent: isHDRContent, isEDREnabled: enabled)
        isHDRActive = isHDRContent && enabled
        hdrLabel = PlaybackHUDMetrics.formatHDRTag(
            isHDRContent: isHDRContent,
            transferName: rawHDRTransferName,
            isHDRActive: isHDRActive,
            isDolbyVision: isDolbyVisionContent
        )
    }

    @MainActor
    func attach(to layer: AVSampleBufferDisplayLayer) {
        self.displayLayer = layer
        var timebase: CMTimebase?
        let status = CMTimebaseCreateWithSourceClock(
            allocator: kCFAllocatorDefault,
            sourceClock: CMClockGetHostTimeClock(),
            timebaseOut: &timebase
        )
        if status == noErr, let timebase {
            CMTimebaseSetTime(timebase, time: .zero)
            CMTimebaseSetRate(timebase, rate: 1.0)
            layer.controlTimebase = timebase
            self.displayTimebase = timebase
        }

        bufferLock.lock()
        didAttachDisplayLayer = true
        let pending = pendingFirstFrame
        pendingFirstFrame = nil
        bufferLock.unlock()

        if let pending {
            presentFrame(pending.buffer, ptsSeconds: pending.pts, on: layer)
        }
        if isPipelineReadyToPlay && !isPaused {
            startActiveClockIfNeeded()
        }
    }

    func cachePendingFirstFrame(_ buffer: CVPixelBuffer, ptsSeconds: Double) {
        bufferLock.lock()
        if !didAttachDisplayLayer && pendingFirstFrame == nil {
            pendingFirstFrame = (pts: ptsSeconds, buffer: buffer)
        }
        bufferLock.unlock()
    }

    static func isValidInterpolationDelta(_ deltaSeconds: Double) -> Bool {
        (0.004...0.5).contains(deltaSeconds)
    }

    static func canUseMetalDirectPath(
        isDolbyVision: Bool,
        isHDRContent: Bool,
        pixelFormat: OSType
    ) -> Bool {
        guard !isDolbyVision else { return false }
        let is8BitBiPlanar = (pixelFormat == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            || pixelFormat == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
        let is10BitBiPlanar = (pixelFormat == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            || pixelFormat == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange)
        return !isHDRContent || is8BitBiPlanar || is10BitBiPlanar
    }

    static func shouldDecayStaleOutputFPS(
        isRemoteStream: Bool,
        isPaused: Bool,
        lastPresentedHostTime: CFTimeInterval,
        now: CFTimeInterval,
        stallThresholdSeconds: CFTimeInterval = 1.2
    ) -> Bool {
        guard isRemoteStream, !isPaused, lastPresentedHostTime > 0 else { return false }
        return (now - lastPresentedHostTime) > stallThresholdSeconds
    }

    @MainActor
    func flushPublishedTelemetryIfNeeded(force: Bool = false) {
        let now = CACurrentMediaTime()
        if !force && lastTelemetryPublishTimestamp > 0 && (now - lastTelemetryPublishTimestamp) < 0.25 {
            return
        }
        lastTelemetryPublishTimestamp = now

        let stalled = Self.shouldDecayStaleOutputFPS(
            isRemoteStream: isRemoteStream,
            isPaused: isPaused,
            lastPresentedHostTime: lastRemotePresentedHostTime,
            now: now
        )
        if stalled {
            presentedTimestamps.removeAll { now - $0 > 1.0 }
            if presentedTimestamps.count < 2 {
                rawActualOutputFPS = 0
            }
        }
        if isRemoteOutputStalled != stalled {
            isRemoteOutputStalled = stalled
        }

        let depth = queuedCount()
        if publishedQueueDepth != depth {
            publishedQueueDepth = depth
        }
        if force || lastMemorySampleTimestamp == 0 || (now - lastMemorySampleTimestamp) >= 1.0 {
            lastMemorySampleTimestamp = now
            let memMB = DeviceDiagnosticsSampler.currentMemoryFootprintMB()
            if abs(publishedMemoryMB - memMB) >= 0.5 {
                publishedMemoryMB = memMB
            }
        }

        if droppedFrames != rawDroppedFrames {
            droppedFrames = rawDroppedFrames
        }
        if interpolatedFrameCount != rawInterpolatedFrameCount {
            interpolatedFrameCount = rawInterpolatedFrameCount
        }
        if presentedFrameCount != rawPresentedFrameCount {
            presentedFrameCount = rawPresentedFrameCount
        }
        if skippedInterpolationCount != rawSkippedInterpolationCount {
            skippedInterpolationCount = rawSkippedInterpolationCount
        }
        if abs(averageInterpolationMs - rawAverageInterpolationMs) >= 0.05 {
            averageInterpolationMs = rawAverageInterpolationMs
        }
        if abs(actualOutputFPS - rawActualOutputFPS) >= 0.05 {
            actualOutputFPS = rawActualOutputFPS
        }
        if latestAVDeltaMs != rawLatestAVDeltaMs {
            latestAVDeltaMs = rawLatestAVDeltaMs
        }
        if abs(averageQualityEnhanceMs - rawQualityEnhanceMs) >= 0.05 {
            averageQualityEnhanceMs = rawQualityEnhanceMs
        }
        if sceneCutCount != rawSceneCutCount {
            sceneCutCount = rawSceneCutCount
        }
        if flashBypassCount != rawFlashBypassCount {
            flashBypassCount = rawFlashBypassCount
        }
        if flowCollapseCount != rawFlowCollapseCount {
            flowCollapseCount = rawFlowCollapseCount
        }
        if flowAnomalyCount != rawFlowAnomalyCount {
            flowAnomalyCount = rawFlowAnomalyCount
        }
        if bufferStallCount != rawBufferStallCount {
            bufferStallCount = rawBufferStallCount
        }
        if peakOutlierRatio != rawPeakOutlierRatio {
            peakOutlierRatio = rawPeakOutlierRatio
        }
        if peakFBInconsistentRatio != rawPeakFBInconsistentRatio {
            peakFBInconsistentRatio = rawPeakFBInconsistentRatio
        }
        if dropLateCount != rawDropLateCount {
            dropLateCount = rawDropLateCount
        }
        if dropBusyCount != rawDropBusyCount {
            dropBusyCount = rawDropBusyCount
        }
        if dropInputOverflowCount != rawDropInputOverflowCount {
            dropInputOverflowCount = rawDropInputOverflowCount
        }
        if dropQueueOverflowCount != rawDropQueueOverflowCount {
            dropQueueOverflowCount = rawDropQueueOverflowCount
        }
    }

    @MainActor
    func resetRawTelemetryCounters() {
        rawDroppedFrames = 0
        rawInterpolatedFrameCount = 0
        rawPresentedFrameCount = 0
        rawSkippedInterpolationCount = 0
        rawAverageInterpolationMs = 0
        rawActualOutputFPS = 0
        rawLatestAVDeltaMs = nil
        rawQualityEnhanceMs = 0
        rawSceneCutCount = 0
        rawFlashBypassCount = 0
        rawFlowCollapseCount = 0
        rawFlowAnomalyCount = 0
        rawBufferStallCount = 0
        rawPeakOutlierRatio = 0
        rawPeakFBInconsistentRatio = 0
        rawDropLateCount = 0
        rawDropBusyCount = 0
        rawDropInputOverflowCount = 0
        rawDropQueueOverflowCount = 0
        lastTelemetryPublishTimestamp = 0
        publishedQueueDepth = 0
        isRemoteOutputStalled = false
    }

    @MainActor
    func captureCurrentFrameForThumbnail() -> CVPixelBuffer? {
        lastRawPresentedBuffer
    }

    @MainActor
    func refreshDisplayedFrameForQualityChange() {
        guard let raw = lastRawPresentedBuffer, let layer = displayLayer else { return }
        presentFrame(raw, ptsSeconds: lastRawPresentedPTS, on: layer, isRefresh: true)
        flushPublishedTelemetryIfNeeded(force: true)
    }

    @MainActor
    func clearError() {
        errorMessage = nil
    }

    @MainActor
    func recordExternalError(_ message: String) {
        errorMessage = message
        appendLog("[error] \(message)")
    }


    @MainActor
    func load(
        url: URL,
        spatial2x: Bool,
        targetFPS: OpticalFlowTargetFPS = .x2,
        startAt: Double = 0,
        autoPlay: Bool = true,
        enableInterpolation: Bool = true,
        httpHeaders: [String: String] = [:],
        displayTitle: String? = nil,
        streamLabel: String = "",
        isHLS: Bool = false
    ) {
        stopInternal(preservingCallbacks: true)
        currentURL = url
        let remoteStream = !url.isFileURL
        isRemoteStream = remoteStream
        currentHTTPHeaders = httpHeaders
        self.displayTitle = displayTitle ?? url.lastPathComponent
        self.activeStreamLabel = streamLabel
        requestedTargetFPS = targetFPS
        effectiveTargetFPS = targetFPS

        var effectiveInterpolation = enableInterpolation
        if remoteStream {
#if targetEnvironment(simulator)
            if enableInterpolation {
                effectiveInterpolation = false
                appendLog("[remote] iOS Simulator 不支持硬件光流，远程流自动以原帧率硬解 + Metal 画质增强播放")
            }
#endif
        } else if enableInterpolation {
#if targetEnvironment(simulator)
            isInterpolationEnabled = true
            enableSpatial2xUpscale = spatial2x && targetFPS.allowsSpatial2x
            isHardwareSupported = false
            isLoadingPipeline = false
            pipelineStatusText = ""
            appendLog("[ane] Simulator 环境不支持 VideoToolbox ANE 硬件光流")
            errorMessage = "iOS 模拟器不支持 VideoToolbox ANE 硬件光流，可点击「以原帧率直通重试」观看。"
            return
#else
            let supported = VTLowLatencyFrameInterpolationConfiguration.isSupported
                || VTFrameRateConversionConfiguration.isSupported
            isHardwareSupported = supported
            guard supported else {
                isLoadingPipeline = false
                pipelineStatusText = ""
                appendLog("[ane] 当前设备不支持 VTLowLatencyFrameInterpolation 或 VTFrameRateConversion")
                errorMessage = "当前设备不支持 VideoToolbox ANE 光流，可点击「以原帧率直通重试」观看。"
                return
            }
#endif
        }

        isInterpolationEnabled = effectiveInterpolation
        let allowedSpatial = effectiveInterpolation && spatial2x && targetFPS.allowsSpatial2x
        enableSpatial2xUpscale = allowedSpatial
        errorMessage = nil
        resetRawTelemetryCounters()
        remoteLookaheadHits = 0
        remoteLookaheadMisses = 0
        remoteConsecutiveLookaheadMissTicks = 0
        remoteDisplayTickCount = 0
        remoteDisplayTickAccumMs = 0
        lastLookaheadLogHost = 0
        droppedFrames = 0
        interpolatedFrameCount = 0
        failedInterpolationCount = 0
        presentedFrameCount = 0
        skippedInterpolationCount = 0
        averageInterpolationMs = 0
        latestAVDeltaMs = nil
        activeBackendLabel = remoteStream
            ? (effectiveInterpolation ? "远程·ANE准备中" : "远程硬解直通")
            : (effectiveInterpolation ? "--" : "原帧率直通")
        lastInterpolationError = nil
        isLoadingPipeline = true
        pipelineStatusText = remoteStream
            ? "正在连接云端视频流..."
            : (effectiveInterpolation ? "正在初始化 ANE 光流核..." : "正在初始化原生硬解直通...")
        updateLatestAudioTime(max(0, startAt))
        appendLog("[ane] 请求加载: \(self.displayTitle) (remote=\(remoteStream), 补帧=\(effectiveInterpolation), 目标=\(targetFPS.shortBadge), 请求空间2×=\(spatial2x), startAt=\(String(format: "%.2f", startAt))s, autoPlay=\(autoPlay))")
        if effectiveInterpolation && spatial2x && !targetFPS.allowsSpatial2x {
            appendLog("[ane] 目标档位 \(targetFPS.shortBadge) 需多相补帧，已自动禁用 ANE 2× 空间超分")
        }

        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)

        self.isPaused = !autoPlay

        let link = CADisplayLink(target: self, selector: #selector(onDisplayTick))
        let initialTargetRate = effectiveInterpolation
            ? targetFPS.effectiveTargetFPS(sourceFPS: 24.0)
            : 24.0
        let maxScreenFPS = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first?.screen.maximumFramesPerSecond ?? 120
        let initialRange = OpticalFlowResolutionPlanner.recommendedDisplayFrameRateRange(
            targetFPS: initialTargetRate,
            isInterpolationEnabled: effectiveInterpolation,
            maxScreenFPS: maxScreenFPS,
            isLowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled
        )
        let initialCARange = CAFrameRateRange(
            minimum: initialRange.minimum,
            maximum: initialRange.maximum,
            preferred: initialRange.preferred
        )
        displayContainer?.updateProMotionLink(
            isActive: autoPlay && effectiveInterpolation,
            range: initialCARange
        )
        link.preferredFrameRateRange = initialCARange
        link.isPaused = !autoPlay || (displayContainer?.isProMotionLinkActive == true)
        link.add(to: .main, forMode: .common)
        self.displayLink = link

        let forceFFmpeg = forceFFmpegNextLoad; forceFFmpegNextLoad = false
        let token = rotateToken()
        let isCloudTranscodeStream = isHLS || streamLabel.contains("4K") || streamLabel.contains("2K")
            || streamLabel.contains("1080P") || streamLabel.contains("720P") || streamLabel.contains("流畅")
        let titleExt = ((displayTitle ?? "") as NSString).pathExtension
        let resolvedExt = !url.pathExtension.isEmpty ? url.pathExtension : (titleExt.isEmpty ? nil : titleExt)
        let prefersFFmpeg = PlaybackBackendRouter.activeBackend(preferred: PlaybackBackendRouter.recommendedBackend(for: url, fileExtension: resolvedExt)) == .ffmpegKSPlayer
        if forceFFmpeg || (!isCloudTranscodeStream && prefersFFmpeg) {
            startFFmpegStreamSession(url: url, httpHeaders: httpHeaders, isHLS: isHLS, targetFPS: targetFPS, startAt: startAt, autoPlay: autoPlay, enableInterpolation: effectiveInterpolation, token: token)
            return
        }
        if remoteStream {
            startRemoteStreamSession(
                url: url,
                httpHeaders: httpHeaders,
                isHLS: isHLS,
                targetFPS: targetFPS,
                startAt: startAt,
                autoPlay: autoPlay,
                enableInterpolation: effectiveInterpolation,
                token: token
            )
            return
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let asset = AVURLAsset(url: url)
                let assetDuration = try await asset.load(.duration)
                guard self.isTokenValid(token) else { return }
                self.duration = assetDuration.seconds.isFinite ? assetDuration.seconds : 0
                self.bufferedDurationSeconds = self.duration
                self.onLocalAssetReady?(asset, url)

                let tracks = try await asset.loadTracks(withMediaType: .video)
                let audioTracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
                guard self.isTokenValid(token) else { return }
                guard let videoTrack = await Self.selectPrimaryVideoTrack(from: tracks) else {
                    self.isPaused = true
                    self.isLoadingPipeline = false
                    self.pipelineStatusText = ""
                    self.appendLog("[ane] 未发现视频轨道（仅支持 MP4/MOV/M4V/TS 等系统原生容器）")
                    self.errorMessage = "原生硬解引擎未能在该文件中找到可解码的视频轨道。"
                    return
                }

                let preferredTransform = (try? await videoTrack.load(.preferredTransform)) ?? .identity
                let nominalRate = try await videoTrack.load(.nominalFrameRate)
                let naturalSize = try await videoTrack.load(.naturalSize)
                let formatDescriptions = (try? await videoTrack.load(.formatDescriptions)) ?? []
                guard self.isTokenValid(token) else { return }
                if let firstDesc = formatDescriptions.first {
                    self.appendLog("[ane] 轨道格式: \(HEVCFormatNormalizer.describeFormat(firstDesc))")
                }

                self.videoTransform = preferredTransform
                self.displayContainer?.applyVideoTransform(preferredTransform)
                self.displayContainer?.setAspectFill(self.isAspectFill)
                self.displayContainer?.setEDREnabled(self.isEDREnabled)

                let trackMetrics = Self.extractTrackMetrics(from: formatDescriptions.first, naturalSize: naturalSize)
                self.setColorFallbackMetadata(from: formatDescriptions.first, trackMetrics: trackMetrics)
                let displayDims = Self.displayDimensions(naturalSize: naturalSize, transform: preferredTransform)
                let is4K = SuperResolutionPolicy.isAlready4K(width: displayDims.width, height: displayDims.height)
                let effectiveSpatial2x = allowedSpatial && !is4K
                if allowedSpatial && is4K {
                    self.appendLog("[ane] 片源已达 4K（\(displayDims.width)×\(displayDims.height)），自动禁用 ANE 2× 空间超分，仅保留光流补帧")
                }

                let srcFps = nominalRate > 0 ? Double(nominalRate) : 24.0
                let resolvedTargetFPS = enableInterpolation
                    ? targetFPS.effectiveTargetFPS(sourceFPS: srcFps)
                    : srcFps
                self.sourceFPS = srcFps
                self.interpolatedFPS = resolvedTargetFPS
                self.videoWidth = displayDims.width
                self.videoHeight = displayDims.height
                self.videoCodec = trackMetrics.codec
                self.bitDepthLabel = trackMetrics.bitDepth
                self.isHDRContent = trackMetrics.isHDR
                self.isDolbyVisionContent = trackMetrics.isDolbyVision
                self.rawHDRTransferName = trackMetrics.transferName
                self.isHDRActive = trackMetrics.isHDR && self.isEDREnabled
                self.hdrLabel = PlaybackHUDMetrics.formatHDRTag(
                    isHDRContent: trackMetrics.isHDR,
                    transferName: trackMetrics.transferName,
                    isHDRActive: self.isHDRActive,
                    isDolbyVision: trackMetrics.isDolbyVision
                )
                self.enableSpatial2xUpscale = effectiveSpatial2x
                if enableInterpolation {
                    let queueLimits = OpticalFlowResolutionPlanner.recommendedQueueLimits(targetFPS: resolvedTargetFPS)
                    self.updateQueueLimits(maxQueued: queueLimits.maxQueued, prebuffer: queueLimits.prebuffer)
                } else {
                    self.activeBackendLabel = "原帧率直通"
                    self.updateQueueLimits(maxQueued: 24, prebuffer: 6)
                }
                self.syncDisplayLinkState()

                let clampedStart = self.duration > 0 ? max(0, min(startAt, self.duration)) : max(0, startAt)
                if audioTracks.isEmpty {
                    self.usesSyntheticClock = true
                    self.clockSourceLabel = "合成单调时钟"
                    self.audioPlayer = nil
                    self.syntheticClock.reset(to: clampedStart)
                    self.currentTime = clampedStart
                    self.updateLatestAudioTime(clampedStart)
                    self.appendLog("[ane] 片源无音轨，启用合成单调时钟驱动渲染")
                } else {
                    self.usesSyntheticClock = false
                    self.clockSourceLabel = "AVPlayer音频"
                    let item: AVPlayerItem
                    if let sourceAudio = await Self.selectPlayableAudioTrack(from: audioTracks) {
                        do {
                            let audioComposition = AVMutableComposition()
                            guard let compTrack = audioComposition.addMutableTrack(
                                withMediaType: .audio,
                                preferredTrackID: kCMPersistentTrackID_Invalid
                            ) else {
                                throw NSError(domain: "GlassMPV.OpticalFlow", code: -101, userInfo: [
                                    NSLocalizedDescriptionKey: "无法创建纯音频合成轨道"
                                ])
                            }
                            let loadedRange = (try? await sourceAudio.load(.timeRange)) ?? CMTimeRange(start: .zero, duration: assetDuration)
                            let validRange: CMTimeRange
                            if loadedRange.duration.isValid && loadedRange.duration.seconds > 0 {
                                validRange = loadedRange
                            } else {
                                validRange = CMTimeRange(start: .zero, duration: assetDuration)
                            }
                            try compTrack.insertTimeRange(validRange, of: sourceAudio, at: .zero)
                            item = AVPlayerItem(asset: audioComposition)
                            self.appendLog("[ane] 已构建纯音轨 AVMutableComposition，避免音频播放器抢占硬解会话")
                        } catch {
                            self.appendLog("[ane][warn] 纯音轨合成失败，回退 URL 并禁用视频轨: \(Self.formatDetailedError(error))")
                            let fallbackItem = AVPlayerItem(url: url)
                            for pTrack in fallbackItem.tracks where pTrack.assetTrack?.mediaType == .video {
                                pTrack.isEnabled = false
                            }
                            item = fallbackItem
                        }
                    } else {
                        let fallbackItem = AVPlayerItem(url: url)
                        for pTrack in fallbackItem.tracks where pTrack.assetTrack?.mediaType == .video {
                            pTrack.isEnabled = false
                        }
                        item = fallbackItem
                    }
                    guard self.isTokenValid(token) else { return }
                    let player = AVPlayer(playerItem: item)
                    player.rate = 0
                    self.audioPlayer = player

                    let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
                    self.timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
                        let seconds = time.seconds.isFinite ? time.seconds : 0
                        Task { @MainActor [weak self] in
                            self?.currentTime = seconds
                        }
                    }

                    if clampedStart > 0.1 {
                        let targetCM = CMTime(seconds: clampedStart, preferredTimescale: 600)
                        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                            player.seek(to: targetCM, toleranceBefore: .zero, toleranceAfter: .zero) { _ in
                                continuation.resume()
                            }
                        }
                        guard self.isTokenValid(token) else { return }
                        self.currentTime = clampedStart
                        self.updateLatestAudioTime(clampedStart)
                    } else {
                        self.updateLatestAudioTime(0)
                    }
                }

                let prefer10Bit = Self.shouldPrefer10Bit(from: trackMetrics)
                if enableInterpolation {
                    self.pipelineStatusText = "正在预热 ANE 光流缓冲..."
                    self.startPipeline(
                        url: url,
                        width: Int(abs(naturalSize.width)),
                        height: Int(abs(naturalSize.height)),
                        sourceFPS: srcFps,
                        startSeconds: clampedStart,
                        spatial2x: effectiveSpatial2x,
                        targetFPS: targetFPS,
                        prefer10Bit: prefer10Bit,
                        token: token
                    )
                } else {
                    self.pipelineStatusText = "正在预热原生硬解直通..."
                    self.startPassthroughPipeline(
                        url: url,
                        sourceFPS: srcFps,
                        startSeconds: clampedStart,
                        prefer10Bit: prefer10Bit,
                        token: token
                    )
                }
            } catch {
                self.isPaused = true
                self.isLoadingPipeline = false
                self.pipelineStatusText = ""
                let detailed = Self.formatDetailedError(error)
                self.appendLog("[ane][error] 加载轨道信息失败: \(detailed)")
                self.errorMessage = "媒体轨道加载失败（\(detailed)）"
            }
        }
    }

    @MainActor
    func togglePlayPause() {
        if isFFmpegStream { toggleFFmpegPlayPause(); return }
        if usesSyntheticClock {
            if isPaused {
                isPaused = false
                syncDisplayLinkState()
                startActiveClockIfNeeded()
            } else {
                syntheticClock.pause()
                currentTime = syntheticClock.currentTime()
                isPaused = true
                syncDisplayLinkState()
            }
            return
        }

        guard audioPlayer != nil else { return }
        if isPaused {
            if let renderer = displayLayer?.sampleBufferRenderer,
               renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
                renderer.flush()
                if let tb = displayTimebase {
                    CMTimebaseSetTime(tb, time: .zero)
                    CMTimebaseSetRate(tb, rate: 1.0)
                }
            }
            isPaused = false
            syncDisplayLinkState()
            startActiveClockIfNeeded()
        } else {
            audioPlayer?.pause()
            isPaused = true
            syncDisplayLinkState()
        }
    }

    @MainActor
    func pause() {
        if isFFmpegStream { pauseFFmpeg(); return }
        if usesSyntheticClock {
            syntheticClock.pause()
            currentTime = syntheticClock.currentTime()
        } else {
            audioPlayer?.pause()
        }
        isPaused = true
        syncDisplayLinkState()
        flushPublishedTelemetryIfNeeded(force: true)
    }

    @MainActor
    func setSpeed(_ speed: Double) {
        if isFFmpegStream { setFFmpegSpeed(speed); return }
        playbackSpeed = Float(speed)
        if usesSyntheticClock {
            syntheticClock.setRate(speed)
            return
        }
        if !isPaused && isPipelineReadyToPlay {
            audioPlayer?.rate = playbackSpeed
        }
        applySpeedChangeToPipeline(speed)
    }

    @MainActor
    func setRemoteSeekPendingSnapshots(isPending: Bool, resetClockAndLead: Bool = false) {
        bufferLock.lock()
        if resetClockAndLead {
            remoteDecodeLeadSnapshotSeconds = 0
            remoteActiveClockSnapshotPTS = -1
        }
        remoteIsSeekPendingSnapshot = isPending
        bufferLock.unlock()
    }

    @MainActor
    func seek(to seconds: Double) {
        if isFFmpegStream { seekFFmpeg(to: seconds); return }
        guard let url = currentURL else { return }
        let clamped = duration > 0 ? max(0, min(seconds, duration)) : max(0, seconds)
        isPipelineReadyToPlay = false
        isLoadingPipeline = true
        pipelineStatusText = "正在重定位并预热光流..."
        currentTime = clamped
        updateLatestAudioTime(clamped)

        if isRemoteStream {
            let token = currentSessionToken()
            remoteSeekGeneration &+= 1
            let seekGen = remoteSeekGeneration
            remoteClockGuard.beginSeek(targetPTS: clamped)
            lastRemoteSamplePTS = -1
            lastRemoteClockPTS = -1
            lastRemoteRawSourceBuffer = nil
            remoteDecodeLeadSeconds = 0
            rawLatestAVDeltaMs = nil
            latestAVDeltaMs = nil
            lastRemotePresentedHostTime = 0
            remoteConsecutiveLookaheadMissTicks = 0
            remoteDisplayTickCount = 0
            remoteDisplayTickAccumMs = 0
            remoteCadenceGuard.reset()
            didLogFirstRemoteFrame = false
            isRemoteOutputStalled = false
            presentedTimestamps.removeAll()
            rawActualOutputFPS = 0
            clearBufferedFrames()
            setRemoteSeekPendingSnapshots(isPending: true, resetClockAndLead: true)
            remoteFlowWorker?.reset()
            displayLayer?.sampleBufferRenderer.flush(removingDisplayedImage: false, completionHandler: nil)

            if usesSyntheticClock {
                syntheticClock.pause()
                syntheticClock.seek(to: clamped)
                remoteClockGuard.completeSeek()
                setRemoteSeekPendingSnapshots(isPending: false)
            } else if let audioPlayer {
                audioPlayer.rate = 0
                let targetCM = CMTime(seconds: clamped, preferredTimescale: 600)
                let seekTolerance = CMTime(seconds: 0.5, preferredTimescale: 600)
                audioPlayer.seek(to: targetCM, toleranceBefore: seekTolerance, toleranceAfter: seekTolerance) { [weak self] finished in
                    Task { @MainActor [weak self] in
                        guard let self,
                              self.remoteSeekGeneration == seekGen,
                              self.isTokenValid(token) else { return }
                        if self.remoteClockGuard.isSeekPending {
                            self.remoteClockGuard.completeSeek()
                            self.lastRemoteSamplePTS = -1
                            self.lastRemoteClockPTS = -1
                            self.lastRemoteRawSourceBuffer = nil
                            self.remoteDecodeLeadSeconds = 0
                            self.rawLatestAVDeltaMs = nil
                            self.latestAVDeltaMs = nil
                            self.lastRemotePresentedHostTime = 0
                            self.remoteConsecutiveLookaheadMissTicks = 0
                            self.remoteDisplayTickCount = 0
                            self.remoteDisplayTickAccumMs = 0
                            self.clearBufferedFrames()
                            self.setRemoteSeekPendingSnapshots(isPending: false, resetClockAndLead: true)
                            self.remoteCadenceGuard.reset()
                            self.remoteFlowWorker?.reset()
                            self.flushPublishedTelemetryIfNeeded(force: true)
                        }
                    }
                }
            } else {
                remoteClockGuard.completeSeek()
                setRemoteSeekPendingSnapshots(isPending: false)
            }

            isLoadingPipeline = false
            pipelineStatusText = ""
            isPipelineReadyToPlay = true
            startActiveClockIfNeeded()
            scheduleRemoteVideoWatchdog(token: token)
            flushPublishedTelemetryIfNeeded(force: true)
            return
        }

        if usesSyntheticClock {
            syntheticClock.pause()
            syntheticClock.seek(to: clamped)
        } else if let audioPlayer {
            audioPlayer.rate = 0
            let targetCM = CMTime(seconds: clamped, preferredTimescale: 600)
            audioPlayer.seek(to: targetCM, toleranceBefore: .zero, toleranceAfter: .zero)
        }

        clearBufferedFrames()
        displayLayer?.sampleBufferRenderer.flush(removingDisplayedImage: false, completionHandler: nil)

        let token = rotateToken()
        let interpEnabled = self.isInterpolationEnabled
        let targetFPS = self.requestedTargetFPS
        let spatial2x = interpEnabled && self.enableSpatial2xUpscale && targetFPS.allowsSpatial2x
        let knownSourceFPS = self.sourceFPS
        self.effectiveTargetFPS = targetFPS

        Task { @MainActor [weak self] in
            guard let self, self.isTokenValid(token) else { return }
            let asset = AVURLAsset(url: url)
            guard let tracks = try? await asset.loadTracks(withMediaType: .video),
                  let videoTrack = await Self.selectPrimaryVideoTrack(from: tracks) else { return }
            let nominalRate = (try? await videoTrack.load(.nominalFrameRate)) ?? 0
            let naturalSize = (try? await videoTrack.load(.naturalSize)) ?? .zero
            let formatDescriptions = (try? await videoTrack.load(.formatDescriptions)) ?? []
            let trackMetrics = Self.extractTrackMetrics(from: formatDescriptions.first, naturalSize: naturalSize)
            let prefer10Bit = Self.shouldPrefer10Bit(from: trackMetrics)
            let resolvedSourceFPS = nominalRate > 0 ? Double(nominalRate) : (knownSourceFPS > 1.0 ? knownSourceFPS : 24.0)
            let resolvedTargetFPS = interpEnabled ? targetFPS.effectiveTargetFPS(sourceFPS: resolvedSourceFPS) : resolvedSourceFPS
            self.sourceFPS = resolvedSourceFPS
            self.interpolatedFPS = resolvedTargetFPS
            if interpEnabled {
                let queueLimits = OpticalFlowResolutionPlanner.recommendedQueueLimits(targetFPS: resolvedTargetFPS)
                self.updateQueueLimits(maxQueued: queueLimits.maxQueued, prebuffer: queueLimits.prebuffer)
            } else {
                self.activeBackendLabel = "原帧率直通"
                self.updateQueueLimits(maxQueued: 24, prebuffer: 6)
            }
            self.syncDisplayLinkState()
            guard self.isTokenValid(token) else { return }
            if interpEnabled {
                self.startPipeline(
                    url: url,
                    width: Int(abs(naturalSize.width)),
                    height: Int(abs(naturalSize.height)),
                    sourceFPS: resolvedSourceFPS,
                    startSeconds: clamped,
                    spatial2x: spatial2x,
                    targetFPS: targetFPS,
                    prefer10Bit: prefer10Bit,
                    token: token
                )
            } else {
                self.startPassthroughPipeline(
                    url: url,
                    sourceFPS: resolvedSourceFPS,
                    startSeconds: clamped,
                    prefer10Bit: prefer10Bit,
                    token: token
                )
            }
        }
    }

    @MainActor
    func selectAudioTrack(at index: Int) {
        if isFFmpegStream { selectFFmpegAudioTrack(at: index); return }
        guard let group = activeAudibleGroup,
              index >= 0, index < group.options.count,
              let item = audioPlayer?.currentItem else {
            return
        }
        item.select(group.options[index], in: group)
        selectedAudioTrackIndex = index
        appendLog("[audio] 切换音轨 -> \(group.options[index].displayName)")
    }

    @MainActor
    func seekRelative(_ delta: Double) {
        seek(to: currentTime + delta)
    }

    @MainActor
    func stop() {
        stopInternal(preservingCallbacks: false)
    }

    @MainActor
    func stopInternal(preservingCallbacks: Bool = false) {
        let hadActiveSession = (
            currentURL != nil
            || displayLink != nil
            || audioPlayer != nil
            || isLoadingPipeline
            || isPipelineReadyToPlay
            || !isPaused
        )
        currentURL = nil
        _ = rotateToken()
        displayLink?.invalidate()
        displayLink = nil
        if let observer = timeObserver {
            audioPlayer?.removeTimeObserver(observer)
            timeObserver = nil
        }
        if let out = remoteVideoOutput {
            audioPlayer?.currentItem?.remove(out)
        }
        audioPlayer?.pause()
        audioPlayer?.currentItem?.cancelPendingSeeks()
        audioPlayer?.currentItem?.asset.cancelLoading()
        audioPlayer?.replaceCurrentItem(with: nil)
        audioPlayer = nil
        syntheticClock.reset(to: 0)
        usesSyntheticClock = false
        clockSourceLabel = "AVPlayer音频"
        activeBackendLabel = "--"
        effectiveTargetFPS = requestedTargetFPS
        updateQueueLimits(maxQueued: 24, prebuffer: 6)
        videoTransform = .identity
        displayContainer?.applyVideoTransform(.identity)
        clearBufferedFrames()
        bufferLock.lock()
        didAttachDisplayLayer = (displayLayer != nil)
        bufferLock.unlock()
        displayLayer?.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
        presentedTimestamps.removeAll()
        lastFPSPublishTimestamp = 0
        lastCurrentTimePublishTimestamp = 0
        resetRawTelemetryCounters()
        actualOutputFPS = 0
        currentTime = 0
        duration = 0
        updateLatestAudioTime(0)
        videoWidth = 0
        videoHeight = 0
        videoCodec = ""
        bitDepthLabel = "--"
        hdrLabel = "SDR"
        isHDRContent = false
        isDolbyVisionContent = false
        rawHDRTransferName = nil
        isHDRActive = false
        clearColorFallbackMetadata()
        droppedFrames = 0; interpolatedFrameCount = 0; failedInterpolationCount = 0
        presentedFrameCount = 0; skippedInterpolationCount = 0
        averageInterpolationMs = 0; latestAVDeltaMs = nil
        sceneCutCount = 0; flashBypassCount = 0; flowCollapseCount = 0; flowAnomalyCount = 0; bufferStallCount = 0
        peakOutlierRatio = 0; peakFBInconsistentRatio = 0
        dropLateCount = 0; dropBusyCount = 0; dropInputOverflowCount = 0; dropQueueOverflowCount = 0
        activePixelFormatLabel = "--"
        activeColorPipelineLabel = "BT.709 SDR"
        lastInterpolationError = nil
        isLoadingPipeline = false
        pipelineStatusText = ""
        isPipelineReadyToPlay = false
        isRemoteBuffering = false
        bufferedDurationSeconds = 0
        networkBytesPerSecond = 0
        isPaused = true
        lastDisplayTickHostTime = 0
        displayContainer?.updateProMotionLink(isActive: false, range: .default)
        displayContainer?.setMetalOverlayActive(false)
        _ = displayContainer?.configureMetalEDR(isHDRContent: false, isEDREnabled: false)
        metalEnhancerStorage?.releaseScalerResources()
        updatePlaybackActivity(isActive: false)
        resetBackgroundAndPiPState(preservingCallbacks: preservingCallbacks)
        remoteBufferingDebounceHolder.task?.cancel()
        remoteBufferingDebounceHolder.task = nil
        remoteWatchdogHolder.task?.cancel()
        remoteWatchdogHolder.task = nil
        remoteStatusObserver?.invalidate()
        remoteStatusObserver = nil
        remoteTimeControlObserver?.invalidate()
        remoteTimeControlObserver = nil
        remoteLoadedRangesObserver?.invalidate()
        remoteLoadedRangesObserver = nil
        remoteVideoOutput = nil
        bufferLock.lock()
        remoteInterpolationActiveFlag = false
        remoteDecodeLeadSnapshotSeconds = 0
        remoteActiveClockSnapshotPTS = -1
        remoteIsSeekPendingSnapshot = false
        bufferLock.unlock()
        if let worker = remoteFlowWorker {
            remoteFlowWorker = nil
            worker.shutdown()
        }
        stopFFmpegSession()
        lastRemoteSamplePTS = -1
        lastRemoteClockPTS = -1
        lastRemoteRawSourceBuffer = nil
        remoteDecodeLeadSeconds = 0
        remotePacerLagSeconds = 0.110
        remoteLookaheadHits = 0
        remoteLookaheadMisses = 0
        remoteConsecutiveLookaheadMissTicks = 0
        remoteDisplayTickCount = 0
        remoteDisplayTickAccumMs = 0
        lastLookaheadLogHost = 0
        lastRemotePresentedHostTime = 0
        remoteCadenceGuard.reset()
        remoteClockGuard.reset()
        remoteSeekGeneration &+= 1
        didLogFirstRemoteFrame = false
        if !preservingCallbacks {
            onRemoteVideoTrackUnplayable = nil
            onRemoteStreamFailed = nil
        }
        currentHTTPHeaders = [:]
        if isRemoteStream {
            LocalHTTPStreamProxy.shared.cancelActiveChunkCaches()
        }
        isRemoteStream = false
        displayTitle = ""
        activeStreamLabel = ""
        availableAudioTracks = []
        selectedAudioTrackIndex = nil
        activeAudibleGroup = nil
        if let prevEnd = endObserverHolder.observer {
            NotificationCenter.default.removeObserver(prevEnd)
            endObserverHolder.observer = nil
        }
        lastRawPresentedBuffer = nil
        lastRawPresentedPTS = 0
        previousDistinctPresentedBuffer = nil
        lastCapturedFrameContext = nil
        metalEnhancerStorage?.reset()
        if !preservingCallbacks {
            metalEnhancerStorage = nil
            URLCache.shared.removeAllCachedResponses()
        }
        isComparingOriginalQuality = false
        qualityCompareMode = .off
        activeQualityPipelineLabel = "关闭"
        averageQualityEnhanceMs = 0
        UIApplication.shared.isIdleTimerDisabled = false
        if hadActiveSession {
            appendLog("[ane] 光流核已停止")
        }
    }

    @MainActor
    func updatePlaybackActivity(isActive: Bool) {
        let needsLatencyCritical = (effectiveTargetFPS == .fps120)
        if isActive {
            if playbackActivityHolder.token != nil && activeActivityIncludesLatencyCritical == needsLatencyCritical {
                return
            }
            if let existing = playbackActivityHolder.token {
                ProcessInfo.processInfo.endActivity(existing)
                playbackActivityHolder.token = nil
            }
            let opts: ProcessInfo.ActivityOptions = needsLatencyCritical
                ? [.userInitiated, .latencyCritical, .idleDisplaySleepDisabled]
                : [.userInitiated, .idleDisplaySleepDisabled]
            playbackActivityHolder.token = ProcessInfo.processInfo.beginActivity(
                options: opts,
                reason: "GlassMPV Real-Time ANE Optical Flow"
            )
            activeActivityIncludesLatencyCritical = needsLatencyCritical
        } else if let token = playbackActivityHolder.token {
            ProcessInfo.processInfo.endActivity(token)
            playbackActivityHolder.token = nil
            activeActivityIncludesLatencyCritical = false
        }
    }

    @MainActor
    func startActiveClockIfNeeded() {
        syncDisplayLinkState()
        guard displayLayer != nil, isPipelineReadyToPlay, !isPaused else { return }
        if usesSyntheticClock {
            if !syntheticClock.isRunning {
                syntheticClock.start(rate: Double(playbackSpeed))
            }
        } else if let audioPlayer, audioPlayer.rate == 0 {
            audioPlayer.rate = playbackSpeed
        }
    }

    @MainActor
    func syncDisplayLinkState() {
        let shouldKeepDisplayLinkActive = (!isPaused && currentURL != nil)
        let shouldBoostPlayback = (shouldKeepDisplayLinkActive && isInterpolationEnabled)
        UIApplication.shared.isIdleTimerDisabled = shouldKeepDisplayLinkActive
        updatePlaybackActivity(isActive: shouldBoostPlayback)
        let targetRate: Double
        if !isInterpolationEnabled {
            targetRate = sourceFPS > 1.0 ? sourceFPS : 24.0
        } else if interpolatedFPS > 0 {
            targetRate = interpolatedFPS
        } else {
            targetRate = effectiveTargetFPS.effectiveTargetFPS(sourceFPS: sourceFPS)
        }
        let scaledTargetRate = resolvedDisplayTargetRateForCurrentSpeed(baseTargetRate: targetRate)
        let maxScreenFPS = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first?.screen.maximumFramesPerSecond ?? 120
        let range = OpticalFlowResolutionPlanner.recommendedDisplayFrameRateRange(
            targetFPS: scaledTargetRate,
            isInterpolationEnabled: isInterpolationEnabled,
            maxScreenFPS: maxScreenFPS,
            isLowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled
        )
        let caRange = CAFrameRateRange(
            minimum: range.minimum,
            maximum: range.maximum,
            preferred: range.preferred
        )
        displayContainer?.updateProMotionLink(
            isActive: shouldKeepDisplayLinkActive,
            range: caRange
        )
        if let displayLink {
            displayLink.isPaused = isPaused || (displayContainer?.isProMotionLinkActive == true)
            displayLink.preferredFrameRateRange = caRange
        }
        syncBackgroundPiPTimerState()
        syncDisplayTimebaseRateForPiPIfNeeded()
    }

    @MainActor
    func appendLog(_ line: String) {
        let stamp = Self.logTimeFormatter.string(from: Date())
        diagnosticLogs.append("[\(stamp)] \(line)")
        if diagnosticLogs.count > 500 {
            diagnosticLogs.removeFirst(diagnosticLogs.count - 500)
        }
        CrashBlackboxRecorder.shared.record(category: "engine", message: line)
    }

    func logAsync(_ line: String) {
        Task { @MainActor [weak self] in
            self?.appendLog(line)
        }
    }

    func clearBufferedFrames() {
        bufferLock.lock()
        frameQueue.removeAll()
        remoteFrameQueue.removeAll()
        pendingFirstFrame = nil
        pendingUserSwitch = nil
        isReaderEOF = false
        lastEnqueuedPTS = 0
        bufferLock.unlock()
    }

    func startPipeline(
        url: URL,
        width: Int,
        height: Int,
        sourceFPS: Double,
        startSeconds: Double,
        spatial2x: Bool,
        targetFPS: OpticalFlowTargetFPS,
        prefer10Bit: Bool,
        token: UUID
    ) {
#if !targetEnvironment(simulator)
        let safeW = max(width, 2)
        let safeH = max(height, 2)
        Task.detached(priority: .high) { [weak self] in
            guard let self else { return }
            await self.runOpticalFlowTask(
                url: url,
                width: safeW,
                height: safeH,
                sourceFPS: sourceFPS,
                startSeconds: startSeconds,
                spatial2x: spatial2x,
                targetFPS: targetFPS,
                prefer10Bit: prefer10Bit,
                token: token
            )
        }
#endif
    }

#if !targetEnvironment(simulator)
    enum ActiveOpticalFlowConfiguration {
        case lowLatency(VTLowLatencyFrameInterpolationConfiguration)
        case frameRateConversion(VTFrameRateConversionConfiguration)

        var sourcePixelBufferAttributes: [String: Any] {
            switch self {
            case .lowLatency(let cfg):
                return cfg.sourcePixelBufferAttributes
            case .frameRateConversion(let cfg):
                return cfg.sourcePixelBufferAttributes
            }
        }

        var destinationPixelBufferAttributes: [String: Any] {
            switch self {
            case .lowLatency(let cfg):
                return cfg.destinationPixelBufferAttributes
            case .frameRateConversion(let cfg):
                return cfg.destinationPixelBufferAttributes
            }
        }

        func startSession(on processor: VTFrameProcessor) throws {
            switch self {
            case .lowLatency(let cfg):
                try processor.startSession(configuration: cfg)
            case .frameRateConversion(let cfg):
                try processor.startSession(configuration: cfg)
            }
        }
    }

    struct ActivatedOpticalFlowSession: @unchecked Sendable {
        let candidateIndex: Int
        let candidate: OpticalFlowCandidate
        let configuration: ActiveOpticalFlowConfiguration
        let processor: VTFrameProcessor
        let pixelFormat: OSType
        let sourceNormPool: CVPixelBufferPool?
        let sourceTransferSession: VTPixelTransferSession?
        let destPool: CVPixelBufferPool
        let transferSession: VTPixelTransferSession?
    }

    final class OpticalFlowPipelineState: @unchecked Sendable {
        var configuration: ActiveOpticalFlowConfiguration
        var processor: VTFrameProcessor
        var candidates: [OpticalFlowCandidate]
        var candidateIndex: Int
        var activeCandidate: OpticalFlowCandidate
        var activeWidth: Int
        var activeHeight: Int
        var activeSpatial2x: Bool
        var pixelFormat: OSType
        let prefer10Bit: Bool
        var requestedSpatial2x: Bool
        var sourceWidth: Int
        var sourceHeight: Int
        var sourceFPS: Double
        var requestedTargetFPS: OpticalFlowTargetFPS
        var activeTargetFPS: OpticalFlowTargetFPS
        var phaseScheduler: OpticalFlowPhaseScheduler
        var budgetGuard: OpticalFlowBudgetGuard
        var forceNormalizeSource: Bool
        var sourceNormPool: CVPixelBufferPool?
        var sourceTransferSession: VTPixelTransferSession?
        var destPool: CVPixelBufferPool
        var transferSession: VTPixelTransferSession?
        var previousBuffer: CVPixelBuffer?
        var previousPTS: CMTime = .invalid
        var localSuccessCount: Int = 0
        var localBatchCount: Int = 0
        var localConsecutiveFailures: Int = 0
        var totalInterpolationMs: Double = 0
        var didCheckActualDimensions: Bool = false
        var didStartAudioClock: Bool = false
        var didLogCatchUp: Bool = false
        var didCachePendingFirstFrame: Bool = false
        var frcNeedsRandomSubmission: Bool = true
        var interpolationExhausted: Bool = false
        var didRetryWithNormalizationOnCurrentCandidate: Bool = false
        var awaitingClockCatchUpAfterSwitch: Bool = false
        var expectedDecodeDimensions: (width: Int, height: Int)? = nil
        var isCatchingUpToClock: Bool = false
        var lastPairReadyHostTime: CFTimeInterval = 0
        var lastObservedThermalState: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState
        var lastObservedLowPowerMode: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled

        init(
            configuration: ActiveOpticalFlowConfiguration,
            processor: VTFrameProcessor,
            candidates: [OpticalFlowCandidate],
            candidateIndex: Int,
            activeCandidate: OpticalFlowCandidate,
            activeWidth: Int,
            activeHeight: Int,
            activeSpatial2x: Bool,
            pixelFormat: OSType,
            prefer10Bit: Bool,
            requestedSpatial2x: Bool,
            sourceWidth: Int,
            sourceHeight: Int,
            sourceFPS: Double,
            requestedTargetFPS: OpticalFlowTargetFPS,
            activeTargetFPS: OpticalFlowTargetFPS,
            forceNormalizeSource: Bool,
            sourceNormPool: CVPixelBufferPool?,
            sourceTransferSession: VTPixelTransferSession?,
            destPool: CVPixelBufferPool,
            transferSession: VTPixelTransferSession?
        ) {
            self.configuration = configuration
            self.processor = processor
            self.candidates = candidates
            self.candidateIndex = candidateIndex
            self.activeCandidate = activeCandidate
            self.activeWidth = activeWidth
            self.activeHeight = activeHeight
            self.activeSpatial2x = activeSpatial2x
            self.pixelFormat = pixelFormat
            self.prefer10Bit = prefer10Bit
            self.requestedSpatial2x = requestedSpatial2x
            self.sourceWidth = sourceWidth
            self.sourceHeight = sourceHeight
            self.sourceFPS = sourceFPS
            self.requestedTargetFPS = requestedTargetFPS
            self.activeTargetFPS = activeTargetFPS
            self.phaseScheduler = OpticalFlowPhaseScheduler(targetTier: activeTargetFPS, sourceFPS: sourceFPS)
            self.budgetGuard = OpticalFlowBudgetGuard()
            self.forceNormalizeSource = forceNormalizeSource
            self.sourceNormPool = sourceNormPool
            self.sourceTransferSession = sourceTransferSession
            self.destPool = destPool
            self.transferSession = transferSession
        }

        func cleanup() {
            processor.endSession()
            if let sourceTransferSession {
                VTPixelTransferSessionInvalidate(sourceTransferSession)
                self.sourceTransferSession = nil
            }
            if let transferSession {
                VTPixelTransferSessionInvalidate(transferSession)
                self.transferSession = nil
            }
        }
    }

    private func runOpticalFlowTask(
        url: URL,
        width: Int,
        height: Int,
        sourceFPS: Double,
        startSeconds: Double,
        spatial2x: Bool,
        targetFPS: OpticalFlowTargetFPS,
        prefer10Bit: Bool,
        token: UUID
    ) async {
        do {
            let safeSourceFPS = (sourceFPS.isFinite && sourceFPS > 1.0) ? sourceFPS : 24.0
            let startingTier = targetFPS
            var resolvedTier = startingTier
            var candidates: [OpticalFlowCandidate] = []
            var activatedOpt: ActivatedOpticalFlowSession?
            var currentTier: OpticalFlowTargetFPS? = startingTier

            while let tier = currentTier {
                let tierSpatial2x = spatial2x && tier.allowsSpatial2x && !SuperResolutionPolicy.isAlready4K(width: width, height: height)
                let tierCandidates = buildCandidatePlanForDevice(
                    sourceWidth: width,
                    sourceHeight: height,
                    requestedSpatial2x: tierSpatial2x,
                    targetFPS: tier,
                    sourceFPS: safeSourceFPS
                )
                if let session = activateCandidate(
                    in: tierCandidates,
                    startingAt: 0,
                    prefer10Bit: prefer10Bit
                ) {
                    resolvedTier = tier
                    candidates = tierCandidates
                    activatedOpt = session
                    break
                }
                currentTier = tier.nextLowerTier
            }

            guard let activated = activatedOpt else {
                logAsync("[ane] 无法初始化 VideoToolbox 光流配置（源 \(width)×\(height), 目标 \(targetFPS.shortBadge)）")
                Task { @MainActor [weak self] in
                    self?.activeBackendLabel = "不可用"
                    self?.isLoadingPipeline = false
                    self?.pipelineStatusText = ""
                    self?.errorMessage = "无法初始化 VideoToolbox 光流配置（\(width)×\(height)）。"
                }
                return
            }

            let finalTier = resolvedTier
            let resolvedTargetFPS = finalTier.effectiveTargetFPS(sourceFPS: safeSourceFPS)
            let isHeavyFormat = OpticalFlowResolutionPlanner.isHeavyPixelFormat(activated.pixelFormat)
            let queueLimits = OpticalFlowResolutionPlanner.recommendedQueueLimits(
                targetFPS: resolvedTargetFPS,
                isHeavyPixelFormat: isHeavyFormat
            )
            updateQueueLimits(maxQueued: queueLimits.maxQueued, prebuffer: queueLimits.prebuffer)
            if finalTier != targetFPS {
                logAsync("[ane][fallback] 目标档位 \(targetFPS.shortBadge) 已调整至 \(finalTier.shortBadge)")
                Task { @MainActor [weak self] in
                    guard let self, self.isTokenValid(token) else { return }
                    self.effectiveTargetFPS = finalTier
                    self.interpolatedFPS = resolvedTargetFPS
                    self.syncDisplayLinkState()
                }
            }

            let targetDecodeDims = OpticalFlowResolutionPlanner.recommendedDecodeDimensions(
                sourceWidth: width,
                sourceHeight: height,
                forOpticalFlow: true
            )
            let resolvedPixFmtString = Self.fourCCString(activated.pixelFormat)
            let initialForceNorm = (width != activated.candidate.width || height != activated.candidate.height)
            let decodeHint = targetDecodeDims.map { "\($0.width)×\($0.height)" } ?? "源尺寸"
            logAsync("[ane] 光流会话启动: 源 \(width)×\(height) (解码目标 \(decodeHint)) -> 后端 \(activated.candidate.displayLabel), target=\(resolvedTier.shortBadge), pixFmt=\(resolvedPixFmtString), forceNorm=\(initialForceNorm), prefer10Bit=\(prefer10Bit)")

            Task { @MainActor [weak self] in
                guard let self, self.isTokenValid(token) else { return }
                self.activeBackendLabel = activated.candidate.displayLabel
                self.enableSpatial2xUpscale = activated.candidate.spatial2x
                if self.bitDepthLabel == "--" {
                    let parsed = PlaybackHUDMetrics.parseBitDepth(fromPixelFormat: resolvedPixFmtString)
                    if parsed != "--" {
                        self.bitDepthLabel = parsed
                    }
                }
            }

            let initialSpatial2x = spatial2x && resolvedTier.allowsSpatial2x && !SuperResolutionPolicy.isAlready4K(width: width, height: height)
            let state = OpticalFlowPipelineState(
                configuration: activated.configuration,
                processor: activated.processor,
                candidates: candidates,
                candidateIndex: activated.candidateIndex,
                activeCandidate: activated.candidate,
                activeWidth: activated.candidate.width,
                activeHeight: activated.candidate.height,
                activeSpatial2x: activated.candidate.spatial2x,
                pixelFormat: activated.pixelFormat,
                prefer10Bit: prefer10Bit,
                requestedSpatial2x: initialSpatial2x,
                sourceWidth: width,
                sourceHeight: height,
                sourceFPS: safeSourceFPS,
                requestedTargetFPS: targetFPS,
                activeTargetFPS: resolvedTier,
                forceNormalizeSource: initialForceNorm,
                sourceNormPool: activated.sourceNormPool,
                sourceTransferSession: activated.sourceTransferSession,
                destPool: activated.destPool,
                transferSession: activated.transferSession
            )
            state.expectedDecodeDimensions = targetDecodeDims
            defer { state.cleanup() }

            let decodePipe = OpticalFlowDecodedFramePipe(capacity: 8)
            let initialStatePixelFormat = state.pixelFormat
            let forcedPassthrough = isPassthroughForced(for: url)

            let producerTask = Task.detached(priority: .high) { [weak self] in
                guard let self else {
                    decodePipe.finishProducer(error: nil)
                    return
                }
                var activeReader: AVAssetReader?
                var holder: VTDecompressionSessionHolder?
                defer {
                    holder?.invalidate()
                    activeReader?.cancelReading()
                }
                do {
                    let asset = AVURLAsset(url: url)
                    let tracks = try await asset.loadTracks(withMediaType: .video)
                    guard let videoTrack = await Self.selectPrimaryVideoTrack(from: tracks) else {
                        decodePipe.finishProducer(error: NSError(domain: "GlassMPV.OpticalFlow", code: -102, userInfo: [
                            NSLocalizedDescriptionKey: "未找到视频轨道，请检查视频格式。"
                        ]))
                        return
                    }
                    let trackFormatDescriptions = (try? await videoTrack.load(.formatDescriptions)) ?? []
                    let fallbackTrackDesc = trackFormatDescriptions.first

                    var primaryError: Error?
                    var openedReader: (reader: AVAssetReader, output: AVAssetReaderTrackOutput, tierLabel: String, pixelFormat: OSType)?
                    if forcedPassthrough {
                        self.logAsync("[ane] 命中片源透传缓存，跳过常规 AVAssetReader 直走压缩透传硬解")
                    } else {
                        do {
                            openedReader = try self.openAssetReaderWithFallback(
                                asset: asset,
                                videoTrack: videoTrack,
                                startSeconds: startSeconds,
                                preferredPixelFormat: initialStatePixelFormat,
                                prefer10Bit: prefer10Bit,
                                targetDimensions: targetDecodeDims
                            )
                        } catch {
                            primaryError = error
                            self.markPassthroughRequired(for: url)
                        }
                    }

                    var decodedAnyPrimaryFrame = false
                    if let openedReader {
                        let reader = openedReader.reader
                        let trackOutput = openedReader.output
                        activeReader = reader

                        while reader.status == .reading {
                            if !self.isTokenValid(token) || Task.isCancelled {
                                reader.cancelReading()
                                decodePipe.discardAllAndClose()
                                return
                            }
                            guard let sample = trackOutput.copyNextSampleBuffer(),
                                  let currentBuffer = CMSampleBufferGetImageBuffer(sample) else {
                                break
                            }
                            decodedAnyPrimaryFrame = true
                            let currentPTS = CMSampleBufferGetPresentationTimeStamp(sample)
                            let sent = await decodePipe.send(
                                OpticalFlowSendableFrame(pts: currentPTS, buffer: currentBuffer)
                            )
                            if !sent {
                                reader.cancelReading()
                                return
                            }
                        }

                        if !decodedAnyPrimaryFrame && reader.status == .failed && self.isTokenValid(token) {
                            primaryError = reader.error ?? primaryError
                            self.markPassthroughRequired(for: url)
                        }
                    }

                    let shouldUsePassthroughFallback = forcedPassthrough
                        || (openedReader == nil)
                        || (!decodedAnyPrimaryFrame && activeReader?.status == .failed && self.isTokenValid(token))

                    if shouldUsePassthroughFallback {
                        if !forcedPassthrough {
                            let reasonText = Self.formatDetailedError(primaryError)
                            self.logAsync("[ane][warn] 常规 AVAssetReader 全档位失败，切换压缩透传 + VTDecompressionSession 硬解兜底: \(reasonText)")
                        }

                        let passthrough = try self.openCompressedPassthroughReader(
                            asset: asset,
                            videoTrack: videoTrack,
                            startSeconds: startSeconds
                        )
                        let passthroughReader = passthrough.reader
                        let passthroughOutput = passthrough.output
                        activeReader = passthroughReader

                        var reorderBuffer = OpticalFlowPTSReorderBuffer<CVPixelBuffer>(maxDepth: 6)
                        var decodedSuccessFrames = 0
                        var loggedDecodeFailure = false

                        while passthroughReader.status == .reading {
                            if !self.isTokenValid(token) || Task.isCancelled {
                                passthroughReader.cancelReading()
                                decodePipe.discardAllAndClose()
                                return
                            }
                            guard let sample = passthroughOutput.copyNextSampleBuffer() else {
                                break
                            }
                            guard CMSampleBufferGetDataBuffer(sample) != nil else {
                                continue
                            }

                            if holder == nil {
                                guard let rawDesc = CMSampleBufferGetFormatDescription(sample) ?? fallbackTrackDesc else {
                                    passthroughReader.cancelReading()
                                    throw NSError(domain: "GlassMPV.OpticalFlow.Decompress", code: -202, userInfo: [
                                        NSLocalizedDescriptionKey: "压缩透传流缺少视频格式描述，无法建立硬解兜底"
                                    ])
                                }
                                let leadingData = HEVCFormatNormalizer.copyLeadingData(from: sample)
                                guard let created = self.createDecompressionSessionWithFallback(
                                    rawDesc: rawDesc,
                                    fallbackSampleData: leadingData,
                                    preferredPixelFormat: initialStatePixelFormat,
                                    prefer10Bit: prefer10Bit,
                                    targetDimensions: targetDecodeDims
                                ) else {
                                    passthroughReader.cancelReading()
                                    throw NSError(domain: "GlassMPV.OpticalFlow.Decompress", code: -203, userInfo: [
                                        NSLocalizedDescriptionKey: "VTDecompressionSession 硬解兜底全部候选均失败 (\(HEVCFormatNormalizer.describeFormat(rawDesc)))"
                                    ])
                                }
                                holder = created
                            }

                            guard let activeHolder = holder else { continue }
                            var decodeResult = activeHolder.decode(sampleBuffer: sample)
                            if decodedSuccessFrames == 0 && decodeResult.decodeStatus != noErr && activeHolder.isHardwareScaled {
                                self.logAsync("[ane][warn] 硬件缩放硬解(\(activeHolder.strategy))首帧返回 \(decodeResult.decodeStatus)，自动回退源分辨率硬解")
                                let retryDesc = CMSampleBufferGetFormatDescription(sample) ?? activeHolder.formatDescription
                                let retryLeading = HEVCFormatNormalizer.copyLeadingData(from: sample)
                                activeHolder.invalidate()
                                holder = self.createDecompressionSessionWithFallback(
                                    rawDesc: retryDesc,
                                    fallbackSampleData: retryLeading,
                                    preferredPixelFormat: initialStatePixelFormat,
                                    prefer10Bit: prefer10Bit,
                                    targetDimensions: nil
                                )
                                if let retryHolder = holder {
                                    decodeResult = retryHolder.decode(sampleBuffer: sample)
                                }
                            }
                            if (decodeResult.decodeStatus != noErr || decodeResult.drained.lastStatus != noErr),
                               !loggedDecodeFailure,
                               decodedSuccessFrames == 0 {
                                loggedDecodeFailure = true
                                self.logAsync("[ane][warn] VTDecompressionSession 解码异常状态 decode=\(decodeResult.decodeStatus), callback=\(decodeResult.drained.lastStatus), strategy=\(holder?.strategy ?? activeHolder.strategy)")
                            }

                            for frame in decodeResult.drained.frames {
                                guard frame.pts.isValid, frame.pts.seconds.isFinite else { continue }
                                decodedSuccessFrames += 1
                                reorderBuffer.insert(pts: frame.pts.seconds, frame: frame.buffer)
                                while let ready = reorderBuffer.popNextIfReady() {
                                    if startSeconds > 0.1 && ready.pts < startSeconds - 0.05 {
                                        continue
                                    }
                                    let sent = await decodePipe.send(
                                        OpticalFlowSendableFrame(
                                            pts: CMTime(seconds: ready.pts, preferredTimescale: 600),
                                            buffer: ready.frame
                                        )
                                    )
                                    if !sent {
                                        passthroughReader.cancelReading()
                                        return
                                    }
                                }
                            }
                        }

                        if passthroughReader.status != .failed && self.isTokenValid(token) && !Task.isCancelled {
                            if let activeHolder = holder {
                                let tail = activeHolder.waitForAsyncFrames()
                                for frame in tail.frames {
                                    guard frame.pts.isValid, frame.pts.seconds.isFinite else { continue }
                                    decodedSuccessFrames += 1
                                    reorderBuffer.insert(pts: frame.pts.seconds, frame: frame.buffer)
                                }
                            }
                            for ready in reorderBuffer.drainAll() {
                                if !self.isTokenValid(token) || Task.isCancelled {
                                    return
                                }
                                if startSeconds > 0.1 && ready.pts < startSeconds - 0.05 {
                                    continue
                                }
                                let sent = await decodePipe.send(
                                    OpticalFlowSendableFrame(
                                        pts: CMTime(seconds: ready.pts, preferredTimescale: 600),
                                        buffer: ready.frame
                                    )
                                )
                                if !sent {
                                    return
                                }
                            }
                        }
                    }

                    if let activeReader, activeReader.status == .failed && self.isTokenValid(token) {
                        let readerErr = activeReader.error ?? NSError(domain: "GlassMPV.OpticalFlow.Reader", code: -204, userInfo: [
                            NSLocalizedDescriptionKey: "AVAssetReader 读取失败"
                        ])
                        decodePipe.finishProducer(error: readerErr)
                    } else {
                        decodePipe.finishProducer(error: nil)
                    }
                } catch {
                    decodePipe.finishProducer(error: error)
                }
            }
            defer {
                decodePipe.discardAllAndClose()
                producerTask.cancel()
            }

            var producerFailureError: Error?
            consumeLoop: while true {
                if !isTokenValid(token) {
                    break consumeLoop
                }
                var sleepAccumulatedMs: Double = 0
                while queuedCount() >= readMaxQueuedFrames() && !hasPendingUserSwitch() {
                    if !isTokenValid(token) {
                        break consumeLoop
                    }
                    let sleepStart = CACurrentMediaTime()
                    try? await Task.sleep(for: .milliseconds(8))
                    sleepAccumulatedMs += (CACurrentMediaTime() - sleepStart) * 1000.0
                }
                switch await decodePipe.receive() {
                case .frame(let decoded):
                    let nowHost = CACurrentMediaTime()
                    let pairActiveMs = state.lastPairReadyHostTime > 0
                        ? max(0, (nowHost - state.lastPairReadyHostTime) * 1000.0 - sleepAccumulatedMs)
                        : 0
                    try await processDecodedFrame(
                        SendablePixelBuffer(buffer: decoded.buffer),
                        currentPTS: decoded.pts,
                        state: state,
                        token: token,
                        pairActiveMs: pairActiveMs
                    )
                    state.lastPairReadyHostTime = CACurrentMediaTime()
                case .finished(let err):
                    producerFailureError = err
                    break consumeLoop
                }
            }

            guard isTokenValid(token) else { return }

            if let producerFailureError {
                let errDesc = Self.formatDetailedError(producerFailureError)
                logAsync("[ane][error] AVAssetReader 读取异常终止: \(errDesc)")
                if !state.didStartAudioClock {
                    Task { @MainActor [weak self] in
                        self?.isLoadingPipeline = false
                        self?.pipelineStatusText = ""
                        self?.errorMessage = "光流解码异常：\(errDesc)"
                    }
                }
            } else {
                markReaderEOF()

                if !state.didStartAudioClock && queuedCount() > 0 {
                    state.didStartAudioClock = true
                    Task { @MainActor [weak self] in
                        guard let self, self.isTokenValid(token) else { return }
                        self.isPipelineReadyToPlay = true
                        self.pipelineStatusText = ""
                        self.startActiveClockIfNeeded()
                    }
                } else if queuedCount() == 0 && !state.didStartAudioClock {
                    Task { @MainActor [weak self] in
                        self?.isLoadingPipeline = false
                        self?.pipelineStatusText = ""
                    }
                }
            }
        } catch {
            let desc = Self.formatDetailedError(error)
            logAsync("[ane][error] 光流插帧运行异常：\(desc)")
            Task { @MainActor [weak self] in
                self?.isLoadingPipeline = false
                self?.pipelineStatusText = ""
                self?.errorMessage = "光流插帧运行异常：\(desc)"
            }
        }
    }
#endif

    @MainActor
    @objc func onDisplayTick() {
        let hostTick = CACurrentMediaTime()
        if hostTick - lastDisplayTickHostTime < 0.003 {
            return
        }
        lastDisplayTickHostTime = hostTick

        guard let layer = displayLayer else { return }
        if isInterpolationEnabled && !isPaused && !(displayContainer?.isMetalOverlayActive ?? false) {
            displayContainer?.pulseProMotionCommit()
        }

        if isFFmpegStream { handleFFmpegDisplayTick(on: layer); return }
        if isRemoteStream {
            handleRemoteDisplayTick(on: layer)
            return
        }

        let now: Double
        if usesSyntheticClock {
            now = syntheticClock.currentTime()
            let hostNow = CACurrentMediaTime()
            if hostNow - lastCurrentTimePublishTimestamp >= 0.25 {
                lastCurrentTimePublishTimestamp = hostNow
                currentTime = now
            }
        } else if let audioPlayer {
            if let item = audioPlayer.currentItem {
                for pTrack in item.tracks where pTrack.isEnabled && pTrack.assetTrack?.mediaType == .video {
                    pTrack.isEnabled = false
                }
            }
            let audioNow = audioPlayer.currentTime().seconds
            guard audioNow.isFinite else { return }
            now = audioNow
        } else {
            return
        }

        updateLatestAudioTime(now)

        var droppedInTick = 0
        var frameToPresent: CVPixelBuffer?
        var presentedPTS: Double?
        let interpolationActive = isInterpolationEnabled
        bufferLock.lock()
        let paceResult = OpticalFlowFramePacer.dequeueNextFrame(
            from: &frameQueue,
            now: now,
            isInterpolationEnabled: interpolationActive,
            maxLateGraceSeconds: currentRemoteLateGraceSeconds()
        )
        frameToPresent = paceResult.frame
        presentedPTS = paceResult.presentedPTS
        droppedInTick = paceResult.droppedCount
        let remainingQueueCount = frameQueue.count
        let eofReached = isReaderEOF
        let lastPTS = lastEnqueuedPTS
        bufferLock.unlock()

        if let presentedPTS {
            rawLatestAVDeltaMs = (presentedPTS - now) * 1000.0
        }

        if droppedInTick > 0 {
            rawDroppedFrames += Int64(droppedInTick)
        }

        if let buffer = frameToPresent {
            presentFrame(buffer, ptsSeconds: now, on: layer)
        } else if presentedPTS != nil || droppedInTick > 0 {
            flushPublishedTelemetryIfNeeded()
        }

        if isPipelineReadyToPlay,
           !isPaused,
           eofReached,
           remainingQueueCount == 0,
           rawPresentedFrameCount > 0 {
            let reachedDurationEnd = duration > 0 && now >= duration - 0.05
            let passedLastFrame = lastPTS > 0 && now >= lastPTS + 0.08
            if reachedDurationEnd || passedLastFrame {
                if isLoopingEnabled {
                    appendLog("[ane] 播放到达末尾，自动循环重播")
                    seek(to: 0)
                } else {
                    pause()
                    onPlaybackFinished?()
                }
            }
        }
    }


    @MainActor
    func updatePresentedFrameMetrics(isRefresh: Bool, enhanceMs: Double) {
        rawQualityEnhanceMs = enhanceMs
        guard !isRefresh else {
            flushPublishedTelemetryIfNeeded(force: true)
            return
        }
        let wasFirstFrame = (rawPresentedFrameCount == 0)
        rawPresentedFrameCount += 1
        if isLoadingPipeline {
            isLoadingPipeline = false
            pipelineStatusText = ""
        }
        let nowMedia = CACurrentMediaTime()
        presentedTimestamps.append(nowMedia)
        presentedTimestamps.removeAll { nowMedia - $0 > 1.0 }
        if presentedTimestamps.count >= 2, let first = presentedTimestamps.first {
            let span = nowMedia - first
            if span > 0.05 {
                rawActualOutputFPS = Double(presentedTimestamps.count - 1) / span
            }
        }
        flushPublishedTelemetryIfNeeded(force: wasFirstFrame)
    }

    @MainActor
    func presentFlowWarpedFrame(
        prevBuffer: CVPixelBuffer,
        currBuffer: CVPixelBuffer,
        forwardFlow: CVPixelBuffer,
        backwardFlow: CVPixelBuffer,
        phase: Float,
        flowSignX: Float = 1.0,
        flowSignY: Float = 1.0,
        isNormalizedUV: Bool = false,
        ptsSeconds: Double,
        on layer: AVSampleBufferDisplayLayer
    ) {
        lastRawPresentedBuffer = currBuffer
        lastRawPresentedPTS = ptsSeconds

        let activeCompareMode: VideoEnhancementCompareMode
        if isComparingOriginalQuality || qualityCompareMode == .original {
            activeCompareMode = .original
        } else {
            activeCompareMode = qualityCompareMode
        }

        if !shouldBypassMetalForBackgroundOrPiP,
           Self.canUseMetalDirectPath(
               isDolbyVision: isDolbyVisionContent,
               isHDRContent: isHDRContent,
               pixelFormat: CVPixelBufferGetPixelFormatType(currBuffer)
           ),
           let container = displayContainer {
            let liveOutputFPS = max(rawActualOutputFPS, interpolatedFPS > 0 ? interpolatedFPS : 60.0)
            let metalCap = SampleBufferDisplayContainerView.recommendedFlowWarpMetalMaxLongSide(
                sourceWidth: CVPixelBufferGetWidth(currBuffer),
                sourceHeight: CVPixelBufferGetHeight(currBuffer),
                outputFPS: liveOutputFPS,
                hasQualityEnhancement: videoEnhancementPreset != .off
            )
            container.updateMetalMaxLongSide(metalCap)
            let edrConfig = resolveMetalEDRConfig(for: currBuffer)
            let edrHeadroom = container.configureMetalEDR(
                isHDRContent: isHDRContent,
                isEDREnabled: isEDREnabled,
                transferMode: edrConfig.transferMode,
                masteringDisplayColorVolume: edrConfig.mdcv,
                contentLightLevelInfo: edrConfig.clli
            )
            let status = metalEnhancer.renderFlowWarpedToLayerStatus(
                prevBuffer: prevBuffer,
                currBuffer: currBuffer,
                forwardFlow: forwardFlow,
                backwardFlow: backwardFlow,
                phase: phase,
                flowSignX: flowSignX,
                flowSignY: flowSignY,
                isNormalizedUV: isNormalizedUV,
                on: container.metalLayer,
                preset: videoEnhancementPreset,
                strength: videoEnhancementStrength,
                aspectFill: isAspectFill,
                compareMode: activeCompareMode,
                outputFPS: liveOutputFPS,
                thermalState: ProcessInfo.processInfo.thermalState,
                edrHeadroom: edrHeadroom,
                useSystemToneMapEDR: container.hasSystemEDRMetadata
            )
            switch status {
            case .rendered:
                container.setMetalOverlayActive(true)
                if activeQualityPipelineLabel != metalEnhancer.activePipelineLabel {
                    activeQualityPipelineLabel = metalEnhancer.activePipelineLabel
                }
                updatePresentedFrameMetrics(isRefresh: false, enhanceMs: metalEnhancer.averageProcessMs)
                return
            case .skippedBusy:
                recordRenderBusyDrop()
                container.setMetalOverlayActive(true)
                return
            case .unavailable:
                break
            }
        }

        presentFrame(currBuffer, ptsSeconds: ptsSeconds, on: layer)
    }

    @MainActor
    func presentMetalFlowWarpedFrame(
        prevBuffer: CVPixelBuffer,
        currBuffer: CVPixelBuffer,
        forwardFlow: SendableMetalTexture,
        backwardFlow: SendableMetalTexture,
        phase: Float,
        isSceneCut: Bool,
        ptsSeconds: Double,
        on layer: AVSampleBufferDisplayLayer
    ) {
        if let last = lastRawPresentedBuffer, last !== currBuffer {
            previousDistinctPresentedBuffer = last
        }
        lastRawPresentedBuffer = currBuffer
        lastRawPresentedPTS = ptsSeconds
        lastCapturedFrameContext = CapturedInterpolationFrameContext(
            prevBuffer: prevBuffer,
            currBuffer: currBuffer,
            interpolatedBuffer: nil,
            forwardFlow: forwardFlow,
            backwardFlow: backwardFlow,
            phase: phase,
            isSceneCut: isSceneCut,
            backendLabel: activeBackendLabel,
            ptsSeconds: ptsSeconds,
            statsSummary: String(
                format: "cuts=%d anom=%d peakOut=%.1f%% peakFB=%.1f%%",
                rawSceneCutCount,
                rawFlowAnomalyCount,
                rawPeakOutlierRatio * 100.0,
                rawPeakFBInconsistentRatio * 100.0
            )
        )
        updateActiveRenderFormatTelemetry(for: currBuffer, edrActive: displayContainer?.isMetalEDRActive ?? false)

        let activeCompareMode: VideoEnhancementCompareMode
        if isComparingOriginalQuality || qualityCompareMode == .original {
            activeCompareMode = .original
        } else {
            activeCompareMode = qualityCompareMode
        }

        if !shouldBypassMetalForBackgroundOrPiP,
           Self.canUseMetalDirectPath(
               isDolbyVision: isDolbyVisionContent,
               isHDRContent: isHDRContent,
               pixelFormat: CVPixelBufferGetPixelFormatType(currBuffer)
           ),
           let container = displayContainer {
            let liveOutputFPS = max(rawActualOutputFPS, interpolatedFPS > 0 ? interpolatedFPS : 60.0)
            let metalCap = SampleBufferDisplayContainerView.recommendedFlowWarpMetalMaxLongSide(
                sourceWidth: CVPixelBufferGetWidth(currBuffer),
                sourceHeight: CVPixelBufferGetHeight(currBuffer),
                outputFPS: liveOutputFPS,
                hasQualityEnhancement: videoEnhancementPreset != .off
            )
            container.updateMetalMaxLongSide(metalCap)
            let edrConfig = resolveMetalEDRConfig(for: currBuffer)
            let edrHeadroom = container.configureMetalEDR(
                isHDRContent: isHDRContent,
                isEDREnabled: isEDREnabled,
                transferMode: edrConfig.transferMode,
                masteringDisplayColorVolume: edrConfig.mdcv,
                contentLightLevelInfo: edrConfig.clli
            )
            updateActiveRenderFormatTelemetry(for: currBuffer, edrActive: container.isMetalEDRActive)
            let status = metalEnhancer.renderFlowWarpedToLayerStatus(
                prevBuffer: prevBuffer,
                currBuffer: currBuffer,
                forwardFlowTexture: forwardFlow.texture,
                backwardFlowTexture: backwardFlow.texture,
                phase: phase,
                isSceneCut: isSceneCut,
                on: container.metalLayer,
                preset: videoEnhancementPreset,
                strength: videoEnhancementStrength,
                aspectFill: isAspectFill,
                compareMode: activeCompareMode,
                outputFPS: liveOutputFPS,
                thermalState: ProcessInfo.processInfo.thermalState,
                edrHeadroom: edrHeadroom,
                useSystemToneMapEDR: container.hasSystemEDRMetadata
            )
            switch status {
            case .rendered:
                container.setMetalOverlayActive(true)
                if activeQualityPipelineLabel != metalEnhancer.activePipelineLabel {
                    activeQualityPipelineLabel = metalEnhancer.activePipelineLabel
                }
                updatePresentedFrameMetrics(isRefresh: false, enhanceMs: metalEnhancer.averageProcessMs)
                return
            case .skippedBusy:
                recordRenderBusyDrop()
                container.setMetalOverlayActive(true)
                return
            case .unavailable:
                break
            }
        }

        presentFrame(currBuffer, ptsSeconds: ptsSeconds, on: layer)
    }

    @MainActor
    private func resolveMetalEDRConfig(for buffer: CVPixelBuffer) -> (transferMode: UInt32, mdcv: Data?, clli: Data?) {
        var transferMode = MetalVideoEnhancer.transferModeCode(on: buffer)
        let fallback = readColorFallbackMetadata()
        if transferMode == 0 && isHDRContent {
            if let tf = fallback.transferFunction as String? {
                let lower = tf.lowercased()
                if lower.contains("hlg") || lower.contains("b67") || lower.contains("2100") {
                    transferMode = 2
                } else if lower.contains("2084") || lower.contains("pq") {
                    transferMode = 1
                }
            }
            if transferMode == 0 {
                transferMode = 1
            }
        }
        let mdcv = (CVBufferCopyAttachment(buffer, kCVImageBufferMasteringDisplayColorVolumeKey, nil) as? Data)
            ?? (fallback.masteringDisplayColorVolume as Data?)
        let clli = (CVBufferCopyAttachment(buffer, kCVImageBufferContentLightLevelInfoKey, nil) as? Data)
            ?? (fallback.contentLightLevelInfo as Data?)
        return (transferMode, mdcv, clli)
    }

    @MainActor
    func updateActiveRenderFormatTelemetry(for buffer: CVPixelBuffer, edrActive: Bool) {
        let fmtStr = Self.fourCCString(CVPixelBufferGetPixelFormatType(buffer))
        if !fmtStr.isEmpty && activePixelFormatLabel != fmtStr {
            activePixelFormatLabel = fmtStr
        }
        let matrixCode = MetalVideoEnhancer.colorMatrixCode(on: buffer)
        let transferCode = MetalVideoEnhancer.transferModeCode(on: buffer)
        let matrixName = (matrixCode == 2) ? "BT.2020" : ((matrixCode == 1) ? "BT.601" : "BT.709")
        let transferName = (transferCode == 1) ? "PQ" : ((transferCode == 2) ? "HLG" : "SDR")
        let targetName = edrActive ? "EDR(rgba16Float)" : "SDR(bgra8Unorm)"
        let pipeline = "\(matrixName) \(transferName) -> \(targetName)"
        if activeColorPipelineLabel != pipeline {
            activeColorPipelineLabel = pipeline
        }
    }

    @MainActor
    func captureCurrentFrameDiagnosticQuadPNG() -> Data? {
        guard let context = lastCapturedFrameContext else {
            return nil
        }
        return FlowDiagnosticSnapshotBuilder.buildQuadPNG(context: context, enhancer: metalEnhancer)
    }

    @MainActor
    func presentFrame(
        _ buffer: CVPixelBuffer,
        ptsSeconds: Double,
        on layer: AVSampleBufferDisplayLayer,
        isRefresh: Bool = false,
        detailPrevRaw: CVPixelBuffer? = nil,
        detailCurrRaw: CVPixelBuffer? = nil,
        detailPhase: Float = 1.0
    ) {
        if !isRefresh {
            if let last = lastRawPresentedBuffer, last !== buffer {
                previousDistinctPresentedBuffer = last
            }
            lastCapturedFrameContext = CapturedInterpolationFrameContext(
                prevBuffer: previousDistinctPresentedBuffer ?? lastRawPresentedBuffer ?? buffer,
                currBuffer: buffer,
                interpolatedBuffer: buffer,
                forwardFlow: nil,
                backwardFlow: nil,
                phase: 0.5,
                isSceneCut: false,
                backendLabel: activeBackendLabel,
                ptsSeconds: ptsSeconds,
                statsSummary: "\(videoWidth)×\(videoHeight) fps=\(String(format: "%.1f", rawActualOutputFPS))"
            )
        }
        lastRawPresentedBuffer = buffer
        lastRawPresentedPTS = ptsSeconds
        updateActiveRenderFormatTelemetry(for: buffer, edrActive: displayContainer?.isMetalEDRActive ?? false)

        let displayBuffer: CVPixelBuffer
        let activeCompareMode: VideoEnhancementCompareMode
        if isComparingOriginalQuality || qualityCompareMode == .original {
            activeCompareMode = .original
        } else {
            activeCompareMode = qualityCompareMode
        }

        let bufLong = max(CVPixelBufferGetWidth(buffer), CVPixelBufferGetHeight(buffer))
        let origLong = max(videoWidth, videoHeight)
        let isDownsampledOpticalFlow = isInterpolationEnabled && origLong > 0 && (bufLong * 100 < origLong * 85)

        let allowMetalBuffer = !shouldBypassMetalForBackgroundOrPiP && Self.canUseMetalDirectPath(
            isDolbyVision: isDolbyVisionContent,
            isHDRContent: isHDRContent,
            pixelFormat: CVPixelBufferGetPixelFormatType(buffer)
        )
        if allowMetalBuffer { seedDisplayLayerForPiPIfNeeded(buffer) }
        let wantsHighFPSMetalPassthrough = allowMetalBuffer
            && isInterpolationEnabled
            && (isDownsampledOpticalFlow
                || effectiveTargetFPS == .fps60
                || effectiveTargetFPS == .fps120
                || activeBackendLabel.contains("GPU光流")
                || (effectiveTargetFPS == .x2 && origLong > 1920))

        if videoEnhancementPreset != .off || wantsHighFPSMetalPassthrough {
            let enhancer = metalEnhancer
            let liveOutputFPS = isInterpolationEnabled
                ? max(rawActualOutputFPS, interpolatedFPS > 0 ? interpolatedFPS : 48.0)
                : max(sourceFPS, 24.0)
            let thermalNow = ProcessInfo.processInfo.thermalState
            let upscaleBudget = VideoEnhancementPlanner.effectiveUpscaleBudget(
                outputFPS: liveOutputFPS,
                thermalState: thermalNow
            )

            if allowMetalBuffer,
               (activeCompareMode != .original || wantsHighFPSMetalPassthrough),
               let container = displayContainer {
                let allowMetalCapRaise = isDownsampledOpticalFlow
                    || (isInterpolationEnabled && origLong > 1920)
                    || ((videoEnhancementPreset == .lowResSuperRes || videoEnhancementPreset == .animeLineArt) && upscaleBudget.allowSpatialUpscale)
                let metalCap = SampleBufferDisplayContainerView.recommendedMetalMaxLongSide(
                    outputFPS: liveOutputFPS,
                    allowSpatialUpscale: allowMetalCapRaise
                )
                container.updateMetalMaxLongSide(metalCap)
                let edrConfig = resolveMetalEDRConfig(for: buffer)
                let edrHeadroom = container.configureMetalEDR(
                    isHDRContent: isHDRContent,
                    isEDREnabled: isEDREnabled,
                    transferMode: edrConfig.transferMode,
                    masteringDisplayColorVolume: edrConfig.mdcv,
                    contentLightLevelInfo: edrConfig.clli
                )
                updateActiveRenderFormatTelemetry(for: buffer, edrActive: container.isMetalEDRActive)
                let renderStatus = enhancer.renderToLayerStatus(
                    buffer,
                    on: container.metalLayer,
                    preset: videoEnhancementPreset,
                    strength: videoEnhancementStrength,
                    aspectFill: isAspectFill,
                    compareMode: activeCompareMode,
                    outputFPS: liveOutputFPS,
                    thermalState: thermalNow,
                    allowPassthrough: wantsHighFPSMetalPassthrough,
                    autoOpticalFlowUpscale: isDownsampledOpticalFlow,
                    edrHeadroom: edrHeadroom,
                    useSystemToneMapEDR: container.hasSystemEDRMetadata,
                    detailPrevRawBuffer: detailPrevRaw,
                    detailCurrRawBuffer: detailCurrRaw,
                    detailPhase: detailPhase
                )
                switch renderStatus {
                case .rendered:
                    container.setMetalOverlayActive(true)
                    if activeQualityPipelineLabel != enhancer.activePipelineLabel {
                        activeQualityPipelineLabel = enhancer.activePipelineLabel
                    }
                    let reportedEnhanceMs = (activeCompareMode == .original)
                        ? 0
                        : enhancer.averageProcessMs
                    updatePresentedFrameMetrics(isRefresh: isRefresh, enhanceMs: reportedEnhanceMs)
                    return
                case .skippedBusy:
                    recordRenderBusyDrop()
                    container.setMetalOverlayActive(true)
                    return
                case .unavailable:
                    break
                }
            }

            displayContainer?.setMetalOverlayActive(false)
            if videoEnhancementPreset != .off {
                displayBuffer = enhancer.process(
                    buffer,
                    preset: videoEnhancementPreset,
                    strength: videoEnhancementStrength,
                    isHDRContent: isHDRContent,
                    isDolbyVision: isDolbyVisionContent,
                    bypassForComparison: activeCompareMode == .original,
                    compareMode: activeCompareMode,
                    outputFPS: liveOutputFPS,
                    thermalState: thermalNow
                )
                if activeQualityPipelineLabel != enhancer.activePipelineLabel {
                    activeQualityPipelineLabel = enhancer.activePipelineLabel
                }
                rawQualityEnhanceMs = enhancer.averageProcessMs
            } else {
                displayBuffer = buffer
                if activeQualityPipelineLabel != "关闭" {
                    activeQualityPipelineLabel = "关闭"
                }
                rawQualityEnhanceMs = 0
            }
        } else {
            displayContainer?.setMetalOverlayActive(false)
            displayBuffer = buffer
            if activeQualityPipelineLabel != "关闭" {
                activeQualityPipelineLabel = "关闭"
                rawQualityEnhanceMs = 0
                if averageQualityEnhanceMs != 0 {
                    averageQualityEnhanceMs = 0
                }
            }
        }
        guard let sampleBuffer = makeSampleBuffer(from: compositePiPSubtitleIfNeeded(displayBuffer), ptsSeconds: ptsSeconds) else { return }
        let renderer = layer.sampleBufferRenderer
        if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
            let reason = renderer.error?.localizedDescription ?? "requiresFlushToResumeDecoding"
            appendLog("[ane][renderer] 渲染器异常或需重置，执行 flush: \(reason)")
            renderer.flush()
            if let tb = displayTimebase {
                CMTimebaseSetTime(tb, time: .zero)
                CMTimebaseSetRate(tb, rate: 1.0)
            }
        }
        flushPiPRendererPeriodicallyIfNeeded(on: layer)
        if renderer.isReadyForMoreMediaData {
            renderer.enqueue(sampleBuffer)
            updatePresentedFrameMetrics(isRefresh: isRefresh, enhanceMs: rawQualityEnhanceMs)
        }
    }

    func rotateToken() -> UUID {
        let next = UUID()
        tokenLock.lock()
        sessionToken = next
        tokenLock.unlock()
        return next
    }

    func isTokenValid(_ token: UUID) -> Bool {
        tokenLock.lock()
        let valid = (sessionToken == token)
        tokenLock.unlock()
        return valid
    }

    func currentSessionToken() -> UUID {
        tokenLock.lock()
        let tok = sessionToken
        tokenLock.unlock()
        return tok
    }

    func queuedCount() -> Int {
        bufferLock.lock()
        let count = frameQueue.count + remoteFrameQueue.count
        bufferLock.unlock()
        return count
    }

    func updateQueueLimits(maxQueued: Int, prebuffer: Int) {
        bufferLock.lock()
        maxQueuedFrames = max(8, maxQueued)
        prebufferFrameTarget = max(2, min(prebuffer, maxQueuedFrames / 2))
        bufferLock.unlock()
    }

    func readMaxQueuedFrames() -> Int {
        bufferLock.lock()
        let value = maxQueuedFrames
        bufferLock.unlock()
        return value
    }

    @MainActor
    func currentQueueDepthSnapshot() -> Int {
        queuedCount()
    }

    func isPassthroughForced(for url: URL) -> Bool {
        let key = url.standardizedFileURL.path
        passthroughCacheLock.lock()
        let exists = passthroughRequiredURLKeys.contains(key)
        passthroughCacheLock.unlock()
        return exists
    }

    func markPassthroughRequired(for url: URL) {
        let key = url.standardizedFileURL.path
        passthroughCacheLock.lock()
        if passthroughRequiredURLKeys.count >= 32 {
            passthroughRequiredURLKeys.removeAll()
        }
        passthroughRequiredURLKeys.insert(key)
        passthroughCacheLock.unlock()
    }

    func enqueuePendingUserSwitch(target: OpticalFlowTargetFPS, spatial2x: Bool) {
        bufferLock.lock()
        pendingUserSwitch = (target: target, spatial2x: spatial2x)
        bufferLock.unlock()
    }

    func takePendingUserSwitch() -> (target: OpticalFlowTargetFPS, spatial2x: Bool)? {
        bufferLock.lock()
        let pending = pendingUserSwitch
        pendingUserSwitch = nil
        bufferLock.unlock()
        return pending
    }

    func hasPendingUserSwitch() -> Bool {
        bufferLock.lock()
        let hasPending = (pendingUserSwitch != nil)
        bufferLock.unlock()
        return hasPending
    }

    func readIsReaderEOF() -> Bool {
        bufferLock.lock()
        let eof = isReaderEOF
        bufferLock.unlock()
        return eof
    }

    func pruneExpiredFrames(before minPTS: Double) {
        bufferLock.lock()
        frameQueue.removeAll { $0.pts < minPTS }
        remoteFrameQueue.removeAll { $0.pts < minPTS }
        bufferLock.unlock()
    }

    func setColorFallbackMetadata(
        from formatDescription: CMFormatDescription?,
        trackMetrics: (width: Int, height: Int, codec: String, bitDepth: String, hdrTag: String, isHDR: Bool, isDolbyVision: Bool, transferName: String?)
    ) {
        var meta = TrackColorFallbackMetadata()
        meta.isHDR = trackMetrics.isHDR
        meta.isDolbyVision = trackMetrics.isDolbyVision
        if let desc = formatDescription,
           let ext = CMFormatDescriptionGetExtensions(desc) as? [String: Any] {
            if let primaries = ext[kCMFormatDescriptionExtension_ColorPrimaries as String] as? String {
                meta.colorPrimaries = primaries as CFString
            }
            if let transfer = ext[kCMFormatDescriptionExtension_TransferFunction as String] as? String {
                meta.transferFunction = transfer as CFString
            }
            if let matrix = ext[kCMFormatDescriptionExtension_YCbCrMatrix as String] as? String {
                meta.ycbcrMatrix = matrix as CFString
            }
            if let mdcv = ext[kCMFormatDescriptionExtension_MasteringDisplayColorVolume as String] as? Data {
                meta.masteringDisplayColorVolume = mdcv as CFData
            }
            if let clli = ext[kCMFormatDescriptionExtension_ContentLightLevelInfo as String] as? Data {
                meta.contentLightLevelInfo = clli as CFData
            }
            if let ave = ext[kCMFormatDescriptionExtension_AmbientViewingEnvironment as String] as? Data {
                meta.ambientViewingEnvironment = ave as CFData
            }
        }
        bufferLock.lock()
        colorFallbackMetadata = meta
        bufferLock.unlock()
    }

    func readColorFallbackMetadata() -> TrackColorFallbackMetadata {
        bufferLock.lock()
        let meta = colorFallbackMetadata
        bufferLock.unlock()
        return meta
    }

    func clearColorFallbackMetadata() {
        bufferLock.lock()
        colorFallbackMetadata = TrackColorFallbackMetadata()
        didInspectFirstDecodedColor = false
        bufferLock.unlock()
    }

    func inspectDecodedBufferColorOnceIfNeeded(_ buffer: CVPixelBuffer, token: UUID) {
        bufferLock.lock()
        let alreadyChecked = didInspectFirstDecodedColor
        if !alreadyChecked {
            didInspectFirstDecodedColor = true
        }
        bufferLock.unlock()
        guard !alreadyChecked else { return }

        let info = Self.inspectPixelBufferColorInfo(buffer)
        let fmtStr = Self.fourCCString(CVPixelBufferGetPixelFormatType(buffer))
        let primaries = (CVBufferCopyAttachment(buffer, kCVImageBufferColorPrimariesKey, nil) as? String) ?? "none"
        let matrix = (CVBufferCopyAttachment(buffer, kCVImageBufferYCbCrMatrixKey, nil) as? String) ?? "none"
        let hasMDCV = CVBufferCopyAttachment(buffer, kCVImageBufferMasteringDisplayColorVolumeKey, nil) != nil
        let hasCLLI = CVBufferCopyAttachment(buffer, kCVImageBufferContentLightLevelInfoKey, nil) != nil
        Task { @MainActor [weak self] in
            guard let self, self.isTokenValid(token) else { return }
            self.appendLog("[ane][color] 首帧色彩管线: fmt=\(fmtStr), primaries=\(primaries), transfer=\(info.transferName ?? "none"), matrix=\(matrix), mdcv=\(hasMDCV), clli=\(hasCLLI)")
            if let depth = info.bitDepth, (depth == "8-bit" || depth == "10-bit" || self.bitDepthLabel == "--") {
                self.bitDepthLabel = depth
            }
            if info.isHDR && !self.isHDRContent {
                self.isHDRContent = true
                if self.rawHDRTransferName == nil {
                    self.rawHDRTransferName = info.transferName
                }
                self.isHDRActive = self.isEDREnabled
                self.hdrLabel = PlaybackHUDMetrics.formatHDRTag(
                    isHDRContent: true,
                    transferName: self.rawHDRTransferName,
                    isHDRActive: self.isHDRActive,
                    isDolbyVision: self.isDolbyVisionContent
                )
            }
        }
    }

    nonisolated static func inspectPixelBufferColorInfo(
        _ buffer: CVPixelBuffer
    ) -> (isHDR: Bool, transferName: String?, bitDepth: String?) {
        let fmtStr = fourCCString(CVPixelBufferGetPixelFormatType(buffer))
        let parsedDepth = PlaybackHUDMetrics.parseBitDepth(fromPixelFormat: fmtStr)
        let transferRef = CVBufferCopyAttachment(buffer, kCVImageBufferTransferFunctionKey, nil)
        let transferName = transferRef as? String
        let lower = (transferName ?? "").lowercased()
        let isHDR = lower.contains("2084") || lower.contains("pq") || lower.contains("hlg") || lower.contains("2100")
        return (isHDR, transferName, parsedDepth == "--" ? nil : parsedDepth)
    }

    static func selectPrimaryVideoTrack(
        from tracks: [AVAssetTrack],
        isolation: isolated (any Actor)? = #isolation
    ) async -> AVAssetTrack? {
        guard tracks.count > 1 else { return tracks.first }
        var scored: [(track: AVAssetTrack, score: Double)] = []
        scored.reserveCapacity(tracks.count)
        for track in tracks {
            let isEnabled = (try? await track.load(.isEnabled)) ?? true
            let isPlayable = (try? await track.load(.isPlayable)) ?? true
            let rate = (try? await track.load(.nominalFrameRate)) ?? 0
            let size = (try? await track.load(.naturalSize)) ?? .zero
            let descs = (try? await track.load(.formatDescriptions)) ?? []
            var score = Double(abs(size.width * size.height))
            if !isEnabled { score *= 0.1 }
            if !isPlayable { score *= 0.25 }
            if rate > 1.0 { score += 1_000_000.0 }
            if let desc = descs.first {
                let sub = CMFormatDescriptionGetMediaSubType(desc)
                let fcc = fourCCString(sub).lowercased()
                if fcc == "jpeg" || fcc == "mjpa" || fcc == "png" {
                    score = -1.0
                } else if fcc == "dvh1" || fcc == "dvhe" {
                    score += 500_000.0
                }
            }
            scored.append((track: track, score: score))
        }
        return scored.max(by: { $0.score < $1.score })?.track ?? tracks.first
    }

    @MainActor
    static func selectPlayableAudioTrack(from tracks: [AVAssetTrack]) async -> AVAssetTrack? {
        guard tracks.count > 1 else { return tracks.first }
        for track in tracks {
            let isPlayable = (try? await track.load(.isPlayable)) ?? true
            let isEnabled = (try? await track.load(.isEnabled)) ?? true
            if isPlayable && isEnabled {
                return track
            }
        }
        return tracks.first
    }


    func readPrebufferFrameTarget() -> Int {
        bufferLock.lock()
        let value = prebufferFrameTarget
        bufferLock.unlock()
        return value
    }

    func enqueueDecodedFrame(pts: Double, buffer: CVPixelBuffer) {
        bufferLock.lock()
        frameQueue.append((pts: pts, buffer: buffer))
        if pts > lastEnqueuedPTS {
            lastEnqueuedPTS = pts
        }
        bufferLock.unlock()
    }

    func markReaderEOF() {
        bufferLock.lock()
        isReaderEOF = true
        bufferLock.unlock()
    }

    func updateLatestAudioTime(_ seconds: Double) {
        audioClockLock.lock()
        latestAudioTimeSeconds = seconds
        audioClockLock.unlock()
    }

    func readLatestAudioTime() -> Double {
        audioClockLock.lock()
        let val = latestAudioTimeSeconds
        audioClockLock.unlock()
        return val
    }

#if !targetEnvironment(simulator)
    static func queryDimensionBounds(
        for configType: any VTFrameProcessorConfiguration.Type
    ) -> OpticalFlowResolutionPlanner.DimensionBounds? {
        let minDims = configType.minimumDimensions
        let maxDims = configType.maximumDimensions
        guard minDims != nil || maxDims != nil else { return nil }
        return OpticalFlowResolutionPlanner.DimensionBounds(
            minWidth: Int(minDims?.width ?? 0),
            minHeight: Int(minDims?.height ?? 0),
            maxWidth: Int(maxDims?.width ?? 0),
            maxHeight: Int(maxDims?.height ?? 0)
        )
    }

    static func formatDimensionBounds(_ bounds: OpticalFlowResolutionPlanner.DimensionBounds?) -> String {
        guard let bounds else { return "none" }
        return "\(bounds.minWidth)x\(bounds.minHeight)..\(bounds.maxWidth)x\(bounds.maxHeight)"
    }

    func buildCandidatePlanForDevice(
        sourceWidth: Int,
        sourceHeight: Int,
        requestedSpatial2x: Bool,
        targetFPS: OpticalFlowTargetFPS,
        sourceFPS: Double
    ) -> [OpticalFlowCandidate] {
        let lowLatencySupported = VTLowLatencyFrameInterpolationConfiguration.isSupported
        let frcSupported = VTFrameRateConversionConfiguration.isSupported
        let llBounds = Self.queryDimensionBounds(for: VTLowLatencyFrameInterpolationConfiguration.self)
        let frcBounds = Self.queryDimensionBounds(for: VTFrameRateConversionConfiguration.self)
        let preferFRC = false
        let maxInterp = max(1, targetFPS.maxInterpolatedFramesPerPair(sourceFPS: sourceFPS))
        let allowSpatial = requestedSpatial2x && targetFPS.allowsSpatial2x
        let plan = OpticalFlowResolutionPlanner.buildCandidatePlan(
            sourceWidth: sourceWidth,
            sourceHeight: sourceHeight,
            requestedSpatial2x: allowSpatial,
            lowLatencySupported: lowLatencySupported,
            frcSupported: frcSupported,
            lowLatencyBounds: llBounds,
            frcBounds: frcBounds,
            preferFRC: preferFRC,
            maxInterpolatedFrames: maxInterp
        )
        let labels = plan.map(\.displayLabel).joined(separator: ", ")
        logAsync("[ane] 双后端探测: target=\(targetFPS.shortBadge)(preferFRC=\(preferFRC), maxInterp=\(maxInterp)), LowLatency=\(lowLatencySupported)(bounds=\(Self.formatDimensionBounds(llBounds))), FRC=\(frcSupported)(bounds=\(Self.formatDimensionBounds(frcBounds))), 候选=[\(labels)]")
        return plan
    }

    func instantiateConfiguration(for candidate: OpticalFlowCandidate) -> ActiveOpticalFlowConfiguration? {
        switch candidate.backend {
        case .lowLatency:
            if candidate.spatial2x {
                guard let cfg = VTLowLatencyFrameInterpolationConfiguration(
                    frameWidth: candidate.width,
                    frameHeight: candidate.height,
                    spatialScaleFactor: 2
                ) else {
                    return nil
                }
                return .lowLatency(cfg)
            }
            let exponent = OpticalFlowResolutionPlanner.lowLatencyExponent(
                forInterpolatedFrames: candidate.maxInterpolatedFrames
            )
            guard let cfg = VTLowLatencyFrameInterpolationConfiguration(
                frameWidth: candidate.width,
                frameHeight: candidate.height,
                numberOfInterpolatedFrames: exponent
            ) else {
                return nil
            }
            return .lowLatency(cfg)
        case .frameRateConversion:
            guard let cfg = VTFrameRateConversionConfiguration(
                frameWidth: candidate.width,
                frameHeight: candidate.height,
                usePrecomputedFlow: false,
                qualityPrioritization: .normal,
                revision: VTFrameRateConversionConfiguration.defaultRevision
            ) else {
                return nil
            }
            return .frameRateConversion(cfg)
        }
    }

    func activateCandidate(
        in candidates: [OpticalFlowCandidate],
        startingAt startIndex: Int,
        prefer10Bit: Bool
    ) -> ActivatedOpticalFlowSession? {
        guard startIndex < candidates.count else { return nil }
        for index in startIndex..<candidates.count {
            let candidate = candidates[index]
            guard let config = instantiateConfiguration(for: candidate) else {
                logAsync("[ane][warn] 候选 \(candidate.displayLabel) 配置构造返回 nil，跳过")
                continue
            }

            let processor = VTFrameProcessor()
            do {
                try config.startSession(on: processor)
            } catch {
                processor.endSession()
                logAsync("[ane][warn] 候选 \(candidate.displayLabel) startSession 失败: \(Self.formatDetailedError(error))")
                continue
            }

            let pixelFormat = resolveSourcePixelFormat(from: config, prefer10Bit: prefer10Bit)
            let isHeavy = OpticalFlowResolutionPlanner.isHeavyPixelFormat(pixelFormat)
            let hasSmaller720Candidate = candidates[(index + 1)...].contains {
                max($0.width, $0.height) <= 1280 && min($0.width, $0.height) <= 720
            }
            if candidate.backend == .frameRateConversion
                && candidate.maxInterpolatedFrames > 1
                && isHeavy
                && (max(candidate.width, candidate.height) > 1280 || min(candidate.width, candidate.height) > 720)
                && hasSmaller720Candidate {
                processor.endSession()
                logAsync("[ane][perf] FRC 多相插帧仅支持高带宽格式 \(Self.fourCCString(pixelFormat))，跳过 1080p 直接从 720p 候选起跑")
                continue
            }

            let sourceNormPool = try? makeSourceNormalizationPool(
                configuration: config,
                width: candidate.width,
                height: candidate.height,
                pixelFormat: pixelFormat,
                prefer10Bit: prefer10Bit
            )
            var sourceTransferSession: VTPixelTransferSession?
            VTPixelTransferSessionCreate(allocator: kCFAllocatorDefault, pixelTransferSessionOut: &sourceTransferSession)

            let destPool: CVPixelBufferPool
            do {
                destPool = try makeDestinationPool(
                    configuration: config,
                    fallbackWidth: candidate.spatial2x ? candidate.width * 2 : candidate.width,
                    fallbackHeight: candidate.spatial2x ? candidate.height * 2 : candidate.height,
                    fallbackFormat: pixelFormat,
                    prefer10Bit: prefer10Bit
                )
            } catch {
                processor.endSession()
                if let sourceTransferSession {
                    VTPixelTransferSessionInvalidate(sourceTransferSession)
                }
                logAsync("[ane][warn] 候选 \(candidate.displayLabel) 目标池创建失败: \(Self.formatDetailedError(error))")
                continue
            }

            var transferSession: VTPixelTransferSession?
            if candidate.spatial2x {
                VTPixelTransferSessionCreate(allocator: kCFAllocatorDefault, pixelTransferSessionOut: &transferSession)
            }

            return ActivatedOpticalFlowSession(
                candidateIndex: index,
                candidate: candidate,
                configuration: config,
                processor: processor,
                pixelFormat: pixelFormat,
                sourceNormPool: sourceNormPool,
                sourceTransferSession: sourceTransferSession,
                destPool: destPool,
                transferSession: transferSession
            )
        }
        return nil
    }

    func applyActivatedSession(
        _ activated: ActivatedOpticalFlowSession,
        to state: OpticalFlowPipelineState,
        token: UUID,
        reason: String
    ) {
        state.cleanup()
        state.configuration = activated.configuration
        state.processor = activated.processor
        state.candidateIndex = activated.candidateIndex
        state.activeCandidate = activated.candidate
        state.activeWidth = activated.candidate.width
        state.activeHeight = activated.candidate.height
        state.activeSpatial2x = activated.candidate.spatial2x
        state.pixelFormat = activated.pixelFormat
        state.sourceNormPool = activated.sourceNormPool
        state.sourceTransferSession = activated.sourceTransferSession
        state.destPool = activated.destPool
        state.transferSession = activated.transferSession
        state.previousBuffer = nil
        state.previousPTS = .invalid
        state.totalInterpolationMs = 0
        state.localBatchCount = 0
        state.localConsecutiveFailures = 0
        state.didRetryWithNormalizationOnCurrentCandidate = false
        state.frcNeedsRandomSubmission = true
        state.forceNormalizeSource = (state.sourceWidth != activated.candidate.width || state.sourceHeight != activated.candidate.height)

        Task { @MainActor [weak self] in
            guard let self, self.isTokenValid(token) else { return }
            self.activeBackendLabel = activated.candidate.displayLabel
            self.enableSpatial2xUpscale = activated.candidate.spatial2x
        }
        logAsync("[ane] 激活光流后端(\(reason)): \(activated.candidate.displayLabel), pixFmt=\(Self.fourCCString(activated.pixelFormat)), forceNorm=\(state.forceNormalizeSource)")
    }

    func canDowngradeResolution(in state: OpticalFlowPipelineState) -> Bool {
        let currentArea = state.activeWidth * state.activeHeight
        let nextStart = state.candidateIndex + 1
        guard nextStart < state.candidates.count else { return false }
        return state.candidates[nextStart...].contains { ($0.width * $0.height) < currentArea }
    }

    func downgradeResolutionIfPossible(
        state: OpticalFlowPipelineState,
        token: UUID,
        reason: String
    ) -> Bool {
        let currentArea = state.activeWidth * state.activeHeight
        let nextStart = state.candidateIndex + 1
        guard nextStart < state.candidates.count,
              let targetIdx = state.candidates[nextStart...].firstIndex(where: { ($0.width * $0.height) < currentArea }),
              let activated = activateCandidate(
                  in: state.candidates,
                  startingAt: targetIdx,
                  prefer10Bit: state.prefer10Bit
              ) else {
            return false
        }
        logAsync("[ane][budget] \(reason): \(state.activeCandidate.displayLabel) -> \(activated.candidate.displayLabel)")
        applyActivatedSession(activated, to: state, token: token, reason: reason)
        let resolvedTargetFPS = state.activeTargetFPS.effectiveTargetFPS(sourceFPS: state.sourceFPS)
        let queueLimits = OpticalFlowResolutionPlanner.recommendedQueueLimits(
            targetFPS: resolvedTargetFPS,
            isHeavyPixelFormat: OpticalFlowResolutionPlanner.isHeavyPixelFormat(activated.pixelFormat)
        )
        updateQueueLimits(maxQueued: queueLimits.maxQueued, prebuffer: queueLimits.prebuffer)
        state.phaseScheduler.reset()
        state.awaitingClockCatchUpAfterSwitch = true
        return true
    }

    func canDowngradeTargetFPS(in state: OpticalFlowPipelineState) -> Bool {
        state.activeTargetFPS.nextLowerTier != nil
    }

    func downgradeTargetFPSIfPossible(
        state: OpticalFlowPipelineState,
        token: UUID,
        reason: String
    ) -> Bool {
        var nextTierOpt = state.activeTargetFPS.nextLowerTier
        while let tier = nextTierOpt {
            if downgradeTargetFPS(to: tier, state: state, token: token, reason: reason) {
                return true
            }
            nextTierOpt = tier.nextLowerTier
        }
        return false
    }

    func downgradeTargetFPS(
        to targetTier: OpticalFlowTargetFPS,
        state: OpticalFlowPipelineState,
        token: UUID,
        reason: String
    ) -> Bool {
        var candidateTierOpt: OpticalFlowTargetFPS? = targetTier
        while let tier = candidateTierOpt {
            let tierCandidates = buildCandidatePlanForDevice(
                sourceWidth: state.sourceWidth,
                sourceHeight: state.sourceHeight,
                requestedSpatial2x: false,
                targetFPS: tier,
                sourceFPS: state.sourceFPS
            )
            if let activated = activateCandidate(
                in: tierCandidates,
                startingAt: 0,
                prefer10Bit: state.prefer10Bit
            ) {
                let previousTier = state.activeTargetFPS
                let resolvedTargetFPS = tier.effectiveTargetFPS(sourceFPS: state.sourceFPS)
                let queueLimits = OpticalFlowResolutionPlanner.recommendedQueueLimits(
                    targetFPS: resolvedTargetFPS,
                    isHeavyPixelFormat: OpticalFlowResolutionPlanner.isHeavyPixelFormat(activated.pixelFormat)
                )
                updateQueueLimits(maxQueued: queueLimits.maxQueued, prebuffer: queueLimits.prebuffer)
                state.candidates = tierCandidates
                state.activeTargetFPS = tier
                state.phaseScheduler = OpticalFlowPhaseScheduler(targetTier: tier, sourceFPS: state.sourceFPS)
                state.awaitingClockCatchUpAfterSwitch = true
                applyActivatedSession(activated, to: state, token: token, reason: reason)
                Task { @MainActor [weak self] in
                    guard let self, self.isTokenValid(token) else { return }
                    self.effectiveTargetFPS = tier
                    self.interpolatedFPS = resolvedTargetFPS
                    self.syncDisplayLinkState()
                }
                logAsync("[ane][budget] \(reason): 目标帧率 \(previousTier.shortBadge) -> \(tier.shortBadge) (\(activated.candidate.displayLabel))")
                return true
            }
            candidateTierOpt = tier.nextLowerTier
        }
        return false
    }

    func recordInterpolationFailure(
        _ reason: String,
        consecutiveFailures: Int,
        totalSuccesses: Int,
        suppressErrorBanner: Bool = false
    ) {
        let shouldSurfaceError = !suppressErrorBanner && (totalSuccesses == 0 && consecutiveFailures >= 5)
        if consecutiveFailures == 1 || consecutiveFailures == 5 || (consecutiveFailures > 5 && consecutiveFailures % 50 == 0) {
            logAsync("[ane][warn] 补帧失败(#\(consecutiveFailures)): \(reason)")
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.failedInterpolationCount += 1
            self.lastInterpolationError = reason
            if shouldSurfaceError && self.errorMessage == nil {
                self.isLoadingPipeline = false
                self.pipelineStatusText = ""
                self.errorMessage = "ANE 光流补帧连续失败：\(reason)"
            }
        }
    }

    func resolveSourcePixelFormat(
        from configuration: ActiveOpticalFlowConfiguration,
        prefer10Bit: Bool
    ) -> OSType {
        let raw = configuration.sourcePixelBufferAttributes[kCVPixelBufferPixelFormatTypeKey as String]
        if let num = raw as? NSNumber {
            return num.uint32Value
        }
        if let arr = raw as? [NSNumber] {
            let supported = arr.map(\.uint32Value)
            return OpticalFlowResolutionPlanner.selectOptimalPixelFormat(from: supported, prefer10Bit: prefer10Bit)
        }
        return prefer10Bit
            ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    }

    func applyUserSwitchInPlace(
        target: OpticalFlowTargetFPS,
        requestedSpatial2x: Bool,
        state: OpticalFlowPipelineState,
        token: UUID
    ) {
        let is4K = SuperResolutionPolicy.isAlready4K(width: state.sourceWidth, height: state.sourceHeight)
        let effectiveRequestedTarget = target
        let allowedSpatial = requestedSpatial2x && effectiveRequestedTarget.allowsSpatial2x && !is4K
        state.requestedTargetFPS = target
        state.requestedSpatial2x = allowedSpatial
        state.interpolationExhausted = false
        state.budgetGuard.reset()
        state.localConsecutiveFailures = 0
        state.didLogCatchUp = false

        var candidateTierOpt: OpticalFlowTargetFPS? = effectiveRequestedTarget
        while let tier = candidateTierOpt {
            let tierSpatial2x = allowedSpatial && tier.allowsSpatial2x
            let tierCandidates = buildCandidatePlanForDevice(
                sourceWidth: state.sourceWidth,
                sourceHeight: state.sourceHeight,
                requestedSpatial2x: tierSpatial2x,
                targetFPS: tier,
                sourceFPS: state.sourceFPS
            )
            if let activated = activateCandidate(
                in: tierCandidates,
                startingAt: 0,
                prefer10Bit: state.prefer10Bit
            ) {
                let resolvedTargetFPS = tier.effectiveTargetFPS(sourceFPS: state.sourceFPS)
                let queueLimits = OpticalFlowResolutionPlanner.recommendedQueueLimits(
                    targetFPS: resolvedTargetFPS,
                    isHeavyPixelFormat: OpticalFlowResolutionPlanner.isHeavyPixelFormat(activated.pixelFormat)
                )
                updateQueueLimits(maxQueued: queueLimits.maxQueued, prebuffer: queueLimits.prebuffer)
                state.candidates = tierCandidates
                state.activeTargetFPS = tier
                state.phaseScheduler = OpticalFlowPhaseScheduler(targetTier: tier, sourceFPS: state.sourceFPS)
                state.awaitingClockCatchUpAfterSwitch = true
                pruneExpiredFrames(before: readLatestAudioTime() - 0.02)
                applyActivatedSession(activated, to: state, token: token, reason: "在线档位切换")
                Task { @MainActor [weak self] in
                    guard let self, self.isTokenValid(token) else { return }
                    self.effectiveTargetFPS = tier
                    self.interpolatedFPS = resolvedTargetFPS
                    self.enableSpatial2xUpscale = activated.candidate.spatial2x
                    self.syncDisplayLinkState()
                }
                logAsync("[ane][switch] 在线切换光流档位 -> \(tier.shortBadge) (\(activated.candidate.displayLabel))")
                return
            }
            candidateTierOpt = tier.nextLowerTier
        }
    }

    func processDecodedFrame(
        _ frameBox: SendablePixelBuffer,
        currentPTS: CMTime,
        state: OpticalFlowPipelineState,
        token: UUID,
        pairActiveMs: Double = 0
    ) async throws {
        guard isTokenValid(token) else { return }
        let currentBuffer = frameBox.buffer
        inspectDecodedBufferColorOnceIfNeeded(currentBuffer, token: token)

        if let pendingSwitch = takePendingUserSwitch() {
            applyUserSwitchInPlace(
                target: pendingSwitch.target,
                requestedSpatial2x: pendingSwitch.spatial2x,
                state: state,
                token: token
            )
        }

        if !state.didCheckActualDimensions {
            state.didCheckActualDimensions = true
            let actualW = CVPixelBufferGetWidth(currentBuffer)
            let actualH = CVPixelBufferGetHeight(currentBuffer)
            let actualFmt = CVPixelBufferGetPixelFormatType(currentBuffer)
            state.forceNormalizeSource = state.forceNormalizeSource
                || (actualW != state.activeWidth || actualH != state.activeHeight)
                || (actualFmt != state.pixelFormat)
            let matchesExpectedScaled = state.expectedDecodeDimensions.map {
                $0.width == actualW && $0.height == actualH
            } ?? false
            if !matchesExpectedScaled,
               actualW >= 2,
               actualH >= 2,
               (actualW != state.sourceWidth || actualH != state.sourceHeight) {
                logAsync("[ane] 实际解码缓冲尺寸 \(actualW)×\(actualH) 与轨道声明 \(state.sourceWidth)×\(state.sourceHeight) 不一致，重新规划光流候选")
                state.sourceWidth = actualW
                state.sourceHeight = actualH
                let rebuiltSpatial2x = state.requestedSpatial2x
                    && state.activeTargetFPS.allowsSpatial2x
                    && !SuperResolutionPolicy.isAlready4K(width: actualW, height: actualH)
                let newPlan = buildCandidatePlanForDevice(
                    sourceWidth: actualW,
                    sourceHeight: actualH,
                    requestedSpatial2x: rebuiltSpatial2x,
                    targetFPS: state.activeTargetFPS,
                    sourceFPS: state.sourceFPS
                )
                if let firstNew = newPlan.first, firstNew != state.activeCandidate {
                    if let rebuilt = activateCandidate(
                        in: newPlan,
                        startingAt: 0,
                        prefer10Bit: state.prefer10Bit
                    ) {
                        state.candidates = newPlan
                        applyActivatedSession(rebuilt, to: state, token: token, reason: "实测尺寸重规划")
                        state.phaseScheduler.reset()
                    }
                } else {
                    state.forceNormalizeSource = state.forceNormalizeSource || (actualW != state.activeWidth || actualH != state.activeHeight)
                }
            }
        }

        let preNormalizeCandidate = state.activeCandidate
        let preNormalizePixelFormat = state.pixelFormat
        let workingBuffer = normalizeSourceBufferIfNeeded(
            currentBuffer,
            targetWidth: state.activeWidth,
            targetHeight: state.activeHeight,
            targetPixelFormat: state.pixelFormat,
            forceNormalize: state.forceNormalizeSource,
            transferSession: state.sourceTransferSession,
            pool: state.sourceNormPool
        )

        var shouldEmitOriginalFrame = true
        let latestAudioNow = readLatestAudioTime()
        if !state.isCatchingUpToClock
            && state.didStartAudioClock
            && !state.awaitingClockCatchUpAfterSwitch
            && (currentPTS.seconds < latestAudioNow - 0.045) {
            state.isCatchingUpToClock = true
        } else if state.isCatchingUpToClock && currentPTS.seconds >= latestAudioNow + 0.085 {
            state.isCatchingUpToClock = false
        }
        let behindAudioClock = state.isCatchingUpToClock
        if behindAudioClock {
            state.frcNeedsRandomSubmission = true
            state.phaseScheduler.reset()
            if !state.didLogCatchUp {
                state.didLogCatchUp = true
                logAsync("[ane][perf] 光流处理落后时钟，临时跳过部分帧插帧以保持音画同步")
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.rawSkippedInterpolationCount += 1
                self.flushPublishedTelemetryIfNeeded()
            }
            if !state.awaitingClockCatchUpAfterSwitch,
               !state.interpolationExhausted,
               state.previousPTS.isValid,
               currentPTS > state.previousPTS {
                let deltaMs = max(4.0, (currentPTS.seconds - state.previousPTS.seconds) * 1000.0)
                let action = state.budgetGuard.recordPair(
                    processMs: 0,
                    sourceIntervalMs: deltaMs,
                    skippedForCatchUp: true,
                    canDowngradeResolution: canDowngradeResolution(in: state),
                    canDowngradeTargetFPS: false
                )
                switch action {
                case .keep:
                    break
                case .downgradeResolution:
                    _ = downgradeResolutionIfPossible(state: state, token: token, reason: "追帧跳过降分辨率")
                case .downgradeTargetFPS:
                    _ = downgradeTargetFPSIfPossible(state: state, token: token, reason: "追帧跳过降目标帧率")
                }
            }
        } else {
            state.awaitingClockCatchUpAfterSwitch = false
            if !state.interpolationExhausted,
               let prevBuf = state.previousBuffer,
               state.previousPTS.isValid,
               currentPTS > state.previousPTS,
               Self.isValidInterpolationDelta(currentPTS.seconds - state.previousPTS.seconds) {
            let deltaSeconds = currentPTS.seconds - state.previousPTS.seconds
            let step = state.phaseScheduler.planStep(
                previousPTS: state.previousPTS.seconds,
                currentPTS: currentPTS.seconds,
                maxAllowedSlots: state.activeCandidate.maxInterpolatedFrames
            )
            if step.interpolatedSlots.isEmpty {
                shouldEmitOriginalFrame = step.shouldEmitOriginalFrame
            } else if let prevFrame = VTFrameProcessorFrame(buffer: prevBuf, presentationTimeStamp: state.previousPTS),
                      let currFrame = VTFrameProcessorFrame(buffer: workingBuffer, presentationTimeStamp: currentPTS) {
                var phases: [Float] = []
                var destBuffers: [CVPixelBuffer] = []
                var destFrames: [VTFrameProcessorFrame] = []
                var allocErrorMessage: String?

                phases.reserveCapacity(step.interpolatedSlots.count)
                destBuffers.reserveCapacity(step.interpolatedSlots.count)
                destFrames.reserveCapacity(step.interpolatedSlots.count)

                for slot in step.interpolatedSlots {
                    var destBufOpt: CVPixelBuffer?
                    let poolStatus = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, state.destPool, &destBufOpt)
                    guard poolStatus == kCVReturnSuccess, let destBuf = destBufOpt else {
                        allocErrorMessage = "CVPixelBufferPoolCreatePixelBuffer 失败 (\(poolStatus))"
                        break
                    }
                    CVBufferPropagateAttachments(workingBuffer, destBuf)
                    let slotPTS = CMTime(seconds: slot.pts, preferredTimescale: 600)
                    guard let destFrame = VTFrameProcessorFrame(buffer: destBuf, presentationTimeStamp: slotPTS) else {
                        allocErrorMessage = "VTFrameProcessorFrame(destFrame) 初始化返回 nil"
                        break
                    }
                    phases.append(slot.phase)
                    destBuffers.append(destBuf)
                    destFrames.append(destFrame)
                }

                if let allocErrorMessage {
                    state.localConsecutiveFailures += 1
                    state.frcNeedsRandomSubmission = true
                    state.phaseScheduler.reset()
                    recordInterpolationFailure(
                        allocErrorMessage,
                        consecutiveFailures: state.localConsecutiveFailures,
                        totalSuccesses: state.localSuccessCount
                    )
                } else {
                    do {
                        let processStart = CACurrentMediaTime()
                        switch state.configuration {
                        case .lowLatency:
                            guard let params = VTLowLatencyFrameInterpolationParameters(
                                sourceFrame: currFrame,
                                previousFrame: prevFrame,
                                interpolationPhase: phases,
                                destinationFrames: destFrames
                            ) else {
                                throw NSError(domain: "GlassMPV.OpticalFlow", code: -301, userInfo: [
                                    NSLocalizedDescriptionKey: "VTLowLatencyFrameInterpolationParameters 初始化返回 nil"
                                ])
                            }
                            _ = try await state.processor.process(parameters: params)
                        case .frameRateConversion:
                            let submissionMode: VTFrameRateConversionParameters.SubmissionMode = state.frcNeedsRandomSubmission ? .random : .sequential
                            guard let params = VTFrameRateConversionParameters(
                                sourceFrame: prevFrame,
                                nextFrame: currFrame,
                                opticalFlow: nil,
                                interpolationPhase: phases,
                                submissionMode: submissionMode,
                                destinationFrames: destFrames
                            ) else {
                                throw NSError(domain: "GlassMPV.OpticalFlow", code: -302, userInfo: [
                                    NSLocalizedDescriptionKey: "VTFrameRateConversionParameters 初始化返回 nil"
                                ])
                            }
                            _ = try await state.processor.process(parameters: params)
                            state.frcNeedsRandomSubmission = false
                        }

                        let elapsedMs = (CACurrentMediaTime() - processStart) * 1000.0
                        state.totalInterpolationMs += elapsedMs
                        for (slot, destBuf) in zip(step.interpolatedSlots, destBuffers) {
                            CVBufferPropagateAttachments(workingBuffer, destBuf)
                            enqueueDecodedFrame(pts: slot.pts, buffer: destBuf)
                        }
                        let generatedCount = step.interpolatedSlots.count
                        state.localBatchCount += 1
                        state.localSuccessCount += generatedCount
                        state.localConsecutiveFailures = 0
                        let avgMs = state.totalInterpolationMs / Double(max(1, state.localBatchCount))
                        if state.localBatchCount == 1 {
                            logAsync("[ane] 首帧光流补帧成功（\(state.activeCandidate.displayLabel), target=\(state.activeTargetFPS.shortBadge), 生成 \(generatedCount) 帧, 耗时 \(String(format: "%.1f", elapsedMs))ms）")
                        }
                        Task { @MainActor [weak self] in
                            guard let self else { return }
                            self.rawInterpolatedFrameCount += generatedCount
                            self.rawAverageInterpolationMs = avgMs
                            self.flushPublishedTelemetryIfNeeded()
                        }
                        shouldEmitOriginalFrame = step.shouldEmitOriginalFrame

                        let pairCycleMs = max(elapsedMs, pairActiveMs)
                        let budgetAction = state.budgetGuard.recordPair(
                            processMs: pairCycleMs,
                            sourceIntervalMs: deltaSeconds * 1000.0,
                            skippedForCatchUp: false,
                            canDowngradeResolution: canDowngradeResolution(in: state),
                            canDowngradeTargetFPS: canDowngradeTargetFPS(in: state)
                        )
                        switch budgetAction {
                        case .keep:
                            break
                        case .downgradeResolution:
                            _ = downgradeResolutionIfPossible(state: state, token: token, reason: "算力预算超限降分辨率")
                        case .downgradeTargetFPS:
                            _ = downgradeTargetFPSIfPossible(state: state, token: token, reason: "算力预算超限降目标帧率")
                        }
                    } catch {
                        state.phaseScheduler.reset()
                        let detailed = Self.formatDetailedError(error)
                        if state.localSuccessCount == 0 {
                            if !state.forceNormalizeSource && !state.didRetryWithNormalizationOnCurrentCandidate && state.sourceNormPool != nil {
                                state.forceNormalizeSource = true
                                state.didRetryWithNormalizationOnCurrentCandidate = true
                                state.frcNeedsRandomSubmission = true
                                state.localConsecutiveFailures += 1
                                logAsync("[ane][warn] 候选 \(state.activeCandidate.displayLabel) 首帧异常，自动启用源帧标准化池重试: \(detailed)")
                                recordInterpolationFailure(
                                    "process 异常(标准化重试): \(detailed)",
                                    consecutiveFailures: state.localConsecutiveFailures,
                                    totalSuccesses: state.localSuccessCount,
                                    suppressErrorBanner: true
                                )
                            } else if let nextActivated = activateCandidate(
                                in: state.candidates,
                                startingAt: state.activeCandidate.spatial2x
                                    ? (state.candidates.indices.first(where: { $0 >= state.candidateIndex && !state.candidates[$0].spatial2x }) ?? (state.candidateIndex + 1))
                                    : (state.candidateIndex + 1),
                                prefer10Bit: state.prefer10Bit
                            ) {
                                logAsync("[ane][fallback] 候选 \(state.activeCandidate.displayLabel) 运行期失败（\(detailed)），自动切换至 \(nextActivated.candidate.displayLabel)")
                                applyActivatedSession(nextActivated, to: state, token: token, reason: "运行期自愈")
                                recordInterpolationFailure(
                                    "切换候选自愈(\(nextActivated.candidate.displayLabel)): \(detailed)",
                                    consecutiveFailures: 1,
                                    totalSuccesses: state.localSuccessCount,
                                    suppressErrorBanner: true
                                )
                            } else if downgradeTargetFPSIfPossible(
                                state: state,
                                token: token,
                                reason: "首帧全候选失败降档"
                            ) {
                                recordInterpolationFailure(
                                    "降档目标帧率自愈(\(state.activeTargetFPS.shortBadge)): \(detailed)",
                                    consecutiveFailures: 1,
                                    totalSuccesses: state.localSuccessCount,
                                    suppressErrorBanner: true
                                )
                            } else {
                                state.interpolationExhausted = true
                                state.localConsecutiveFailures += 1
                                logAsync("[ane][error] 全部 \(state.candidates.count) 个光流候选及降档均失败，已熔断降级为原帧硬解直通: \(detailed)")
                                Task { @MainActor [weak self] in
                                    guard let self, self.isTokenValid(token) else { return }
                                    self.activeBackendLabel = "已降级直通"
                                    self.failedInterpolationCount += 1
                                    self.lastInterpolationError = detailed
                                    self.isLoadingPipeline = false
                                    self.pipelineStatusText = ""
                                    if self.errorMessage == nil {
                                        self.errorMessage = "ANE 光流全档位不可用（\(detailed)），可点击「以原帧率直通重试」。"
                                    }
                                }
                            }
                        } else {
                            state.localConsecutiveFailures += 1
                            state.frcNeedsRandomSubmission = true
                            recordInterpolationFailure(
                                "process 异常: \(detailed)",
                                consecutiveFailures: state.localConsecutiveFailures,
                                totalSuccesses: state.localSuccessCount
                            )
                        }
                    }
                }
            } else {
                state.localConsecutiveFailures += 1
                state.frcNeedsRandomSubmission = true
                state.phaseScheduler.reset()
                recordInterpolationFailure(
                    "VTFrameProcessorFrame(prev/curr) 初始化返回 nil",
                    consecutiveFailures: state.localConsecutiveFailures,
                    totalSuccesses: state.localSuccessCount
                )
            }
            }
        }

        let candidateChangedMidFrame = (state.activeCandidate != preNormalizeCandidate)
            || (state.pixelFormat != preNormalizePixelFormat)
        let workingMatchesActive = (CVPixelBufferGetWidth(workingBuffer) == state.activeWidth)
            && (CVPixelBufferGetHeight(workingBuffer) == state.activeHeight)
            && (CVPixelBufferGetPixelFormatType(workingBuffer) == state.pixelFormat)
            && (CVPixelBufferGetIOSurface(workingBuffer) != nil)
        let finalSourceBuffer: CVPixelBuffer
        if candidateChangedMidFrame || !workingMatchesActive {
            let sourceToAlign = candidateChangedMidFrame ? currentBuffer : workingBuffer
            finalSourceBuffer = normalizeSourceBufferIfNeeded(
                sourceToAlign,
                targetWidth: state.activeWidth,
                targetHeight: state.activeHeight,
                targetPixelFormat: state.pixelFormat,
                forceNormalize: true,
                transferSession: state.sourceTransferSession,
                pool: state.sourceNormPool
            )
        } else {
            finalSourceBuffer = workingBuffer
        }
        let outputBuffer = scaleIfNeeded(
            finalSourceBuffer,
            spatial2x: state.activeSpatial2x,
            transferSession: state.transferSession,
            pool: state.destPool
        )
        var cachedFirstFrame = false
        if !state.didCachePendingFirstFrame {
            state.didCachePendingFirstFrame = true
            cachedFirstFrame = true
            cachePendingFirstFrame(outputBuffer, ptsSeconds: currentPTS.seconds)
            let previewPTS = currentPTS.seconds
            let previewBox = SendablePixelBuffer(buffer: outputBuffer)
            Task { @MainActor [weak self] in
                guard let self,
                      self.isTokenValid(token),
                      self.isPaused,
                      self.rawPresentedFrameCount == 0,
                      let layer = self.displayLayer else { return }
                self.presentFrame(previewBox.buffer, ptsSeconds: previewPTS, on: layer)
            }
        }
        if shouldEmitOriginalFrame || cachedFirstFrame {
            enqueueDecodedFrame(pts: currentPTS.seconds, buffer: outputBuffer)
        }
        if !state.didStartAudioClock && queuedCount() >= readPrebufferFrameTarget() {
            state.didStartAudioClock = true
            Task { @MainActor [weak self] in
                guard let self, self.isTokenValid(token) else { return }
                self.isPipelineReadyToPlay = true
                self.pipelineStatusText = ""
                self.startActiveClockIfNeeded()
            }
        }
        state.previousBuffer = finalSourceBuffer
        state.previousPTS = currentPTS
    }

    func makeSourceNormalizationPool(
        configuration: ActiveOpticalFlowConfiguration,
        width: Int,
        height: Int,
        pixelFormat: OSType,
        prefer10Bit: Bool
    ) throws -> CVPixelBufferPool {
        var attrs: [String: Any] = [:]
        for (k, v) in configuration.sourcePixelBufferAttributes {
            attrs[k] = v
        }
        attrs[kCVPixelBufferWidthKey as String] = width
        attrs[kCVPixelBufferHeightKey as String] = height
        if let rawFmt = attrs[kCVPixelBufferPixelFormatTypeKey as String],
           let arr = rawFmt as? [NSNumber] {
            let targetNum = NSNumber(value: pixelFormat)
            if arr.contains(targetNum) {
                attrs[kCVPixelBufferPixelFormatTypeKey as String] = targetNum
            } else {
                let best = OpticalFlowResolutionPlanner.selectOptimalPixelFormat(
                    from: arr.map(\.uint32Value),
                    prefer10Bit: prefer10Bit
                )
                attrs[kCVPixelBufferPixelFormatTypeKey as String] = NSNumber(value: best)
            }
        } else {
            attrs[kCVPixelBufferPixelFormatTypeKey as String] = pixelFormat
        }
        if attrs[kCVPixelBufferIOSurfacePropertiesKey as String] == nil {
            attrs[kCVPixelBufferIOSurfacePropertiesKey as String] = [:]
        }
        if attrs[kCVPixelBufferMetalCompatibilityKey as String] == nil {
            attrs[kCVPixelBufferMetalCompatibilityKey as String] = true
        }

        var pool: CVPixelBufferPool?
        let status = CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attrs as CFDictionary, &pool)
        guard status == kCVReturnSuccess, let pool else {
            throw NSError(domain: "GlassMPV.OpticalFlow", code: Int(status), userInfo: [
                NSLocalizedDescriptionKey: "无法创建源帧标准化 CVPixelBufferPool (\(status))"
            ])
        }
        return pool
    }

    func normalizeSourceBufferIfNeeded(
        _ buffer: CVPixelBuffer,
        targetWidth: Int,
        targetHeight: Int,
        targetPixelFormat: OSType,
        forceNormalize: Bool,
        transferSession: VTPixelTransferSession?,
        pool: CVPixelBufferPool?
    ) -> CVPixelBuffer {
        let currentW = CVPixelBufferGetWidth(buffer)
        let currentH = CVPixelBufferGetHeight(buffer)
        let currentFmt = CVPixelBufferGetPixelFormatType(buffer)
        let hasIOSurface = CVPixelBufferGetIOSurface(buffer) != nil
        if !forceNormalize
            && currentW == targetWidth
            && currentH == targetHeight
            && currentFmt == targetPixelFormat
            && hasIOSurface {
            return buffer
        }
        guard let transferSession, let pool else {
            return buffer
        }
        var normalizedOpt: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &normalizedOpt) == kCVReturnSuccess,
              let normalized = normalizedOpt else {
            return buffer
        }
        CVBufferPropagateAttachments(buffer, normalized)
        let status = VTPixelTransferSessionTransferImage(transferSession, from: buffer, to: normalized)
        if status == noErr {
            CVBufferPropagateAttachments(buffer, normalized)
            return normalized
        }
        return buffer
    }

    func makeDestinationPool(
        configuration: ActiveOpticalFlowConfiguration,
        fallbackWidth: Int,
        fallbackHeight: Int,
        fallbackFormat: OSType,
        prefer10Bit: Bool
    ) throws -> CVPixelBufferPool {
        var attrs: [String: Any] = [:]
        for (k, v) in configuration.destinationPixelBufferAttributes {
            attrs[k] = v
        }
        if attrs[kCVPixelBufferWidthKey as String] == nil {
            attrs[kCVPixelBufferWidthKey as String] = fallbackWidth
        }
        if attrs[kCVPixelBufferHeightKey as String] == nil {
            attrs[kCVPixelBufferHeightKey as String] = fallbackHeight
        }
        if let rawFmt = attrs[kCVPixelBufferPixelFormatTypeKey as String] {
            if let arr = rawFmt as? [NSNumber] {
                let fallbackNum = NSNumber(value: fallbackFormat)
                if arr.contains(fallbackNum) {
                    attrs[kCVPixelBufferPixelFormatTypeKey as String] = fallbackNum
                } else {
                    let best = OpticalFlowResolutionPlanner.selectOptimalPixelFormat(
                        from: arr.map(\.uint32Value),
                        prefer10Bit: prefer10Bit
                    )
                    attrs[kCVPixelBufferPixelFormatTypeKey as String] = NSNumber(value: best)
                }
            }
        } else {
            attrs[kCVPixelBufferPixelFormatTypeKey as String] = fallbackFormat
        }
        if attrs[kCVPixelBufferIOSurfacePropertiesKey as String] == nil {
            attrs[kCVPixelBufferIOSurfacePropertiesKey as String] = [:]
        }
        if attrs[kCVPixelBufferMetalCompatibilityKey as String] == nil {
            attrs[kCVPixelBufferMetalCompatibilityKey as String] = true
        }

        var pool: CVPixelBufferPool?
        let status = CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attrs as CFDictionary, &pool)
        guard status == kCVReturnSuccess, let pool else {
            throw NSError(domain: "GlassMPV.OpticalFlow", code: Int(status), userInfo: [
                NSLocalizedDescriptionKey: "无法创建 CVPixelBufferPool (\(status))"
            ])
        }
        return pool
    }

    func scaleIfNeeded(
        _ sourceBuffer: CVPixelBuffer,
        spatial2x: Bool,
        transferSession: VTPixelTransferSession?,
        pool: CVPixelBufferPool
    ) -> CVPixelBuffer {
        guard spatial2x, let transferSession else {
            return sourceBuffer
        }
        var scaledBuffer: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &scaledBuffer) == kCVReturnSuccess,
              let destBuffer = scaledBuffer else {
            return sourceBuffer
        }
        CVBufferPropagateAttachments(sourceBuffer, destBuffer)
        let status = VTPixelTransferSessionTransferImage(transferSession, from: sourceBuffer, to: destBuffer)
        if status == noErr {
            CVBufferPropagateAttachments(sourceBuffer, destBuffer)
            return destBuffer
        }
        return sourceBuffer
    }
#endif

    @MainActor
    func updateBufferedDurationFromAVPlayerItem(_ item: AVPlayerItem?, currentSeconds: Double) {
        let ranges = item?.loadedTimeRanges.map(\.timeRangeValue) ?? []
        var maxBufferedEnd = 0.0
        for range in ranges {
            let start = range.start.seconds
            let end = start + range.duration.seconds
            guard start.isFinite, end.isFinite else { continue }
            if currentSeconds >= start - 0.5 && currentSeconds <= end + 0.5 {
                maxBufferedEnd = max(maxBufferedEnd, end)
            } else if end > maxBufferedEnd && maxBufferedEnd == 0 {
                maxBufferedEnd = end
            }
        }
        let itemDur = item?.duration.seconds ?? 0
        let validDur = (itemDur.isFinite && itemDur > 0) ? itemDur : self.duration
        self.bufferedDurationSeconds = validDur > 0 ? min(validDur, max(0, maxBufferedEnd)) : max(0, maxBufferedEnd)
    }
}
