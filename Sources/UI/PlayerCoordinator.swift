import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

private final class ThermalObserverToken: @unchecked Sendable {
    var observer: NSObjectProtocol?

    deinit {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
    }
}

final class TelemetryLoopToken: @unchecked Sendable {
    var task: Task<Void, Never>?

    deinit {
        task?.cancel()
    }
}

enum PlayerOverlayLayoutPolicy: Sendable {
    static func shouldShowCenterTransportControls(
        showFPSPicker: Bool,
        showQualityPicker: Bool,
        isLoadingPipeline: Bool,
        presentedFrameCount: Int,
        hasError: Bool
    ) -> Bool {
        !showFPSPicker && !showQualityPicker && !isLoadingPipeline && presentedFrameCount > 0 && !hasError
    }

    static func activeCenterLoadingMessage(
        isImportingFile: Bool,
        isResolvingHistoryResume: Bool,
        hasActiveURL: Bool,
        hasError: Bool,
        isLoadingPipeline: Bool,
        presentedFrameCount: Int,
        pipelineStatusText: String
    ) -> String? {
        if isResolvingHistoryResume {
            return "正在解析续播直链..."
        }
        if isImportingFile {
            return "正在导入视频..."
        }
        guard hasActiveURL, !hasError else {
            return nil
        }
        if isLoadingPipeline || presentedFrameCount == 0 {
            return pipelineStatusText.isEmpty ? "正在预热视频管线..." : pipelineStatusText
        }
        return nil
    }

    static func topBannerPaddingTop(showHUD: Bool, showStatsHUD: Bool) -> CGFloat {
        if showHUD {
            return showStatsHUD ? 176 : 66
        }
        return showStatsHUD ? 126 : 18
    }

    static func bottomRightCardBottomPadding(showHUD: Bool, hasBottomDrawer: Bool) -> CGFloat {
        guard showHUD else { return 26 }
        return hasBottomDrawer ? 218 : 134
    }

    static func compactStreamVariantLabel(from fullLabel: String) -> String {
        let stripped = fullLabel
            .replacingOccurrences(of: "夸克 · ", with: "")
            .replacingOccurrences(of: "Emby · ", with: "")
            .replacingOccurrences(of: "WebDAV · ", with: "")
            .replacingOccurrences(of: "夸克 ", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if stripped == "原画直链" || stripped.isEmpty {
            return "原画"
        }
        return stripped
    }

    static func loadingMessageWithSpeed(baseMessage: String, networkBytesPerSecond: Double) -> String {
        guard networkBytesPerSecond.isFinite,
              networkBytesPerSecond >= 1024.0,
              !baseMessage.contains("/s") else {
            return baseMessage
        }
        return "\(baseMessage) · \(NetworkSpeedFormatter.format(bytesPerSecond: networkBytesPerSecond))"
    }

    static func activeBufferingBannerText(
        isRemoteBuffering: Bool,
        isLoadingPipeline: Bool,
        hasError: Bool,
        networkBytesPerSecond: Double
    ) -> String? {
        guard isRemoteBuffering, !isLoadingPipeline, !hasError else {
            return nil
        }
        if networkBytesPerSecond.isFinite, networkBytesPerSecond >= 1024.0 {
            return "正在缓冲 · \(NetworkSpeedFormatter.format(bytesPerSecond: networkBytesPerSecond))"
        }
        return "正在缓冲..."
    }
}

@MainActor
final class PlayerCoordinator: ObservableObject {
    @Published var interpolationMode: InterpolationMode = .vtOpticalFlow
    @Published var opticalFlowTargetFPS: OpticalFlowTargetFPS = .x2
    @Published var interpolationEnginePreference: InterpolationEnginePreference = .aneNeural
    @Published var vtSpatial2x: Bool = false
    @Published var isEDREnabled: Bool = true
    @Published var isAspectFill: Bool = false
    @Published var isLooping: Bool = true
    @Published var speed: Double = 1.0
    @Published var currentURL: URL?
    @Published var isImportingFile: Bool = false
    @Published var selfCheckReport: String = ""
    @Published var latestHardwareSelfTestReport: RealDeviceDiagnosticReport?
    @Published var isRunningHardwareSelfTest: Bool = false
    @Published var thermalState: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState
    @Published var runtimeTimeline: [RuntimeTelemetrySample] = []
    @Published var lastSessionSummary: SessionDiagnosticSummary?
    @Published var uiAuditLogs: [String] = []
    @Published var isLowPowerModeEnabled: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled
    @Published var videoEnhancementPreset: VideoEnhancementPreset = .off
    @Published var audioEnhancementPreset: AudioEnhancementPreset = .standard
    @Published var videoEnhancementStrength: VideoEnhancementStrength = .standard
    @Published var qualityCompareMode: VideoEnhancementCompareMode = .off
    @Published var activeMediaRequest: PlaybackMediaRequest?
    @Published var currentStreamVariants: [StreamVariantOption] = []
    @Published var unplayableVariantReasons: [String: String] = [:]
    @Published var resumeToastText: String?
    @Published var streamNoticeText: String?
    @Published var isResolvingHistoryResume: Bool = false
    @Published private(set) var activeHistoryEntryID: String?
    @Published var activePlaylist: [CloudMediaItem] = []
    @Published var activePlaylistIndex: Int? = nil
    @Published var activeDirectorySubtitles: [CloudMediaItem] = []
    @Published var isHoldFastForwarding: Bool = false
    @Published var activeHoldFastForwardRate: Double = 2.0
    @Published var hasPendingCrashReport: Bool = false
    @Published var pendingCrashSummary: String = ""
    @Published var isPictureInPictureActive: Bool = false

