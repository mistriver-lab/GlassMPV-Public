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

private final class TelemetryLoopToken: @unchecked Sendable {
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
    private let telemetryLoopToken = TelemetryLoopToken()
    private var autoFallbackAttemptedURLs: Set<URL> = []
    private var autoFallbackAttemptedVariantIDs: Set<String> = []
    private var resumeToastTask: Task<Void, Never>?
    private var streamNoticeTask: Task<Void, Never>?
    private var pendingSeekSeconds: Double = 0
    private var thumbnailCapturedEntryIDs: Set<String> = []
    private var speedBeforeHold: Double = 1.0
    private var cloudContextGeneration: UInt64 = 0
    private var streamSwitchGeneration: UInt64 = 0
    private var isStreamFallbackInFlight: Bool = false
    private var didRetryLocalProxyAfter1004: Bool = false
    var memoryWarningObserver: NSObjectProtocol?
    var pipObserverHolders: [NSObjectProtocol] = []
    var didSetupPiP: Bool = false
    var wasPlayingBeforeBackgroundOrPiP: Bool = false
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

    var orderedStreamVariantsForPicker: [StreamVariantOption] {
        let playable = currentStreamVariants.filter { unplayableVariantReasons[$0.id] == nil }
        let unplayable = currentStreamVariants.filter { unplayableVariantReasons[$0.id] != nil }
        return playable + unplayable
    }

    func isCurrentStreamVariant(_ variant: StreamVariantOption) -> Bool {
        if variant.url == currentURL {
            return true
        }
        if let currentReq = activeMediaRequest {
            return currentReq.sourceLabel == variant.label && currentStreamVariants.contains(where: { $0.id == variant.id })
        }
        return false
    }