    let opticalFlowController = OpticalFlowPlayerController()
    let pipCoordinator = PictureInPictureCoordinator()
    let mediaSourceStore = MediaSourceStore()
    let subtitleManager = SubtitleManager()
    let watchHistoryStore = WatchHistoryStore()
    let preferencesStore = UserPreferencesStore()
    let nowPlayingManager = NowPlayingRemoteControlManager()
    private let thermalToken = ThermalObserverToken()
    private let powerModeToken = ThermalObserverToken()
    let telemetryLoopToken = TelemetryLoopToken()
    var autoFallbackAttemptedURLs: Set<URL> = []
    var autoFallbackAttemptedVariantIDs: Set<String> = []
    var resumeToastTask: Task<Void, Never>?
    var streamNoticeTask: Task<Void, Never>?
    var pendingSeekSeconds: Double = 0
    var thumbnailCapturedEntryIDs: Set<String> = []
    var interactionStateMachine = PlayerInteractionStateMachine()
    var cloudContextGeneration: UInt64 = 0
    var streamSwitchGeneration: UInt64 = 0
    var isStreamFallbackInFlight: Bool = false
    var didRetryLocalProxyAfter1004: Bool = false
    var memoryWarningObserver: NSObjectProtocol?
    var pipObserverHolders: [NSObjectProtocol] = []
    var didSetupPiP: Bool = false
    var wasPlayingBeforeBackgroundOrPiP: Bool {
        get { interactionStateMachine.wasPlayingBeforeBackgroundOrPiP }
        set { interactionStateMachine.wasPlayingBeforeBackgroundOrPiP = newValue }
    }
    let audioSessionObserver = AudioSessionPlaybackObserver()

    private static let auditTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()

    init() {
        isLooping = !preferencesStore.continuousPlayback
        isAspectFill = preferencesStore.defaultAspectFill
        interpolationEnginePreference = preferencesStore.interpolationEnginePreference
        opticalFlowController.setInterpolationEnginePreference(interpolationEnginePreference)
        opticalFlowController.setLabHighFPSLowResFallbackEnabled(preferencesStore.labHighFPSLowResFallbackEnabled)
        opticalFlowController.setEDREnabled(isEDREnabled)
        opticalFlowController.setAspectFill(isAspectFill)
        opticalFlowController.isLoopingEnabled = isLooping
        bindSubtitleEngineHandlers()
        opticalFlowController.onPlaybackFinished = { [weak self] in
            guard let self else { return }
            if !self.isLooping && self.hasNextEpisode {
                self.playNextEpisode()
            }
        }
        configureNowPlayingRemoteControls()
        configureAudioSessionObservers()
        setupPictureInPictureIntegration()
        setupCrashBlackboxIntegration()

        thermalToken.observer = NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            let current = ProcessInfo.processInfo.thermalState
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.thermalState = current
                self.opticalFlowController.syncDisplayLinkState()
            }
        }