    nonisolated static func shortUnplayableVariantBadge(from reason: String) -> String {
        let upper = reason.uppercased()
        if upper.contains("MKV") || upper.contains("WEBM") {
            return "MKV 不支持"
        }
        if upper.contains("AVI") || upper.contains("RIFF") {
            return "AVI 不支持"
        }
        if upper.contains("FLV") {
            return "FLV 不支持"
        }
        if upper.contains("HTML") || upper.contains("JSON") {
            return "链接失效"
        }
        return "格式不支持"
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

    var currentFolderIntroSeconds: Int {
        preferencesStore.introDuration(forFolderKey: activeFolderKey)
    }

    func skipIntro() {
        let target = Double(currentFolderIntroSeconds)
        guard target >= 5 else { return }
        let clamped = activeDuration > 1 ? min(target, max(0, activeDuration - 5)) : target
        recordUISwitch("skipIntro -> \(Int(clamped))s")
        seek(to: clamped)
    }

    func rememberCurrentPositionAsIntro() {
        guard let folderKey = activeFolderKey, activeCurrentTime >= 15 else { return }
        let rounded = Int(activeCurrentTime.rounded())
        preferencesStore.setIntroDuration(rounded, forFolderKey: folderKey)
        showStreamNotice("已记住本目录片头 \(WatchHistoryEntry.formatClock(Double(rounded)))")
        recordUISwitch("rememberIntro -> \(rounded)s for \(folderKey)")
    }

    func resetCurrentFolderIntro() {
        guard let folderKey = activeFolderKey else { return }
        preferencesStore.clearIntroDuration(forFolderKey: folderKey)
        showStreamNotice("已恢复默认片头时长")
    }

    func beginHoldFastForward() {
        guard !isHoldFastForwarding, currentURL != nil else { return }
        speedBeforeHold = speed
        let holdRate = speed >= 2.0 ? min(3.0, speed + 0.5) : 2.0
        activeHoldFastForwardRate = holdRate
        isHoldFastForwarding = true
        opticalFlowController.setTemporarySpeedBoost(true)
        opticalFlowController.setSpeed(holdRate)
        recordUISwitch("holdFastForward -> \(String(format: "%.1f", holdRate))x")
    }

    func endHoldFastForward() {
        guard isHoldFastForwarding else { return }
        isHoldFastForwarding = false
        opticalFlowController.setSpeed(speedBeforeHold)
        opticalFlowController.setTemporarySpeedBoost(false)
    }

    func selectAudioTrack(at index: Int) {
        opticalFlowController.selectAudioTrack(at: index)
        recordUISwitch("selectAudioTrack(\(index))")
    }

    func playNextEpisode() {
        guard let idx = activePlaylistIndex, idx + 1 < activePlaylist.count else { return }
        playEpisode(at: idx + 1)
    }

    func playPreviousEpisode() {
        guard let idx = activePlaylistIndex, idx > 0 else { return }
        playEpisode(at: idx - 1)
    }

    func playEpisode(at index: Int, fromBeginning: Bool = false) {
        guard index >= 0 && index < activePlaylist.count,
              let accountID = activeMediaRequest?.accountID,
              let account = mediaSourceStore.accounts.first(where: { $0.id == accountID }) else {
            return
        }
        let targetItem = activePlaylist[index]
        let existingHistory = watchHistoryStore.entry(forCloudItemID: targetItem.id, accountID: accountID)
        let seekTarget: Double
        if !fromBeginning, let existingHistory, !existingHistory.isCompleted, existingHistory.positionSeconds >= 5.0 {
            seekTarget = max(0, existingHistory.positionSeconds - 2.0)
        } else {
            seekTarget = 0
        }

        let secret = mediaSourceStore.secret(for: account.id)
        let dirSubs = activeDirectorySubtitles
        let playlistSnapshot = activePlaylist
        let storeRef = mediaSourceStore
        isResolvingHistoryResume = true

        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isResolvingHistoryResume = false }
            do {
                let resolved: ResolvedPlaybackStream
                switch account.kind {
                case .quark:
                    resolved = try await QuarkDriveClient.resolvePlaybackStream(
                        item: targetItem,
                        cookie: secret,
                        preferTranscode: false,
                        onCookieRefresh: { refreshed in
                            Task { @MainActor in
                                storeRef.addOrUpdate(account: account, secret: refreshed)
                            }
                        }
                    )
                case .emby:
                    guard let baseURL = EmbyClient.normalizedBaseURL(account.baseURL) else {
                        throw MediaSourceClientError.invalidURL("Emby 地址无效")
                    }
                    resolved = try EmbyClient.buildPlaybackStream(
                        item: targetItem,
                        baseURL: baseURL,
                        token: secret,
                        preferHLS: false
                    )
                case .webdav:
                    resolved = try WebDAVClient.buildPlaybackStream(
                        item: targetItem,
                        username: account.username,
                        password: secret
                    )
                }

                let subCandidates = SubtitleManager.buildCloudSubtitleCandidates(
                    for: targetItem,
                    directorySubtitles: dirSubs,
                    account: account,
                    secret: secret,
                    isSingleVideoFolder: playlistSnapshot.count <= 1
                )

                let req = PlaybackMediaRequest(
                    url: resolved.url,
                    headers: resolved.headers,
                    displayTitle: resolved.title,
                    sourceLabel: "\(account.kind.shortBadge) · \(resolved.qualityLabel)",
                    isHLS: resolved.isHLS,
                    alternatives: resolved.alternatives,
                    accountID: account.id,
                    cloudItem: targetItem,
                    subtitleCandidates: subCandidates,
                    playlist: playlistSnapshot,
                    playlistIndex: index,
                    directorySubtitles: dirSubs,
                    folderKey: self.activeMediaRequest?.folderKey,
                    cloudParentFolderKey: self.activeMediaRequest?.cloudParentFolderKey ?? resolved.parentFolderKey ?? targetItem.parentFolderKey
                )
                self.openCloudStream(req, seekTo: seekTarget)
            } catch {
                self.opticalFlowController.recordExternalError("切换选集《\(targetItem.name)》失败：\(error.localizedDescription)")
            }
        }
    }

    func openCloudStream(
        _ request: PlaybackMediaRequest,
        seekTo: Double = 0,
        preferredSubtitleTrackID: String? = nil
    ) {
        opticalFlowController.clearError()
        cloudContextGeneration &+= 1
        streamSwitchGeneration &+= 1
        isStreamFallbackInFlight = false
        didRetryLocalProxyAfter1004 = false
        autoFallbackAttemptedURLs.removeAll()
        autoFallbackAttemptedVariantIDs.removeAll()
        activeMediaRequest = request
        currentStreamVariants = request.alternatives
        unplayableVariantReasons = [:]
        activePlaylist = request.playlist
        activePlaylistIndex = request.playlistIndex
        activeDirectorySubtitles = request.directorySubtitles
        recordUISwitch("openCloudStream(\(request.sourceLabel)) -> \(request.displayTitle)")
        beginPlayback(url: request.url, seekTo: seekTo)
        if !request.subtitleCandidates.isEmpty {
            let storeRef = mediaSourceStore
            subtitleManager.attachCloudCandidates(
                request.subtitleCandidates,
                preferredTitle: request.displayTitle,
                preferredTrackID: preferredSubtitleTrackID,
                isSingleVideoFolder: request.playlist.count <= 1
            ) { accountID in
                storeRef.secret(for: accountID)
            }
        }
    }

    func switchStreamVariant(_ variant: StreamVariantOption, isAutoFallback: Bool = false) {
        guard let currentReq = activeMediaRequest,
              (variant.url != currentURL || opticalFlowController.errorMessage != nil) else {
            isStreamFallbackInFlight = false
            return
        }
        if !isAutoFallback {
            didRetryLocalProxyAfter1004 = false
        }
        // 仅在用户主动切换（或重试原画）时重置自动回退黑名单，防止自动降档命中原画时循环重入
        if !isAutoFallback && variant.id == "quark-original" {
            autoFallbackAttemptedURLs.removeAll()
            autoFallbackAttemptedVariantIDs.removeAll()
            unplayableVariantReasons.removeValue(forKey: variant.id)
        }
        streamSwitchGeneration &+= 1
        let switchGen = streamSwitchGeneration
        let resumeTime = activeCurrentTime > 0 ? activeCurrentTime : pendingSeekSeconds
        if let accountID = currentReq.accountID,
           let account = mediaSourceStore.accounts.first(where: { $0.id == accountID }),
           account.kind == .quark,
           let item = currentReq.cloudItem {
            let secret = mediaSourceStore.secret(for: account.id)
            let storeRef = mediaSourceStore
            opticalFlowController.clearError()
            isResolvingHistoryResume = true
            recordUISwitch("switchStreamVariant(refresh quark) -> \(variant.label) (t=\(String(format: "%.1f", resumeTime))s)")
            Task { @MainActor [weak self] in
                guard let self else { return }
                defer {
                    if self.streamSwitchGeneration == switchGen {
                        self.isResolvingHistoryResume = false
                        self.isStreamFallbackInFlight = false
                    }
                }
                var targetVariant = variant
                if let resolved = try? await QuarkDriveClient.resolvePlaybackStream(
                    item: item,
                    cookie: secret,
                    preferTranscode: variant.id != "quark-original",
                    onCookieRefresh: { refreshed in
                        Task { @MainActor in
                            storeRef.addOrUpdate(account: account, secret: refreshed)
                        }
                    }
                ) {
                    self.currentStreamVariants = resolved.alternatives
                    if let refreshedMatch = resolved.alternatives.first(where: { $0.id == variant.id }) {
                        targetVariant = refreshedMatch
                    }
                }
                guard self.streamSwitchGeneration == switchGen,
                      self.currentURL != nil,
                      self.activeMediaRequest?.cloudItem?.id == item.id else {
                    return
                }
                self.isStreamFallbackInFlight = false
                self.applyStreamVariantSwitch(targetVariant, currentReq: currentReq, resumeTime: resumeTime)
            }
            return
        }
        isStreamFallbackInFlight = false
        recordUISwitch("switchStreamVariant -> \(variant.label) (t=\(String(format: "%.1f", resumeTime))s)")
        applyStreamVariantSwitch(variant, currentReq: currentReq, resumeTime: resumeTime)
    }

    private func applyStreamVariantSwitch(
        _ variant: StreamVariantOption,
        currentReq: PlaybackMediaRequest,
        resumeTime: Double
    ) {
        let preservedTrackID = subtitleManager.selectedTrackID
        let updatedVariants = currentStreamVariants.isEmpty ? currentReq.alternatives : currentStreamVariants
        let updated = PlaybackMediaRequest(
            url: variant.url,
            headers: variant.headers,
            displayTitle: currentReq.displayTitle,
            sourceLabel: variant.label,
            isHLS: variant.isHLS,
            alternatives: updatedVariants,
            accountID: currentReq.accountID,
            cloudItem: currentReq.cloudItem,
            subtitleCandidates: currentReq.subtitleCandidates,
            playlist: currentReq.playlist,
            playlistIndex: currentReq.playlistIndex,
            directorySubtitles: currentReq.directorySubtitles,
            folderKey: currentReq.folderKey,
            cloudParentFolderKey: currentReq.cloudParentFolderKey
        )
        activeMediaRequest = updated
        beginPlayback(url: updated.url, seekTo: resumeTime)
        if !updated.subtitleCandidates.isEmpty {
            let storeRef = mediaSourceStore
            subtitleManager.attachCloudCandidates(
                updated.subtitleCandidates,
                preferredTitle: updated.displayTitle,
                preferredTrackID: preservedTrackID,
                isSingleVideoFolder: updated.playlist.count <= 1
            ) { accountID in
                storeRef.secret(for: accountID)
            }
        }
    }

    func showStreamNotice(_ text: String) {
        streamNoticeTask?.cancel()
        streamNoticeText = text
        streamNoticeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(4.5))
            guard !Task.isCancelled else { return }
            self?.streamNoticeText = nil
        }
    }

    func reResolveCurrentCloudStream(preferTranscode: Bool = false) {
        guard let req = activeMediaRequest,
              let accountID = req.accountID,
              let account = mediaSourceStore.accounts.first(where: { $0.id == accountID }),
              let item = req.cloudItem else {
            return
        }
        let resumeTime = activeCurrentTime > 0 ? activeCurrentTime : pendingSeekSeconds
        let preservedTrackID = subtitleManager.selectedTrackID
        let secret = mediaSourceStore.secret(for: account.id)
        let storeRef = mediaSourceStore
        opticalFlowController.clearError()
        isResolvingHistoryResume = true
        recordUISwitch("reResolveCurrentCloudStream(\(item.name), preferTranscode=\(preferTranscode))")

        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isResolvingHistoryResume = false }
            do {
                let resolved: ResolvedPlaybackStream
                switch account.kind {
                case .quark:
                    resolved = try await QuarkDriveClient.resolvePlaybackStream(
                        item: item,
                        cookie: secret,
                        preferTranscode: preferTranscode,
                        onCookieRefresh: { refreshed in
                            Task { @MainActor in
                                storeRef.addOrUpdate(account: account, secret: refreshed)
                            }
                        }
                    )
                case .emby:
                    guard let baseURL = EmbyClient.normalizedBaseURL(account.baseURL) else {
                        throw MediaSourceClientError.invalidURL("Emby 地址无效")
                    }
                    resolved = try EmbyClient.buildPlaybackStream(
                        item: item,
                        baseURL: baseURL,
                        token: secret,
                        preferHLS: preferTranscode
                    )
                case .webdav:
                    resolved = try WebDAVClient.buildPlaybackStream(
                        item: item,
                        username: account.username,
                        password: secret
                    )
                }

                let updated = PlaybackMediaRequest(
                    url: resolved.url,
                    headers: resolved.headers,
                    displayTitle: resolved.title,
                    sourceLabel: "\(account.kind.shortBadge) · \(resolved.qualityLabel)",
                    isHLS: resolved.isHLS,
                    alternatives: resolved.alternatives,
                    accountID: account.id,
                    cloudItem: item,
                    subtitleCandidates: req.subtitleCandidates,
                    playlist: req.playlist,
                    playlistIndex: req.playlistIndex,
                    directorySubtitles: req.directorySubtitles,
                    folderKey: req.folderKey,
                    cloudParentFolderKey: req.cloudParentFolderKey ?? resolved.parentFolderKey ?? item.parentFolderKey
                )
                self.openCloudStream(updated, seekTo: resumeTime, preferredSubtitleTrackID: preservedTrackID)
            } catch {
                self.opticalFlowController.recordExternalError("刷新片源直链失败：\(error.localizedDescription)")
            }
        }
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
        isHoldFastForwarding = false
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

    private func beginPlayback(url: URL, seekTo: Double = 0) {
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

    private func resolveActiveHistoryEntryID(for url: URL) -> String {
        if let req = activeMediaRequest, let item = req.cloudItem {
            let kind: WatchHistorySourceKind
            switch item.sourceKind {
            case .quark: kind = .quark
            case .emby: kind = .emby
            case .webdav: kind = .webdav
            }
            return WatchHistoryEntry.makeEntryID(
                sourceKind: kind,
                accountID: req.accountID,
                cloudItemID: item.id
            )
        }
        if url.isFileURL {
            return WatchHistoryEntry.makeEntryID(sourceKind: .local, localURL: url)
        }
        return WatchHistoryEntry.makeEntryID(sourceKind: .streamURL, streamURL: url)
    }

    private func showResumeToast(at seconds: Double) {
        resumeToastTask?.cancel()
        resumeToastText = "已从 \(WatchHistoryEntry.formatClock(seconds)) 续播"
        resumeToastTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(4.0))
            guard !Task.isCancelled else { return }
            self?.resumeToastText = nil
        }
    }

    func saveWatchProgressNow(overridePosition: Double? = nil, forceThumbnail: Bool = false) {
        guard let url = currentURL else { return }
        let entryID = activeHistoryEntryID ?? resolveActiveHistoryEntryID(for: url)
        activeHistoryEntryID = entryID
        let pos = overridePosition ?? activeCurrentTime
        let dur = activeDuration
        guard pos.isFinite else { return }

        if let req = activeMediaRequest {
            let kind: WatchHistorySourceKind
            switch req.cloudItem?.sourceKind {
            case .quark: kind = .quark
            case .emby: kind = .emby
            case .webdav: kind = .webdav
            case nil: kind = .streamURL
            }
            let badge = req.cloudItem?.sourceKind.shortBadge ?? req.sourceLabel
            watchHistoryStore.upsertProgress(
                id: entryID,
                title: req.displayTitle,
                subtitle: req.cloudItem?.subtitle ?? req.sourceLabel,
                sourceKind: kind,
                sourceBadge: badge,
                accountID: req.accountID,
                cloudItem: req.cloudItem,
                cloudParentFolderKey: req.cloudParentFolderKey ?? req.cloudItem?.parentFolderKey,
                folderKey: req.folderKey,
                subtitleCandidates: req.subtitleCandidates.isEmpty ? nil : req.subtitleCandidates,
                selectedSubtitleTrackID: subtitleManager.selectedTrackID,
                streamURL: req.cloudItem == nil ? req.url : nil,
                artworkURL: req.cloudItem?.artworkURL,
                positionSeconds: pos,
                durationSeconds: dur > 0 ? dur : (req.cloudItem?.durationSeconds ?? 0)
            )
        } else if url.isFileURL {
            let resText = (activeVideoWidth > 0 && activeVideoHeight > 0) ? "\(activeVideoWidth)×\(activeVideoHeight)" : "本地视频"
            watchHistoryStore.upsertProgress(
                id: entryID,
                title: url.lastPathComponent,
                subtitle: resText,
                sourceKind: .local,
                sourceBadge: "本地",
                localURL: url,
                positionSeconds: pos,
                durationSeconds: dur
            )
        } else {
            watchHistoryStore.upsertProgress(
                id: entryID,
                title: url.lastPathComponent.isEmpty ? url.absoluteString : url.lastPathComponent,
                subtitle: url.host ?? "网络串流",
                sourceKind: .streamURL,
                sourceBadge: "网络流",
                streamURL: url,
                positionSeconds: pos,
                durationSeconds: dur
            )
        }

        if (forceThumbnail || pos >= 3.0) && !thumbnailCapturedEntryIDs.contains(entryID) {
            captureThumbnailIfNeeded(for: entryID)
        }
    }

    private func captureThumbnailIfNeeded(for entryID: String) {
        guard let pb = opticalFlowController.captureCurrentFrameForThumbnail() else { return }
        thumbnailCapturedEntryIDs.insert(entryID)
        let box = RemoteSendablePixelBuffer(buffer: pb)
        let storeRef = watchHistoryStore
        Task.detached(priority: .utility) {
            guard let jpegData = WatchHistoryStore.renderJPEGThumbnail(from: box.buffer) else { return }
            await MainActor.run {
                storeRef.saveThumbnailJPEG(jpegData, for: entryID)
            }
        }
    }

    func recordSelectedSubtitleTrackID(_ trackID: String?) {
        guard let entryID = activeHistoryEntryID else { return }
        watchHistoryStore.updateSubtitleContext(
            forID: entryID,
            selectedSubtitleTrackID: .some(trackID)
        )
    }

    private static func extractRawFolderKey(fromPinnedID pinnedID: String?, accountID: UUID) -> String? {
        guard let pinnedID, !pinnedID.isEmpty else { return nil }
        let prefix = "\(accountID.uuidString)::"
        if pinnedID.hasPrefix(prefix) {
            return String(pinnedID.dropFirst(prefix.count))
        }
        return nil
    }

    func resumeFromHistory(_ entry: WatchHistoryEntry, fromBeginning: Bool = false) {
        let seekTarget = (fromBeginning || entry.isCompleted) ? 0 : max(0, entry.positionSeconds - 2.0)
        opticalFlowController.clearError()

        switch entry.sourceKind {
        case .local:
            guard let path = entry.localFilePath else {
                opticalFlowController.recordExternalError("该本地视频记录缺少文件路径，请重新从文件或相册打开。")
                return
            }
            let url = URL(fileURLWithPath: path)
            guard FileManager.default.isReadableFile(atPath: path) else {
                opticalFlowController.recordExternalError("本地文件《\(entry.title)》已不存在或不可读取。")
                return
            }
            open(url: url, isSecurityScoped: false, seekTo: seekTarget)

        case .streamURL:
            guard let urlStr = entry.streamURLString, let url = URL(string: urlStr) else {
                opticalFlowController.recordExternalError("该串流记录地址无效。")
                return
            }
            open(url: url, isSecurityScoped: false, seekTo: seekTarget)

        case .quark, .emby, .webdav:
            guard let accountID = entry.accountID,
                  let account = mediaSourceStore.accounts.first(where: { $0.id == accountID }),
                  let itemID = entry.cloudItemID else {
                opticalFlowController.recordExternalError("关联的云端片源账号已删除或凭证缺失，请重新挂载后播放。")
                return
            }
            let secret = mediaSourceStore.secret(for: account.id)
            let initialParentKey = entry.cloudParentFolderKey
                ?? Self.extractRawFolderKey(fromPinnedID: entry.folderKey, accountID: account.id)
                ?? (account.kind == .webdav ? URL(string: itemID).flatMap { WebDAVClient.parentDirectoryURL(for: $0)?.absoluteString } : nil)
            let item = CloudMediaItem(
                id: itemID,
                name: entry.cloudItemName ?? entry.title,
                isDirectory: false,
                durationSeconds: entry.durationSeconds > 0 ? entry.durationSeconds : nil,
                fileExtension: entry.cloudItemExtension ?? (entry.title as NSString).pathExtension.lowercased(),
                subtitle: entry.subtitle,
                artworkURL: entry.artworkURLString.flatMap { URL(string: $0) },
                sourceKind: account.kind,
                mediaSourceId: entry.cloudMediaSourceID,
                container: entry.cloudContainer,
                directURL: account.kind == .webdav ? URL(string: itemID) : nil,
                parentFolderKey: initialParentKey
            )
            isResolvingHistoryResume = true
            let storeRef = mediaSourceStore
            Task { @MainActor [weak self] in
                guard let self else { return }
                defer { self.isResolvingHistoryResume = false }
                do {
                    let resolved: ResolvedPlaybackStream
                    switch account.kind {
                    case .quark:
                        resolved = try await QuarkDriveClient.resolvePlaybackStream(
                            item: item,
                            cookie: secret,
                            preferTranscode: false,
                            onCookieRefresh: { refreshed in
                                Task { @MainActor in
                                    storeRef.addOrUpdate(account: account, secret: refreshed)
                                }
                            }
                        )
                    case .emby:
                        guard let baseURL = EmbyClient.normalizedBaseURL(account.baseURL) else {
                            throw MediaSourceClientError.invalidURL("Emby 地址无效")
                        }
                        resolved = try EmbyClient.buildPlaybackStream(
                            item: item,
                            baseURL: baseURL,
                            token: secret,
                            preferHLS: false
                        )
                    case .webdav:
                        resolved = try WebDAVClient.buildPlaybackStream(
                            item: item,
                            username: account.username,
                            password: secret
                        )
                    }
                    let effectiveParentKey = initialParentKey ?? resolved.parentFolderKey
                    let effectiveFolderKey = entry.folderKey
                        ?? effectiveParentKey.map { PinnedFolder.makeID(accountID: account.id, folderKey: $0) }
                    let cachedSubs = entry.cachedSubtitleCandidates ?? []
                    let req = PlaybackMediaRequest(
                        url: resolved.url,
                        headers: resolved.headers,
                        displayTitle: resolved.title,
                        sourceLabel: "\(account.kind.shortBadge) · \(resolved.qualityLabel)",
                        isHLS: resolved.isHLS,
                        alternatives: resolved.alternatives,
                        accountID: account.id,
                        cloudItem: item,
                        subtitleCandidates: cachedSubs,
                        folderKey: effectiveFolderKey,
                        cloudParentFolderKey: effectiveParentKey
                    )
                    self.openCloudStream(
                        req,
                        seekTo: seekTarget,
                        preferredSubtitleTrackID: entry.selectedSubtitleTrackID
                    )
                    self.hydrateCloudFolderContextAfterResume(
                        entryID: entry.id,
                        account: account,
                        item: item,
                        knownParentFolderKey: effectiveParentKey,
                        preferredSubtitleTrackID: entry.selectedSubtitleTrackID
                    )
                } catch {
                    self.opticalFlowController.recordExternalError("续播《\(entry.title)》失败：\(error.localizedDescription)")
                }
            }
        }
    }

    private func hydrateCloudFolderContextAfterResume(
        entryID: String,
        account: MediaSourceAccount,
        item: CloudMediaItem,
        knownParentFolderKey: String?,
        preferredSubtitleTrackID: String?
    ) {
        let scanGen = cloudContextGeneration
        let secret = mediaSourceStore.secret(for: account.id)
        let storeRef = mediaSourceStore
        subtitleManager.isScanningCloudDirectory = true

        Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.cloudContextGeneration == scanGen {
                    self.subtitleManager.isScanningCloudDirectory = false
                }
            }

            var resolvedParentKey = knownParentFolderKey
            var effectiveItem = item
            var directoryItems: [CloudMediaItem] = []

            switch account.kind {
            case .quark:
                if resolvedParentKey == nil || resolvedParentKey?.isEmpty == true {
                    resolvedParentKey = await QuarkDriveClient.fetchParentFolderID(
                        fid: item.id,
                        cookie: secret,
                        onCookieRefresh: { refreshed in
                            Task { @MainActor in
                                storeRef.addOrUpdate(account: account, secret: refreshed)
                            }
                        }
                    )
                }
                if let parentKey = resolvedParentKey {
                    let quarkPid = parentKey.isEmpty ? "0" : parentKey
                    if let fetched = try? await QuarkDriveClient.listDirectory(
                        parentFid: quarkPid,
                        cookie: secret,
                        onCookieRefresh: { refreshed in
                            Task { @MainActor in
                                storeRef.addOrUpdate(account: account, secret: refreshed)
                            }
                        }
                    ) {
                        directoryItems = fetched
                    }
                }

            case .emby:
                if resolvedParentKey == nil || effectiveItem.embeddedSubtitleCandidates.isEmpty {
                    if let detailed = try? await EmbyClient.fetchItemDetail(
                        account: account,
                        token: secret,
                        itemId: item.id
                    ) {
                        effectiveItem = detailed
                        if resolvedParentKey == nil {
                            resolvedParentKey = detailed.parentFolderKey
                        }
                    }
                }
                if let parentKey = resolvedParentKey, !parentKey.isEmpty,
                   let fetched = try? await EmbyClient.listItems(
                    account: account,
                    token: secret,
                    parentId: parentKey
                   ) {
                    directoryItems = fetched
                }

            case .webdav:
                let parentURL = resolvedParentKey.flatMap { URL(string: $0) }
                    ?? item.directURL.flatMap { WebDAVClient.parentDirectoryURL(for: $0) }
                if let parentURL {
                    resolvedParentKey = parentURL.absoluteString
                    if let fetched = try? await WebDAVClient.listDirectory(
                        url: parentURL,
                        username: account.username,
                        password: secret
                    ) {
                        directoryItems = fetched
                    }
                }
            }

            guard self.cloudContextGeneration == scanGen,
                  let currentReq = self.activeMediaRequest,
                  currentReq.cloudItem?.id == item.id else {
                return
            }

            if let matchedFromDir = directoryItems.first(where: { $0.id == item.id }) {
                effectiveItem = matchedFromDir
            }
            let freshSecret = storeRef.secret(for: account.id)
            let dirSubs = directoryItems.filter { $0.isSubtitle }
            let videoPlaylist = directoryItems.filter { !$0.isDirectory && !$0.isSubtitle }
            let playlistIdx = videoPlaylist.firstIndex(where: { $0.id == item.id })
            let effectiveFolderKey = currentReq.folderKey
                ?? resolvedParentKey.map { PinnedFolder.makeID(accountID: account.id, folderKey: $0) }

            let subCandidates = SubtitleManager.buildCloudSubtitleCandidates(
                for: effectiveItem,
                directorySubtitles: dirSubs,
                account: account,
                secret: freshSecret,
                isSingleVideoFolder: videoPlaylist.count <= 1
            )

            let enrichedReq = PlaybackMediaRequest(
                url: currentReq.url,
                headers: currentReq.headers,
                displayTitle: currentReq.displayTitle,
                sourceLabel: currentReq.sourceLabel,
                isHLS: currentReq.isHLS,
                alternatives: currentReq.alternatives,
                accountID: currentReq.accountID,
                cloudItem: effectiveItem,
                subtitleCandidates: subCandidates,
                playlist: videoPlaylist,
                playlistIndex: playlistIdx,
                directorySubtitles: dirSubs,
                folderKey: effectiveFolderKey,
                cloudParentFolderKey: resolvedParentKey
            )
            self.activeMediaRequest = enrichedReq
            self.activePlaylist = videoPlaylist
            self.activePlaylistIndex = playlistIdx
            self.activeDirectorySubtitles = dirSubs

            if !subCandidates.isEmpty {
                self.subtitleManager.attachCloudCandidates(
                    subCandidates,
                    preferredTitle: effectiveItem.name,
                    preferredTrackID: preferredSubtitleTrackID,
                    isSingleVideoFolder: videoPlaylist.count <= 1
                ) { accID in
                    storeRef.secret(for: accID)
                }
            }

            self.watchHistoryStore.updateSubtitleContext(
                forID: entryID,
                cloudParentFolderKey: resolvedParentKey,
                folderKey: effectiveFolderKey,
                subtitleCandidates: subCandidates.isEmpty ? nil : subCandidates
            )
            self.opticalFlowController.appendLog(
                "[sub] 历史续播已扫描原云盘目录(\(resolvedParentKey ?? "unknown"))：发现 \(dirSubs.count) 条同目录字幕 / \(subCandidates.count) 条候选"
            )
        }
    }

    var currentInterpolationVerdict: InterpolationVerdict {
        InterpolationVerdict.evaluateANE(
            isEnabled: interpolationMode == .vtOpticalFlow,
            interpolatedCount: opticalFlowController.interpolatedFrameCount,
            failedCount: opticalFlowController.failedInterpolationCount,
            presentedCount: opticalFlowController.presentedFrameCount,
            actualOutputFPS: opticalFlowController.actualOutputFPS,
            sourceFPS: opticalFlowController.sourceFPS,
            errorMessage: opticalFlowController.errorMessage ?? opticalFlowController.lastInterpolationError,
            targetLabel: opticalFlowController.targetSummaryBadge
        )
    }

    func startRuntimeTelemetrySampling() {
        telemetryLoopToken.task?.cancel()
        updateBlackboxSessionMarker(memMB: DeviceDiagnosticsSampler.currentMemoryFootprintMB(), syncFlush: true)
        let loopTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, self.currentURL != nil else { break }
                self.captureRuntimeTelemetrySample()
                self.syncNowPlayingInfo()
            }
        }
        telemetryLoopToken.task = loopTask
    }

    func stopRuntimeTelemetrySampling() {
        telemetryLoopToken.task?.cancel()
        telemetryLoopToken.task = nil
    }

    func captureRuntimeTelemetrySample() {
        opticalFlowController.flushPublishedTelemetryIfNeeded(force: true)
        let verdict = currentInterpolationVerdict
        let metrics = hudMetrics
        let memMB = DeviceDiagnosticsSampler.currentMemoryFootprintMB()
        let sample = RuntimeTelemetrySample(
            playbackState: opticalFlowController.isPaused ? "已暂停" : "播放中",
            mediaTime: activeCurrentTime,
            width: metrics.width,
            height: metrics.height,
            sourceFPS: metrics.sourceFPS,
            outputFPS: metrics.outputFPS,
            droppedFrames: metrics.droppedFrames,
            aneInterpolated: opticalFlowController.interpolatedFrameCount,
            aneSkipped: opticalFlowController.skippedInterpolationCount,
            aneFailed: opticalFlowController.failedInterpolationCount,
            anePresented: opticalFlowController.presentedFrameCount,
            aneAvgMs: opticalFlowController.averageInterpolationMs,
            aneTargetFPS: interpolationMode == .vtOpticalFlow ? opticalFlowController.targetSummaryBadge : "原帧率",
            aneBackend: opticalFlowController.activeBackendLabel,
            aneQueueDepth: opticalFlowController.currentQueueDepthSnapshot(),
            avDeltaMs: opticalFlowController.latestAVDeltaMs,
            memoryFootprintMB: memMB,
            sceneCuts: opticalFlowController.sceneCutCount,
            flowAnomalies: opticalFlowController.flowAnomalyCount,
            bufferStalls: opticalFlowController.bufferStallCount,
            verdictLabel: verdict.shortLabel,
            thermalLevel: ThermalLevel(state: thermalState)
        )
        runtimeTimeline.append(sample)
        if runtimeTimeline.count > 500 {
            runtimeTimeline.removeFirst(runtimeTimeline.count - 500)
        }
        if currentURL != nil {
            lastSessionSummary = buildCurrentSessionSummary()
            CrashBlackboxRecorder.shared.record(category: "telemetry", message: sample.formatLogLine())
            updateBlackboxSessionMarker(memMB: memMB)
            persistLastSessionReport()
            if runtimeTimeline.count == 1 || runtimeTimeline.count % 3 == 0 {
                saveWatchProgressNow()
            }
        }
    }

    func persistLastSessionReport() {
        let content = exportDiagnosticReportText(includePersistedFallback: false)
        try? content.write(to: Self.persistedLastReportURL, atomically: true, encoding: .utf8)
    }

    func exportDiagnosticReportText(includePersistedFallback: Bool) -> String {
        if currentURL != nil || selfCheckReport.isEmpty {
            runRealDeviceSelfCheck()
        }
        let maxScreenFPS = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first?.screen.maximumFramesPerSecond ?? 60
        let deviceInfo = DeviceDiagnosticsSampler.deviceSummaryLine(maxScreenFPS: maxScreenFPS)

        let summary: SessionDiagnosticSummary
        var extraTelemetry: [String] = []
        if currentURL != nil {
            summary = buildCurrentSessionSummary()
        } else if let cached = lastSessionSummary {
            summary = cached
            extraTelemetry.append("Snapshot Source: last-session (cached before closeToHome)")
        } else {
            summary = buildCurrentSessionSummary()
        }

        let activeShaderHealth: String
        if currentURL == nil, let cached = lastSessionSummary, !cached.shaderHealthSummary.isEmpty {
            activeShaderHealth = cached.shaderHealthSummary
        } else {
            activeShaderHealth = opticalFlowController.shaderHealthSummary
        }

        var report = DiagnosticLogExporter.buildReport(
            version: AppReleaseInfo.displayVersion,
            deviceInfo: deviceInfo,
            engineName: summary.engineName,
            playbackState: summary.playbackState,
            resolution: summary.resolution,
            fpsSummary: summary.fpsSummary,
            decoderSummary: summary.decoderSummary,
            is4KGated: summary.is4KGated,
            telemetrySummary: summary.telemetrySummary + extraTelemetry,
            runtimeTimeline: runtimeTimeline.map { $0.formatLogLine() },
            uiAuditLogs: uiAuditLogs,
            selfCheck: selfCheckReport,
            hardwareSelfTest: latestHardwareSelfTestReport?.formattedText ?? "",
            proxyTelemetry: "\(activeShaderHealth) | proxy: \(LocalHTTPStreamProxy.shared.proxyDiagnosticSummary())",
            opticalLogs: opticalFlowController.diagnosticLogs
        )

        if includePersistedFallback,
           currentURL == nil,
           lastSessionSummary == nil,
           runtimeTimeline.isEmpty,
           let persisted = try? String(contentsOf: Self.persistedLastReportURL, encoding: .utf8),
           !persisted.isEmpty {
            report += "\n\n--- Previous Session Backup (Before Relaunch) ---\n\(persisted)"
        }
        if includePersistedFallback {
            appendCrashBlackboxSectionIfAvailable(to: &report)
        }
        return report
    }

    private func currentOpticalSelfCheckStatus() -> String {
        "\(opticalFlowController.capabilityDescription) | 模式=\(interpolationMode.rawValue) | 画质=\(videoEnhancementPreset.rawValue)(\(opticalFlowController.activeQualityPipelineLabel)) | HDR=\(opticalFlowController.hdrLabel)(EDR=\(isEDREnabled ? "ON" : "OFF")) | 目标=\(opticalFlowController.targetSummaryBadge) | 后端=\(opticalFlowController.activeBackendLabel) | 时钟=\(opticalFlowController.clockSourceLabel) | 补帧=\(opticalFlowController.interpolatedFrameCount) | 跳帧追赶=\(opticalFlowController.skippedInterpolationCount) | 失败=\(opticalFlowController.failedInterpolationCount) | 送显=\(opticalFlowController.presentedFrameCount) | 平均耗时=\(String(format: "%.1f", opticalFlowController.averageInterpolationMs))ms | 实测FPS=\(String(format: "%.1f", opticalFlowController.actualOutputFPS)) | err=\(opticalFlowController.errorMessage ?? opticalFlowController.lastInterpolationError ?? "none")"
    }

    func buildCurrentSessionSummary() -> SessionDiagnosticSummary {
        let metrics = hudMetrics
        let resolution = (metrics.width > 0 && metrics.height > 0)
            ? "\(metrics.width)×\(metrics.height)"
            : "暂无"
        let stateText = opticalFlowController.isPaused ? "已暂停" : "播放中"
        let verdict = currentInterpolationVerdict
        let engineLabel = interpolationMode == .vtOpticalFlow ? "ANE 光流核" : "原生硬解直通"
        let telemetrySummary = [
            "Interpolation Verdict: \(verdict.shortLabel) | \(verdict.detailText)",
            "HDR/EDR: \(metrics.hdrTag) (edr=\(isEDREnabled ? "ON" : "OFF"), active=\(metrics.isHDRActive ? "YES" : "NO")) | Fill=\(isAspectFill ? "Fill" : "Fit") | Loop=\(isLooping ? "ON" : "OFF")",
            "ANE Target: \(opticalFlowController.targetSummaryBadge) (requested=\(opticalFlowController.requestedTargetFPS.shortBadge), effective=\(opticalFlowController.effectiveTargetFPS.shortBadge)) | Engine Preference: \(interpolationEnginePreference.shortBadge) | ANE Backend: \(opticalFlowController.activeBackendLabel) | Clock: \(opticalFlowController.clockSourceLabel) | spatial2x=\(opticalFlowController.enableSpatial2xUpscale ? "ON" : "OFF")",
            "Resolution Chain: \(metrics.resolutionChainSummary.isEmpty ? resolution : metrics.resolutionChainSummary)",
            "Quality Enhance: \(videoEnhancementPreset.rawValue) (\(videoEnhancementStrength.rawValue)) -> \(opticalFlowController.activeQualityPipelineLabel) | avgMs=\(String(format: "%.2f", opticalFlowController.averageQualityEnhanceMs))",
            "ANE Counters: interpolated=\(opticalFlowController.interpolatedFrameCount) | skipped=\(opticalFlowController.skippedInterpolationCount) | failed=\(opticalFlowController.failedInterpolationCount) | presented=\(opticalFlowController.presentedFrameCount) | avgMs=\(String(format: "%.1f", opticalFlowController.averageInterpolationMs)) | actualFPS=\(String(format: "%.1f", opticalFlowController.actualOutputFPS)) | queueDepth=\(opticalFlowController.currentQueueDepthSnapshot()) | avDelta=\(opticalFlowController.latestAVDeltaMs.map { String(format: "%+.1fms", $0) } ?? "--") | cuts=\(opticalFlowController.sceneCutCount) (flash=\(opticalFlowController.flashBypassCount), collapse=\(opticalFlowController.flowCollapseCount)) | flowAnom=\(opticalFlowController.flowAnomalyCount) (peakOutlier=\(String(format: "%.1f%%", opticalFlowController.peakOutlierRatio * 100)), peakFbBad=\(String(format: "%.1f%%", opticalFlowController.peakFBInconsistentRatio * 100))) | drop(late=\(opticalFlowController.dropLateCount),busy=\(opticalFlowController.dropBusyCount),in=\(opticalFlowController.dropInputOverflowCount),qfull=\(opticalFlowController.dropQueueOverflowCount)) | bufStalls=\(opticalFlowController.bufferStallCount)"
        ]
        return SessionDiagnosticSummary(
            capturedAt: Date(),
            engineName: engineLabel,
            playbackState: stateText,
            resolution: resolution,
            fpsSummary: metrics.fpsSummary,
            decoderSummary: "\(metrics.codec) / \(metrics.decoderBadge)",
            is4KGated: isSuperResolutionDisabledBy4K,
            telemetrySummary: telemetrySummary,
            mediaFilename: currentURL?.lastPathComponent ?? "",
            shaderHealthSummary: opticalFlowController.shaderHealthSummary,
            opticalStatusSummary: currentOpticalSelfCheckStatus()
        )
    }

    func retryWithoutInterpolation() {
        let resumeTime = opticalFlowController.currentTime > 0 ? opticalFlowController.currentTime : pendingSeekSeconds
        interpolationMode = .off
        vtSpatial2x = false
        opticalFlowController.clearError()
        recordUISwitch("retryWithoutInterpolation -> 原帧率直通")
        if currentURL != nil {
            startPlayback(seekTo: resumeTime, autoPlay: true)
        }
    }

    func runRealDeviceSelfCheck() {
        let verdict = currentInterpolationVerdict
        let maxScreenFPS = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first?.screen.maximumFramesPerSecond ?? 60

        let importCheck: String = {
            do {
                try FileManager.default.createDirectory(
                    at: LocalMediaImporter.importsDirectory,
                    withIntermediateDirectories: true
                )
                let currentReadable = currentURL.map {
                    $0.isFileURL ? FileManager.default.isReadableFile(atPath: $0.path(percentEncoded: false)) : true
                } ?? true
                return "PASS (沙盒导入目录可写, 当前片源可读=\(currentReadable))"
            } catch {
                return "FAIL (\(error.localizedDescription))"
            }
        }()

        let opticalStatus: String = {
            if currentURL == nil, let cached = lastSessionSummary, !cached.opticalStatusSummary.isEmpty {
                return "已停播(上次会话) | \(cached.opticalStatusSummary)"
            }
            return currentOpticalSelfCheckStatus()
        }()

        let gateStatus = isSuperResolutionDisabledBy4K ? "已触发4K禁超分" : "允许2×空间超分"
        let headerVerdictText: String = {
            if currentURL == nil, let cached = lastSessionSummary {
                return "已停播(上次会话: \(cached.resolution) | \(cached.fpsSummary))"
            }
            return "\(verdict.shortLabel) (\(verdict.detailText))"
        }()
        let reportedShaderHealth: String = {
            if currentURL == nil, let cached = lastSessionSummary, !cached.shaderHealthSummary.isEmpty {
                return cached.shaderHealthSummary
            }
            return opticalFlowController.shaderHealthSummary
        }()
        var lines = [
            "=== GlassMPV 运行状态摘要 ===",
            "版本: \(AppReleaseInfo.displayVersion) | 模式: \(interpolationMode.rawValue) | 4K超分门控: \(gateStatus) | 补帧判定: \(headerVerdictText)",
            "1. 屏幕 ProMotion 上限: \(maxScreenFPS) Hz \(maxScreenFPS >= 120 ? "(PASS)" : "(非120Hz)")",
            "2. 本地/相册导入沙盒通道: \(importCheck)",
            "3. ANE 光流与硬解直通核: \(opticalStatus)",
            "4. 着色器与渲染管线: \(reportedShaderHealth)",
            "5. 本地代理遥测: \(LocalHTTPStreamProxy.shared.proxyDiagnosticSummary())",
            "6. 黑匣子采样: 共 \(runtimeTimeline.count) 条（最近判定=\(runtimeTimeline.last?.verdictLabel ?? "无")）"
        ]
        if currentURL == nil, let cached = lastSessionSummary {
            lines.append("[上次会话缓存] \(cached.mediaFilename) | \(cached.resolution) | \(cached.fpsSummary) | \(cached.decoderSummary)")
            if let lastLine = cached.telemetrySummary.last {
                lines.append("[上次会话计数] \(lastLine)")
            }
        }
        if let hwReport = latestHardwareSelfTestReport {
            lines.append("[真机\(hwReport.items.count)项硬件自测] \(hwReport.passedCount)/\(hwReport.items.count) PASS")
        }
        selfCheckReport = lines.joined(separator: "\n")
    }

    func runHardwareSelfTestSuite() {
        guard !isRunningHardwareSelfTest else { return }
        isRunningHardwareSelfTest = true
        recordUISwitch("runHardwareSelfTestSuite")
        Task { @MainActor [weak self] in
            let report = await RealDeviceDiagnosticSuite.runAllChecks()
            guard let self else { return }
            self.latestHardwareSelfTestReport = report
            self.isRunningHardwareSelfTest = false
            self.runRealDeviceSelfCheck()
            self.opticalFlowController.appendLog("[diag] 真机\(report.items.count)项硬件自测完成: \(report.passedCount)/\(report.items.count) PASS")
        }
    }

    func exportCurrentFrameDiagnosticQuadPNG() throws -> URL {
        guard let data = opticalFlowController.captureCurrentFrameDiagnosticQuadPNG() else {
            throw NSError(
                domain: "GlassMPV.DiagnosticSnapshot",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "当前尚未捕获到已渲染的视频帧，请先播放视频后再抓拍诊断图。"]
            )
        }
        let url = try FlowDiagnosticSnapshotBuilder.writeSnapshotPNG(data: data)
        recordUISwitch("exportCurrentFrameDiagnosticQuadPNG (\(data.count) bytes)")
        return url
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
        speed = value
        recordUISwitch("setSpeed(\(String(format: "%.2g", value))x)")
        opticalFlowController.setSpeed(value)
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
            wasPlayingBeforeBackgroundOrPiP = false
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

    private func startPlayback(seekTo: Double = 0, autoPlay: Bool = true) {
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