        powerModeToken.observer = NotificationCenter.default.addObserver(
            forName: Notification.Name.NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isLowPowerModeEnabled = lowPower
                self.opticalFlowController.syncDisplayLinkState()
            }
        }
    }

    func recordUISwitch(_ detail: String) {
        let stamp = Self.auditTimeFormatter.string(from: Date())
        uiAuditLogs.append("[\(stamp)] [ui-switch] \(detail)")
        if uiAuditLogs.count > 500 {
            uiAuditLogs.removeFirst(uiAuditLogs.count - 500)
        }
        CrashBlackboxRecorder.shared.record(category: "ui", message: detail)
    }

    var activeVideoWidth: Int {
        opticalFlowController.videoWidth
    }

    var activeVideoHeight: Int {
        opticalFlowController.videoHeight
    }

    var isSuperResolutionDisabledBy4K: Bool {
        SuperResolutionPolicy.isAlready4K(width: activeVideoWidth, height: activeVideoHeight)
    }

    var superResolutionDisabledReason: String? {
        SuperResolutionPolicy.disabledReason(width: activeVideoWidth, height: activeVideoHeight)
    }

    var currentEnhancementSummary: String {
        guard interpolationMode == .vtOpticalFlow else {
            return "原帧率"
        }
        if vtSpatial2x && opticalFlowTargetFPS.allowsSpatial2x {
            return "\(opticalFlowTargetFPS.shortBadge) + 2×超分"
        }
        return opticalFlowTargetFPS.shortBadge
    }

    var hudMetrics: PlaybackHUDMetrics {
        let thermal = ThermalLevel(state: thermalState)
        let isInterp = (interpolationMode != .off)
        let backend = opticalFlowController.activeBackendLabel
        let qualityLabel = opticalFlowController.activeQualityPipelineLabel
        let engineBadge = PlaybackHUDMetrics.resolveEngineBadge(isInterpolationEnabled: isInterp, backendLabel: backend)
        let resModeBadge = PlaybackHUDMetrics.resolveResolutionModeBadge(
            isInterpolationEnabled: isInterp,
            backendLabel: backend,
            qualityPipelineLabel: qualityLabel
        )
        let targetBadge = opticalFlowController.targetSummaryBadge
        let interpBadge: String = {
            guard isInterp else { return "原帧率" }
            return opticalFlowController.enableSpatial2xUpscale ? "光流\(targetBadge)+超分2×" : "光流\(targetBadge)"
        }()
        let decoderBadge = isInterp ? (backend != "--" ? backend : "硬解 VT+ANE") : "硬解 VT直通"

        return PlaybackHUDMetrics(
            engineBadge: engineBadge,
            interpolationBadge: interpBadge,
            codec: opticalFlowController.videoCodec,
            width: opticalFlowController.videoWidth,
            height: opticalFlowController.videoHeight,
            sourceFPS: opticalFlowController.sourceFPS,
            outputFPS: opticalFlowController.actualOutputFPS,
            bitDepth: opticalFlowController.bitDepthLabel,
            hdrTag: opticalFlowController.hdrLabel,
            isHDRActive: opticalFlowController.isHDRActive,
            decoderBadge: decoderBadge,
            droppedFrames: opticalFlowController.droppedFrames,
            thermalLevel: thermal,
            resolutionModeBadge: resModeBadge,
            qualityPipelineLabel: qualityLabel,
            isSpatial2xActive: isInterp && opticalFlowController.enableSpatial2xUpscale,
            flowAvgMs: isInterp ? opticalFlowController.averageInterpolationMs : 0,
            renderAvgMs: opticalFlowController.averageQualityEnhanceMs,
            queueDepth: opticalFlowController.publishedQueueDepth,
            memoryMB: opticalFlowController.publishedMemoryMB,
            isStalled: opticalFlowController.isRemoteOutputStalled,
            networkBytesPerSecond: opticalFlowController.networkBytesPerSecond
        )
    }

    func presentLocalVideoPicker() {
        opticalFlowController.clearError()
        opticalFlowController.appendLog("[file] 正在拉起系统原生文件选择器 (UIDocumentPickerViewController, asCopy=true)...")
        NativeDocumentPickerPresenter.shared.present(
            onPick: { [weak self] url in
                self?.open(url: url, isSecurityScoped: false)
            },
            onCancel: { [weak self] in
                self?.opticalFlowController.appendLog("[file] 用户取消了本地文件选择")
            },
            onError: { [weak self] message in
                self?.opticalFlowController.recordExternalError("无法打开本地文件选择器：\(message)")
            }
        )
    }

    func presentSubtitleFilePicker() {
        opticalFlowController.appendLog("[sub] 正在拉起系统文件选择器导入外挂字幕...")
        NativeDocumentPickerPresenter.shared.presentSubtitlePicker(
            onPick: { [weak self] url in
                self?.subtitleManager.loadExternalSubtitleFile(url: url)
            },
            onCancel: { [weak self] in
                self?.opticalFlowController.appendLog("[sub] 用户取消了外挂字幕选择")
            },
            onError: { [weak self] message in
                self?.opticalFlowController.appendLog("[sub][error] 打开字幕选择器失败：\(message)")
            }
        )
    }

    func open(url: URL, isSecurityScoped: Bool = false, seekTo: Double? = nil) {
        opticalFlowController.clearError()
        cloudContextGeneration &+= 1
        streamSwitchGeneration &+= 1
        isStreamFallbackInFlight = false
        didRetryLocalProxyAfter1004 = false
        activeMediaRequest = nil
        currentStreamVariants = []
        unplayableVariantReasons = [:]
        autoFallbackAttemptedURLs.removeAll()
        autoFallbackAttemptedVariantIDs.removeAll()

        if !url.isFileURL {
            let entryID = WatchHistoryEntry.makeEntryID(sourceKind: .streamURL, streamURL: url)
            let resolvedSeek = seekTo ?? {
                if let hist = watchHistoryStore.entry(forID: entryID), !hist.isCompleted, hist.positionSeconds >= 5.0 {
                    return max(0, hist.positionSeconds - 2.0)
                }
                return 0
            }()
            beginPlayback(url: url, seekTo: resolvedSeek)
            return
        }

        isImportingFile = true
        opticalFlowController.appendLog("[file] 正在异步准备本地视频: \(url.lastPathComponent)")

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let playableURL = try await LocalMediaImporter.preparePlayableLocalURL(
                    from: url,
                    isSecurityScoped: isSecurityScoped
                )
                self.isImportingFile = false
                self.opticalFlowController.appendLog("[file] 本地视频已就绪: \(playableURL.lastPathComponent)")
                let resolvedSeek = seekTo ?? {
                    if let hist = self.watchHistoryStore.entry(forLocalURL: playableURL),
                       !hist.isCompleted,
                       hist.positionSeconds >= 5.0 {
                        return max(0, hist.positionSeconds - 2.0)
                    }
                    return 0
                }()
                self.beginPlayback(url: playableURL, seekTo: resolvedSeek)
            } catch {
                self.isImportingFile = false
                self.opticalFlowController.recordExternalError("无法读取本地视频（\(url.lastPathComponent)）：\(error.localizedDescription)")
            }
        }
    }

    func importFromPhotosItem(_ item: PhotosPickerItem) {
        guard !isImportingFile else { return }
        isImportingFile = true
        opticalFlowController.clearError()
        opticalFlowController.appendLog("[photos] 开始从系统相册导入视频...")

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                guard let movie = try await item.loadTransferable(type: MovieFileTransferable.self) else {
                    self.isImportingFile = false
                    self.opticalFlowController.recordExternalError("未能从系统相册读取该视频（请确认 iCloud 原片已下载到本地）。")
                    return
                }
                self.isImportingFile = false
                self.opticalFlowController.appendLog("[photos] 相册视频已拷贝至沙盒: \(movie.url.lastPathComponent)")
                self.beginPlayback(url: movie.url)
            } catch {
                self.isImportingFile = false
                self.opticalFlowController.recordExternalError("相册视频导入失败：\(error.localizedDescription)")
            }
        }
    }

    static var persistedLastReportURL: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("glassmpv_last_session_report.txt")
    }

    var hasNextEpisode: Bool {
        guard let idx = activePlaylistIndex else { return false }
        return idx + 1 < activePlaylist.count
    }

    var hasPreviousEpisode: Bool {
        guard let idx = activePlaylistIndex else { return false }
        return idx > 0
    }

    var nextEpisodeItem: CloudMediaItem? {
        guard let idx = activePlaylistIndex, idx + 1 < activePlaylist.count else { return nil }
        return activePlaylist[idx + 1]
    }

    var activeFolderKey: String? {
        activeMediaRequest?.folderKey
    }

    @discardableResult
    func dispatchInteraction(_ event: PlayerInteractionEvent) -> PlayerInteractionEffects {
        let effects = interactionStateMachine.reduce(event)
        if isHoldFastForwarding != interactionStateMachine.isHoldFastForwarding {
            isHoldFastForwarding = interactionStateMachine.isHoldFastForwarding
        }
        if activeHoldFastForwardRate != interactionStateMachine.activeHoldRate {
            activeHoldFastForwardRate = interactionStateMachine.activeHoldRate
        }
        if isPictureInPictureActive != interactionStateMachine.isPictureInPictureActive {
            isPictureInPictureActive = interactionStateMachine.isPictureInPictureActive
        }
        if speed != interactionStateMachine.baseSpeed {
            speed = interactionStateMachine.baseSpeed
        }
        if effects.setTemporarySpeedBoost == true {
            opticalFlowController.setTemporarySpeedBoost(true)
            if let targetSpeed = effects.applySpeed {
                opticalFlowController.setSpeed(targetSpeed)
            }
        } else {
            if let targetSpeed = effects.applySpeed {
                opticalFlowController.setSpeed(targetSpeed)
            }
            if let boost = effects.setTemporarySpeedBoost {
                opticalFlowController.setTemporarySpeedBoost(boost)
            }
        }
        return effects
    }

    func beginHoldFastForward() {
        let wasHolding = isHoldFastForwarding
        let effects = dispatchInteraction(.beginHoldFastForward(hasActiveMedia: currentURL != nil))
        guard !wasHolding, isHoldFastForwarding, let holdRate = effects.applySpeed else { return }
        recordUISwitch("holdFastForward -> \(String(format: "%.1f", holdRate))x")
    }

    func endHoldFastForward() {
        dispatchInteraction(.endHoldFastForward)
    }

    func selectAudioTrack(at index: Int) {
        opticalFlowController.selectAudioTrack(at: index)
        recordUISwitch("selectAudioTrack(\(index))")
    }

    func closeToHome() {
        if currentURL != nil {
            saveWatchProgressNow(forceThumbnail: true)
            captureRuntimeTelemetrySample()
            lastSessionSummary = buildCurrentSessionSummary()
            runRealDeviceSelfCheck()
            persistLastSessionReport()
        }
        recordUISwitch("closeToHome interp=\(interpolationMode.rawValue) target=\(opticalFlowTargetFPS.shortBadge)")
        stopPictureInPictureIfActive()
        clearNowPlayingInfo()
        stopRuntimeTelemetrySampling()
        resumeToastTask?.cancel()
        resumeToastText = nil
        streamNoticeTask?.cancel()
        streamNoticeText = nil
        pendingSeekSeconds = 0
        _ = dispatchInteraction(.closeToHome)
        cloudContextGeneration &+= 1
        streamSwitchGeneration &+= 1
        isStreamFallbackInFlight = false
        didRetryLocalProxyAfter1004 = false
        subtitleManager.resetForNewMedia()
        opticalFlowController.stop()
        currentURL = nil
        activeHistoryEntryID = nil
        activeMediaRequest = nil
        currentStreamVariants = []
        unplayableVariantReasons = [:]
        activePlaylist = []
        activePlaylistIndex = nil
        activeDirectorySubtitles = []
        autoFallbackAttemptedURLs.removeAll()
        autoFallbackAttemptedVariantIDs.removeAll()
        qualityCompareMode = .off
        isImportingFile = false
        CrashBlackboxRecorder.shared.markCleanExit()
        OrientationController.shared.returnToHomeOrientation()
    }

    func beginPlayback(url: URL, seekTo: Double = 0) {
        let enteringFromHome = (currentURL == nil)
        currentURL = url
        pendingSeekSeconds = max(0, seekTo)
        if enteringFromHome {
            runtimeTimeline.removeAll()
        }
        subtitleManager.resetForNewMedia()
        activeHistoryEntryID = resolveActiveHistoryEntryID(for: url)
        saveWatchProgressNow(overridePosition: seekTo)
        if seekTo >= 5.0 {
            showResumeToast(at: seekTo)
        } else {
            resumeToastTask?.cancel()
            resumeToastText = nil
        }
        if enteringFromHome {
            OrientationController.shared.enterVideoLandscape()
        }
        startPlayback(seekTo: seekTo)
        startRuntimeTelemetrySampling()
    }

    func selectFrameRateOption(_ target: OpticalFlowTargetFPS?) {
        guard let target else {
            setInterpolation(.off)
            return
        }
        if interpolationMode == .off {
            opticalFlowTargetFPS = target
            if !target.allowsSpatial2x && vtSpatial2x {
                vtSpatial2x = false
            }
            recordUISwitch("selectFrameRateOption(fromOff) -> \(target.shortBadge)")
            setInterpolation(.vtOpticalFlow)
        } else {
            setOpticalFlowTargetFPS(target)
        }
    }

    func setInterpolation(_ mode: InterpolationMode) {
        guard mode != interpolationMode else { return }
        let previousMode = interpolationMode
        let resumeTime = activeCurrentTime
        let wasPaused = activePaused
        if currentURL != nil {
            captureRuntimeTelemetrySample()
        }
        interpolationMode = mode
        if mode == .off {
            vtSpatial2x = false
        }
        recordUISwitch("setInterpolation \(previousMode.rawValue) -> \(mode.rawValue) (paused=\(wasPaused), t=\(String(format: "%.2f", resumeTime))s)")
        if currentURL != nil {
            if opticalFlowController.canHotToggleInterpolation {
                opticalFlowController.setRemoteInterpolationEnabled(
                    mode == .vtOpticalFlow,
                    targetFPS: opticalFlowTargetFPS,
                    spatial2x: mode == .vtOpticalFlow && vtSpatial2x
                )
                opticalFlowController.setSpeed(speed)
            } else {
                startPlayback(seekTo: resumeTime, autoPlay: !wasPaused)
            }
        }
    }

    func setOpticalFlowTargetFPS(_ target: OpticalFlowTargetFPS) {
        guard target != opticalFlowTargetFPS || opticalFlowController.effectiveTargetFPS != target else {
            return
        }
        let previousTarget = opticalFlowTargetFPS
        opticalFlowTargetFPS = target
        if !target.allowsSpatial2x && vtSpatial2x {
            vtSpatial2x = false
            opticalFlowController.appendLog("[ane] 切换至多相目标 \(target.shortBadge)，已自动关闭 ANE 2× 空间超分")
        }
        let wasPaused = opticalFlowController.isPaused
        recordUISwitch("setOpticalFlowTargetFPS \(previousTarget.shortBadge) -> \(target.shortBadge) (paused=\(wasPaused))")
        if interpolationMode == .vtOpticalFlow {
            opticalFlowController.updateTargetConfiguration(targetFPS: target, spatial2x: vtSpatial2x)
            opticalFlowController.setSpeed(speed)
        }
    }

    func setInterpolationEnginePreference(_ preference: InterpolationEnginePreference) {
        guard preference != interpolationEnginePreference else { return }
        let old = interpolationEnginePreference
        interpolationEnginePreference = preference
        preferencesStore.interpolationEnginePreference = preference
        opticalFlowController.setInterpolationEnginePreference(preference)
        recordUISwitch("setInterpolationEngine \(old.rawValue) -> \(preference.rawValue)")
    }

    func setVTSpatial2x(_ enabled: Bool) {
        guard enabled != vtSpatial2x else { return }
        if enabled && !opticalFlowTargetFPS.allowsSpatial2x {
            vtSpatial2x = false
            opticalFlowController.appendLog("[ane] 目标帧率 \(opticalFlowTargetFPS.shortBadge) 需多相补帧，仅 2× 档位支持同步开启 ANE 2× 空间超分")
            recordUISwitch("setVTSpatial2x(true) 被多相档位(\(opticalFlowTargetFPS.shortBadge))互斥拦截")
            return
        }
        if enabled && isSuperResolutionDisabledBy4K {
            vtSpatial2x = false
            let reason = superResolutionDisabledReason ?? "片源已达 4K，自动禁用 ANE 2× 超分"
            opticalFlowController.appendLog("[ane] \(reason)")
            recordUISwitch("setVTSpatial2x(true) 被4K门控拦截")
            return
        }
        vtSpatial2x = enabled
        let wasPaused = opticalFlowController.isPaused
        recordUISwitch("setVTSpatial2x(\(enabled)) (paused=\(wasPaused))")
        if interpolationMode == .vtOpticalFlow {
            opticalFlowController.updateTargetConfiguration(targetFPS: opticalFlowTargetFPS, spatial2x: enabled)
            opticalFlowController.setSpeed(speed)
        }
    }

    func setEDREnabled(_ enabled: Bool) {
        guard enabled != isEDREnabled else { return }
        isEDREnabled = enabled
        recordUISwitch("setEDREnabled(\(enabled))")
        opticalFlowController.setEDREnabled(enabled)
    }

    func setAspectFill(_ enabled: Bool) {
        guard enabled != isAspectFill else { return }
        isAspectFill = enabled
        recordUISwitch("setAspectFill(\(enabled))")
        opticalFlowController.setAspectFill(enabled)
    }

    func setLooping(_ enabled: Bool) {
        guard enabled != isLooping else { return }
        isLooping = enabled
        recordUISwitch("setLooping(\(enabled))")
        opticalFlowController.isLoopingEnabled = enabled
    }

    func setSpeed(_ value: Double) {
        recordUISwitch("setSpeed(\(String(format: "%.2g", value))x)")
        dispatchInteraction(.setBaseSpeed(value))
    }

    func setVideoEnhancementPreset(_ preset: VideoEnhancementPreset) {
        guard preset != videoEnhancementPreset else { return }
        let prev = videoEnhancementPreset
        videoEnhancementPreset = preset
        opticalFlowController.videoEnhancementPreset = preset
        opticalFlowController.updateRemoteFlowQualityCooperation()
        if preset == .off {
            qualityCompareMode = .off
            opticalFlowController.qualityCompareMode = .off
            opticalFlowController.isComparingOriginalQuality = false
        }
        opticalFlowController.refreshDisplayedFrameForQualityChange()
        recordUISwitch("setVideoEnhancementPreset \(prev.rawValue) -> \(preset.rawValue)")
    }

    func setVideoEnhancementStrength(_ strength: VideoEnhancementStrength) {
        guard strength != videoEnhancementStrength else { return }
        let prev = videoEnhancementStrength
        videoEnhancementStrength = strength
        opticalFlowController.videoEnhancementStrength = strength
        opticalFlowController.refreshDisplayedFrameForQualityChange()
        recordUISwitch("setVideoEnhancementStrength \(prev.rawValue) -> \(strength.rawValue)")
    }

    func setQualityCompareMode(_ mode: VideoEnhancementCompareMode) {
        guard mode != qualityCompareMode else { return }
        let prev = qualityCompareMode
        qualityCompareMode = mode
        opticalFlowController.qualityCompareMode = mode
        opticalFlowController.isComparingOriginalQuality = (mode == .original)
        opticalFlowController.refreshDisplayedFrameForQualityChange()
        recordUISwitch("setQualityCompareMode \(prev.rawValue) -> \(mode.rawValue)")
    }

    func setComparingOriginalQuality(_ comparing: Bool) {
        setQualityCompareMode(comparing ? .original : .off)
    }

    func togglePlayPause() {
        let nextState = activePaused ? "play" : "pause"
        recordUISwitch("togglePlayPause(\(nextState))")
        opticalFlowController.togglePlayPause()
        if opticalFlowController.isPaused {
            dispatchInteraction(.userPaused)
            saveWatchProgressNow()
        }
    }

    func seek(to seconds: Double) { opticalFlowController.seek(to: seconds) }
    func seekRelative(_ delta: Double) { opticalFlowController.seekRelative(delta) }
    func setAudioEnhancementPreset(_ preset: AudioEnhancementPreset) {
        audioEnhancementPreset = preset; opticalFlowController.setAudioEnhancementPreset(preset); recordUISwitch("audio=\(preset.rawValue)")
    }
    func setLabHighFPSLowResFallbackEnabled(_ enabled: Bool) {
        preferencesStore.labHighFPSLowResFallbackEnabled = enabled; opticalFlowController.setLabHighFPSLowResFallbackEnabled(enabled); recordUISwitch("labHighFPSLowRes=\(enabled)")
    }
    var activeCurrentTime: Double { opticalFlowController.currentTime }
    var activeDuration: Double { opticalFlowController.duration }

    var activePaused: Bool {
        opticalFlowController.isPaused
    }

    func startPlayback(seekTo: Double = 0, autoPlay: Bool = true) {
        guard let url = currentURL else { return }
        opticalFlowController.setLabHighFPSLowResFallbackEnabled(preferencesStore.labHighFPSLowResFallbackEnabled)
        opticalFlowController.setEDREnabled(isEDREnabled)
        opticalFlowController.setAspectFill(isAspectFill)
        opticalFlowController.isLoopingEnabled = isLooping
        bindSubtitleEngineHandlers()
        opticalFlowController.onPlaybackFinished = { [weak self] in
            guard let self else { return }
            if !self.isLooping && self.hasNextEpisode {
                self.playNextEpisode()
            }
        }
        if let accountID = activeMediaRequest?.accountID,
           let matchedAccount = mediaSourceStore.accounts.first(where: { $0.id == accountID }) {
            let storeRef = mediaSourceStore
            opticalFlowController.onRemoteCookieRefresh = { refreshedCookie in
                Task { @MainActor in
                    storeRef.addOrUpdate(account: matchedAccount, secret: refreshedCookie)
                }
            }
        } else {
            opticalFlowController.onRemoteCookieRefresh = nil
        }
        opticalFlowController.onRemoteVideoTrackUnplayable = { [weak self] reason in
            guard let self, !self.isStreamFallbackInFlight else { return }
            if let current = self.currentURL {
                self.autoFallbackAttemptedURLs.insert(current)
                if let currentID = self.currentStreamVariants.first(where: { $0.url == current })?.id {
                    self.autoFallbackAttemptedVariantIDs.insert(currentID)
                    self.unplayableVariantReasons[currentID] = Self.shortUnplayableVariantBadge(from: reason)
                }
            }
            let activeTitle = self.activeMediaRequest?.displayTitle ?? self.opticalFlowController.displayTitle
            let skipOriginalFallback = StreamContainerMagicProbe.shouldSkipOriginalStreamFallback(fileName: activeTitle)
            let candidates = self.currentStreamVariants.filter {
                $0.url != self.currentURL
                    && !self.autoFallbackAttemptedURLs.contains($0.url)
                    && !self.autoFallbackAttemptedVariantIDs.contains($0.id)
                    && !(skipOriginalFallback && $0.id == "quark-original")
            }
            if let fallback = candidates.first(where: { !$0.isHLS && $0.id != "quark-original" })
                ?? candidates.first(where: \.isHLS)
                ?? candidates.first {
                self.isStreamFallbackInFlight = true
                self.opticalFlowController.appendLog("[remote][fallback] \(reason)，自动切流 -> \(fallback.label)")
                self.showStreamNotice("已自动切换至 \(fallback.label)")
                self.opticalFlowController.stop()
                self.switchStreamVariant(fallback, isAutoFallback: true)
            } else {
                if PlaybackBackendRouter.isFFmpegKitAvailable {
                    self.opticalFlowController.upgradeCurrentStreamToFFmpeg(reason: reason)
                    return
                }
                let hasUntriedTranscode = self.currentStreamVariants.contains {
                    $0.id != "quark-original"
                        && $0.url != self.currentURL
                        && !self.autoFallbackAttemptedURLs.contains($0.url)
                        && !self.autoFallbackAttemptedVariantIDs.contains($0.id)
                }
                if hasUntriedTranscode {
                    self.opticalFlowController.recordExternalError("\(reason)。请点击底部「画质流」切换为「夸克 4K / 1080P」，或长按列表中的「缓存到本地离线精播」。")
                } else {
                    self.opticalFlowController.recordExternalError("\(reason)。当前云端所有可用画质流均非 iOS 原生支持封装（MP4/HLS），暂无法直接在线解码播放。")
                }
            }
        }
        opticalFlowController.onRemoteStreamFailed = { [weak self] detail in
            guard let self else { return false }
            if self.isStreamFallbackInFlight {
                return true
            }
            if detail.contains("-1004"),
               !self.didRetryLocalProxyAfter1004,
               let activeURL = self.currentURL,
               !activeURL.isFileURL {
                self.didRetryLocalProxyAfter1004 = true
                let resumeTime = self.activeCurrentTime > 0 ? self.activeCurrentTime : self.pendingSeekSeconds
                self.opticalFlowController.appendLog("[remote][proxy-heal] 检测到本地代理端口连接失败(-1004)，已重建 127.0.0.1 监听端口并原档重试")
                self.showStreamNotice("本地代理已重连，正在恢复当前画质")
                LocalHTTPStreamProxy.shared.restartListener()
                self.opticalFlowController.stop()
                self.startPlayback(seekTo: resumeTime, autoPlay: true)
                return true
            }
            let failedVariant = self.currentStreamVariants.first { $0.url == self.currentURL }
            let failedWasHLS = (failedVariant?.isHLS == true) || (self.activeMediaRequest?.isHLS == true)
            if let current = self.currentURL {
                self.autoFallbackAttemptedURLs.insert(current)
                if let currentID = failedVariant?.id {
                    self.autoFallbackAttemptedVariantIDs.insert(currentID)
                }
            }
            let candidates = self.currentStreamVariants.filter {
                $0.url != self.currentURL
                    && !self.autoFallbackAttemptedURLs.contains($0.url)
                    && !self.autoFallbackAttemptedVariantIDs.contains($0.id)
            }
            let fallback: StreamVariantOption?
            if failedWasHLS {
                fallback = candidates.first(where: { !$0.isHLS && $0.id != "quark-original" }) ?? candidates.first
            } else {
                fallback = candidates.first(where: { !$0.isHLS && $0.id != "quark-original" })
                    ?? candidates.first(where: \.isHLS)
                    ?? candidates.first
            }
            if let fallback {
                self.isStreamFallbackInFlight = true
                self.opticalFlowController.appendLog("[remote][fallback] 主流加载失败（\(detail)），自动切流 -> \(fallback.label)")
                self.showStreamNotice("主流超时/失败，已自动切换至 \(fallback.label)")
                self.opticalFlowController.stop()
                self.switchStreamVariant(fallback, isAutoFallback: true)
                return true
            }
            return false
        }
        let enableInterp = (interpolationMode == .vtOpticalFlow)
        opticalFlowController.load(
            url: url,
            spatial2x: enableInterp && vtSpatial2x,
            targetFPS: opticalFlowTargetFPS,
            startAt: seekTo,
            autoPlay: autoPlay,
            enableInterpolation: enableInterp,
            httpHeaders: activeMediaRequest?.headers ?? [:],
            displayTitle: activeMediaRequest?.displayTitle,
            streamLabel: activeMediaRequest?.sourceLabel ?? "",
            isHLS: activeMediaRequest?.isHLS ?? false
        )
        opticalFlowController.setSpeed(speed)
    }
}
