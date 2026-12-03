import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers


struct LiquidGlassPlayerView: View {
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject var coordinator: PlayerCoordinator
    @ObservedObject private var optical: OpticalFlowPlayerController
    @ObservedObject private var mediaSourceStore: MediaSourceStore
    @ObservedObject private var subtitleManager: SubtitleManager
    @ObservedObject private var watchHistoryStore: WatchHistoryStore
    @ObservedObject private var preferencesStore: UserPreferencesStore

    @State private var showHUD: Bool = true
    @State private var showStatsHUD: Bool = false
    @State private var showFPSPicker: Bool = false
    @State private var showQualityPicker: Bool = false
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var showURLPrompt: Bool = false
    @State private var streamURLInput: String = ""
    @State private var showEnhancementSheet: Bool = false
    @State private var showSubtitleSheet: Bool = false
    @State private var showPlaylistSheet: Bool = false
    @State private var showHistorySheet: Bool = false
    @State private var showChangelogSheet: Bool = false
    @State private var showDiagnosticSheet: Bool = false
    @State private var showAddMediaSourceSheet: Bool = false
    @State private var showUnifiedSettingsSheet: Bool = false
    @State private var unifiedSettingsInitialTab: PlayerSettingsTab = .video
    @State private var dismissedSkipIntro: Bool = false
    @State private var dismissedUpNext: Bool = false
    @State private var isScrubbing: Bool = false
    @State private var scrubTime: Double = 0
    @State private var isScreenLocked: Bool = false
    @State private var showUnlockPill: Bool = false
    @State private var showRemainingTime: Bool = true
    @State private var gestureFeedback: PlayerGestureFeedbackState = .none
    @State private var skipAccumulatedSeconds: Int = 0
    @State private var skipIsRight: Bool = true
    @State private var hudAutoHideTask: Task<Void, Never>?
    @State private var fpsAutoCloseTask: Task<Void, Never>?
    @State private var gestureFeedbackTask: Task<Void, Never>?
    @State private var unlockPillTask: Task<Void, Never>?

    init(coordinator: PlayerCoordinator) {
        self.coordinator = coordinator
        self._optical = ObservedObject(wrappedValue: coordinator.opticalFlowController)
        self._mediaSourceStore = ObservedObject(wrappedValue: coordinator.mediaSourceStore)
        self._subtitleManager = ObservedObject(wrappedValue: coordinator.subtitleManager)
        self._watchHistoryStore = ObservedObject(wrappedValue: coordinator.watchHistoryStore)
        self._preferencesStore = ObservedObject(wrappedValue: coordinator.preferencesStore)
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if coordinator.currentURL != nil {
                OpticalFlowVideoSurface(controller: optical)
                    .ignoresSafeArea()

                PlayerGestureOverlay(
                    isLocked: isScreenLocked,
                    isGesturesEnabled: preferencesStore.gesturesEnabled,
                    skipIntervalSeconds: preferencesStore.skipIntervalSeconds,
                    isAspectFill: coordinator.isAspectFill,
                    currentTime: coordinator.activeCurrentTime,
                    duration: coordinator.activeDuration,
                    onSingleTap: {
                        if isScreenLocked {
                            triggerUnlockPill()
                            return
                        }
                        if showFPSPicker || showQualityPicker {
                            optical.notifyHUDTransitioning()
                            withAnimation(.easeOut(duration: 0.16)) {
                                showFPSPicker = false
                                showQualityPicker = false
                            }
                            fpsAutoCloseTask?.cancel()
                            scheduleHUDAutoHide()
                            return
                        }
                        optical.notifyHUDTransitioning()
                        withAnimation(.easeOut(duration: 0.16)) {
                            showHUD.toggle()
                        }
                        if showHUD {
                            scheduleHUDAutoHide()
                        } else {
                            hudAutoHideTask?.cancel()
                        }
                    },
                    onTogglePlayPause: {
                        coordinator.togglePlayPause()
                        optical.notifyHUDTransitioning()
                        withAnimation(.easeOut(duration: 0.16)) {
                            showHUD = true
                        }
                        if coordinator.activePaused {
                            hudAutoHideTask?.cancel()
                        } else {
                            scheduleHUDAutoHide()
                        }
                    },
                    onDoubleTapSkip: { delta in
                        coordinator.seekRelative(delta)
                        triggerSkipFeedback(delta: Int(delta))
                    },
                    onHoldSpeedChanged: { active in
                        withAnimation(.easeInOut(duration: 0.15)) {
                            if active {
                                coordinator.beginHoldFastForward()
                            } else {
                                coordinator.endHoldFastForward()
                            }
                        }
                    },
                    onScrubChanged: { target, delta in
                        isScrubbing = true
                        scrubTime = target
                        hudAutoHideTask?.cancel()
                        gestureFeedback = .scrub(target: target, duration: coordinator.activeDuration, delta: delta)
                    },
                    onScrubEnded: { target in
                        isScrubbing = false
                        coordinator.seek(to: target)
                        gestureFeedback = .none
                        scheduleHUDAutoHide()
                    },
                    onBrightnessChanged: { level in
                        if level < 0 {
                            scheduleGestureFeedbackClear()
                        } else {
                            gestureFeedbackTask?.cancel()
                            gestureFeedback = .brightness(level)
                        }
                    },
                    onVolumeChanged: { level in
                        if level < 0 {
                            scheduleGestureFeedbackClear()
                        } else {
                            gestureFeedbackTask?.cancel()
                            gestureFeedback = .volume(level)
                        }
                    },
                    onPinchZoomChanged: { targetFill in
                        coordinator.setAspectFill(targetFill)
                        gestureFeedbackTask?.cancel()
                        withAnimation(.easeOut(duration: 0.15)) {
                            gestureFeedback = .zoom(isFill: targetFill)
                        }
                        scheduleGestureFeedbackClear(delay: 0.9)
                    }
                )
                .ignoresSafeArea()
            }

            if coordinator.currentURL == nil {
                InfuseHomeShellView(
                    coordinator: coordinator,
                    showURLPrompt: $showURLPrompt,
                    showAddMediaSourceSheet: $showAddMediaSourceSheet,
                    showHistorySheet: $showHistorySheet,
                    showEnhancementSheet: $showEnhancementSheet,
                    showDiagnosticSheet: $showDiagnosticSheet,
                    showChangelogSheet: $showChangelogSheet
                ) {
                    PhotosPicker(selection: $selectedPhotoItem, matching: .videos, photoLibrary: .shared()) {
                        VStack(spacing: 6) {
                            Image(systemName: "photo.on.rectangle.angled")
                                .font(.title3)
                                .foregroundStyle(.indigo)
                            Text("系统相册")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.primary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 18))
                }
            } else {
                if optical.qualityCompareMode != .off {
                    VStack {
                        Button {
                            coordinator.setQualityCompareMode(.off)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: optical.qualityCompareMode == .split ? "rectangle.split.2x1" : "eye")
                                Text(optical.qualityCompareMode == .split ? "左 原画 ｜ 右 增强 · 点击退出分屏" : "全屏原画对比中 · 点击恢复增强")
                            }
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(optical.qualityCompareMode == .split ? Color.cyan : Color.yellow))
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 14)
                        Spacer()
                    }
                }
                if subtitleManager.isEnabled, subtitleManager.selectedTrackID != nil {
                    SubtitleOverlayView(
                        subtitleManager: subtitleManager,
                        optical: optical,
                        bottomInset: (showHUD && !isScreenLocked) ? 108.0 : 0.0
                    )
                    .allowsHitTesting(false)
                }

                PlayerGestureFeedbackOverlay(
                    feedback: gestureFeedback,
                    isHoldFastForwarding: coordinator.isHoldFastForwarding
                )

                let topBannerOffset = PlayerOverlayLayoutPolicy.topBannerPaddingTop(
                    showHUD: showHUD,
                    showStatsHUD: showStatsHUD
                )
                if let notice = coordinator.streamNoticeText, coordinator.resumeToastText == nil {
                    VStack {
                        HStack(spacing: 8) {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.cyan)
                            Text(notice)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(Color.black.opacity(0.78)))
                        .overlay(Capsule().strokeBorder(Color.cyan.opacity(0.35), lineWidth: 0.8))
                        .padding(.top, topBannerOffset)
                        Spacer()
                    }
                    .transition(.move(edge: .top).combined(with: .opacity))
                }

                if let toast = coordinator.resumeToastText, optical.presentedFrameCount > 0 {
                    VStack {
                        HStack(spacing: 10) {
                            Image(systemName: "clock.arrow.circlepath")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.cyan)
                            Text(toast)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white)
                            Button("从头播放") {
                                coordinator.seek(to: 0)
                                coordinator.resumeToastText = nil
                            }
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.cyan)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(Color.black.opacity(0.75)))
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8))
                        .padding(.top, topBannerOffset)
                        Spacer()
                    }
                    .transition(.move(edge: .top).combined(with: .opacity))
                }

                if showStatsHUD {
                    VStack {
                        HStack {
                            compactStatsHUD(metrics: coordinator.hudMetrics)
                            Spacer()
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, showHUD ? 60 : 14)
                    .allowsHitTesting(false)
                    .animation(.easeInOut(duration: 0.2), value: showHUD)
                    .transition(.opacity)
                }

                if isScreenLocked {
                    if showUnlockPill {
                        HStack {
                            Button {
                                withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                                    isScreenLocked = false
                                    showUnlockPill = false
                                    showHUD = true
                                }
                                unlockPillTask?.cancel()
                                scheduleHUDAutoHide()
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "lock.open.fill")
                                        .font(.caption.weight(.bold))
                                    Text("点击解锁")
                                        .font(.caption.weight(.semibold))
                                }
                                .foregroundStyle(.black)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 9)
                                .background(Capsule().fill(Color.cyan))
                                .shadow(color: .black.opacity(0.35), radius: 6, y: 2)
                            }
                            .buttonStyle(.plain)
                            .padding(.leading, 18)
                            Spacer()
                        }
                        .transition(.opacity)
                    }
                } else {
                    playerHUDOverlay
                        .opacity(showHUD ? 1 : 0)
                        .allowsHitTesting(showHUD)
                        .accessibilityHidden(!showHUD)

                    skipIntroOverlayCard
                    upNextEpisodeOverlayCard
                }
            }

            if let loadingMessage = PlayerOverlayLayoutPolicy.activeCenterLoadingMessage(
                isImportingFile: coordinator.isImportingFile,
                isResolvingHistoryResume: coordinator.isResolvingHistoryResume,
                hasActiveURL: coordinator.currentURL != nil,
                hasError: optical.errorMessage != nil,
                isLoadingPipeline: optical.isLoadingPipeline,
                presentedFrameCount: optical.presentedFrameCount,
                pipelineStatusText: optical.pipelineStatusText
            ) {
                loadingStatusPill(
                    PlayerOverlayLayoutPolicy.loadingMessageWithSpeed(
                        baseMessage: loadingMessage,
                        networkBytesPerSecond: optical.networkBytesPerSecond
                    )
                )
            } else if coordinator.currentURL != nil,
                      let bufferingText = PlayerOverlayLayoutPolicy.activeBufferingBannerText(
                        isRemoteBuffering: optical.isRemoteBuffering,
                        isLoadingPipeline: optical.isLoadingPipeline,
                        hasError: optical.errorMessage != nil,
                        networkBytesPerSecond: optical.networkBytesPerSecond
                      ) {
                BufferingSpeedPill(text: bufferingText)
                    .transition(.opacity)
            }

            if let error = optical.errorMessage {
                playbackErrorBanner(error)
            }
        }
        .onAppear {
            showStatsHUD = preferencesStore.showDeveloperHUD
            coordinator.ensurePictureInPictureAttachedIfPossible()
            if coordinator.interpolationEnginePreference == .gpu4KNative {
                coordinator.setInterpolationEnginePreference(.aneNeural)
            }
        }
        .onChange(of: preferencesStore.showDeveloperHUD) { _, val in
            showStatsHUD = val
        }
        .onChange(of: selectedPhotoItem) { _, newItem in
            guard let newItem else { return }
            selectedPhotoItem = nil
            coordinator.importFromPhotosItem(newItem)
        }
        .onChange(of: coordinator.currentURL) { _, newURL in
            if newURL != nil {
                isScreenLocked = false
                showUnlockPill = false
                dismissedSkipIntro = false
                dismissedUpNext = false
                gestureFeedback = .none
                showHUD = true
                scheduleHUDAutoHide()
                coordinator.ensurePictureInPictureAttachedIfPossible()
            } else {
                isScreenLocked = false
                showUnlockPill = false
                dismissedSkipIntro = false
                dismissedUpNext = false
                gestureFeedback = .none
                hudAutoHideTask?.cancel()
            }
            coordinator.refreshPictureInPicturePolicy()
        }
        .onChange(of: optical.isPaused) { _, paused in
            if paused {
                hudAutoHideTask?.cancel()
                if !isScreenLocked {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showHUD = true
                    }
                }
            } else if showHUD {
                scheduleHUDAutoHide()
            }
            coordinator.refreshPictureInPicturePolicy()
        }
        .onChange(of: showEnhancementSheet) { _, presented in
            if !presented && showHUD {
                scheduleHUDAutoHide()
            }
        }
        .onChange(of: showDiagnosticSheet) { _, presented in
            if !presented && showHUD {
                scheduleHUDAutoHide()
            }
        }
        .onChange(of: showSubtitleSheet) { _, presented in
            if !presented && showHUD {
                scheduleHUDAutoHide()
            }
        }
        .onChange(of: showPlaylistSheet) { _, presented in
            if !presented && showHUD {
                scheduleHUDAutoHide()
            }
        }
        .onChange(of: showUnifiedSettingsSheet) { _, presented in
            if !presented && showHUD {
                scheduleHUDAutoHide()
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            coordinator.handleScenePhaseChange(newPhase)
        }
        .onChange(of: preferencesStore.autoPictureInPicture) { _, _ in
            coordinator.refreshPictureInPicturePolicy()
        }
        .alert("打开网络视频流", isPresented: $showURLPrompt) {
            TextField("https:// 视频地址", text: $streamURLInput)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("播放") {
                let trimmed = streamURLInput.trimmingCharacters(in: .whitespacesAndNewlines)
                if let url = URL(string: trimmed) {
                    coordinator.open(url: url, isSecurityScoped: false)
                }
            }
            Button("取消", role: .cancel) {}
        }
        .sheet(isPresented: $showEnhancementSheet) {
            EnhancementControlSheet(coordinator: coordinator)
                .presentationDetents([.medium, .large])
                .presentationBackground(.ultraThinMaterial)
        }
        .sheet(isPresented: $showChangelogSheet) {
            ReleaseNotesSheet()
                .presentationDetents([.medium, .large])
                .presentationBackground(.ultraThinMaterial)
        }
        .sheet(isPresented: $showDiagnosticSheet) {
            DiagnosticLogSheet(coordinator: coordinator)
                .presentationDetents([.medium, .large])
                .presentationBackground(.ultraThinMaterial)
        }
        .sheet(isPresented: $showAddMediaSourceSheet) {
            AddMediaSourceSheet(store: mediaSourceStore)
                .presentationDetents([.medium, .large])
                .presentationBackground(.ultraThinMaterial)
        }
        .sheet(isPresented: $showSubtitleSheet) {
            SubtitleControlSheet(coordinator: coordinator)
                .presentationDetents([.medium, .large])
                .presentationBackground(.ultraThinMaterial)
        }
        .sheet(isPresented: $showPlaylistSheet) {
            EpisodePlaylistSheet(coordinator: coordinator)
                .presentationDetents([.medium, .large])
                .presentationBackground(.ultraThinMaterial)
        }
        .sheet(isPresented: $showHistorySheet) {
            WatchHistorySheet(coordinator: coordinator)
                .presentationDetents([.medium, .large])
                .presentationBackground(.ultraThinMaterial)
        }
        .sheet(isPresented: $showUnifiedSettingsSheet) {
            PlayerUnifiedSettingsSheet(
                coordinator: coordinator,
                initialTab: unifiedSettingsInitialTab
            ) {
                showDiagnosticSheet = true
            }
            .presentationDetents([.medium, .large])
            .presentationBackground(.ultraThinMaterial)
        }
    }

    private func scheduleHUDAutoHide() {
        hudAutoHideTask?.cancel()
        guard coordinator.currentURL != nil,
              !isScreenLocked,
              !coordinator.activePaused,
              !isScrubbing,
              !showFPSPicker,
              !showQualityPicker,
              !showEnhancementSheet,
              !showSubtitleSheet,
              !showPlaylistSheet,
              !showUnifiedSettingsSheet,
              !showDiagnosticSheet else {
            return
        }
        hudAutoHideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(4.5))
            guard !Task.isCancelled,
                  coordinator.currentURL != nil,
                  !isScreenLocked,
                  !coordinator.activePaused,
                  !isScrubbing,
                  !showFPSPicker,
                  !showQualityPicker,
                  !showEnhancementSheet,
                  !showSubtitleSheet,
                  !showPlaylistSheet,
                  !showUnifiedSettingsSheet,
                  !showDiagnosticSheet else {
                return
            }
            optical.notifyHUDTransitioning()
            withAnimation(.easeOut(duration: 0.16)) {
                showHUD = false
            }
        }
    }

    private func triggerUnlockPill() {
        unlockPillTask?.cancel()
        withAnimation(.easeInOut(duration: 0.2)) {
            showUnlockPill = true
        }
        unlockPillTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.2)) {
                showUnlockPill = false
            }
        }
    }

    private func triggerSkipFeedback(delta: Int) {
        let isRight = delta >= 0
        if case .skip = gestureFeedback, skipIsRight == isRight {
            skipAccumulatedSeconds += delta
        } else {
            skipAccumulatedSeconds = delta
            skipIsRight = isRight
        }
        withAnimation(.easeOut(duration: 0.12)) {
            gestureFeedback = .skip(seconds: skipAccumulatedSeconds, isRight: isRight)
        }
        scheduleGestureFeedbackClear(delay: 0.75)
    }

    private func scheduleGestureFeedbackClear(delay: Double = 0.6) {
        gestureFeedbackTask?.cancel()
        gestureFeedbackTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                gestureFeedback = .none
            }
            skipAccumulatedSeconds = 0
        }
    }

    private func scheduleFPSPickerAutoClose() {
        fpsAutoCloseTask?.cancel()
        fpsAutoCloseTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(0.65))
            guard !Task.isCancelled else { return }
            withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                showFPSPicker = false
            }
            scheduleHUDAutoHide()
        }
    }

    // MARK: - Minimalist Infuse 8 Floating Player HUD

    private var usesLightweightHighFPSHUD: Bool {
        optical.isInterpolationEnabled
            && !optical.isPaused
            && optical.effectiveTargetFPS == .fps120
    }

    @ViewBuilder
    private func hudPanelSurface<Content: View>(
        cornerRadius: CGFloat,
        @ViewBuilder content: () -> Content
    ) -> some View {
        if usesLightweightHighFPSHUD {
            content()
                .background(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(Color.black.opacity(0.72))
                        .overlay(
                            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                .strokeBorder(
                                    LinearGradient(
                                        colors: [Color.white.opacity(0.24), Color.white.opacity(0.08)],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    ),
                                    lineWidth: 0.8
                                )
                        )
                )
        } else {
            content()
                .glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
        }
    }

    private var playerHUDOverlay: some View {
        ZStack {
            VStack(spacing: 0) {
                LinearGradient(
                    colors: [Color.black.opacity(0.74), Color.black.opacity(0.28), Color.clear],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 132)

                Spacer()

                LinearGradient(
                    colors: [Color.clear, Color.black.opacity(0.32), Color.black.opacity(0.78)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 178)
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)

            VStack {
                // 顶栏：关闭 + 片名/元数据胶囊 + 系统时钟电量 + 屏幕工具 + 可选开发者角标
                HStack(spacing: 10) {
                    Button {
                        PlayerHaptics.light()
                        coordinator.closeToHome()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                            .background(Color.black.opacity(0.42), in: Circle())
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.7))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(optical.displayTitle.isEmpty ? (coordinator.currentURL?.lastPathComponent ?? "GlassMPV") : optical.displayTitle)
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        HStack(spacing: 5) {
                            if !optical.activeStreamLabel.isEmpty {
                                Text(PlayerOverlayLayoutPolicy.compactStreamVariantLabel(from: optical.activeStreamLabel))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                            }
                            if coordinator.activeVideoWidth > 0 {
                                Text(activeResolutionText)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                            }
                            if optical.hdrLabel != "SDR" {
                                Text(optical.hdrLabel)
                                    .foregroundStyle(optical.isHDRActive ? .yellow : .orange)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background((optical.isHDRActive ? Color.yellow : Color.orange).opacity(0.16), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                            }
                            if let speedBadge = NetworkSpeedFormatter.compactBadgeText(bytesPerSecond: optical.networkBytesPerSecond) {
                                Text(speedBadge)
                                    .monospacedDigit()
                                    .foregroundStyle(.cyan)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color.cyan.opacity(0.16), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                            }
                        }
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.86))
                        .lineLimit(1)
                    }

                    Spacer(minLength: 8)

                    PlayerSystemStatusPill()
                    toolbarActionButtons
                    if preferencesStore.showDeveloperHUD {
                        topRightMetricsBadge
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)

                Spacer()

                VStack(spacing: 8) {
                    if showQualityPicker {
                        hudPanelSurface(cornerRadius: 20) {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Label(
                                        optical.isDolbyVisionContent
                                            ? "杜比视界原片自动保留原厂映射"
                                            : "Metal + MetalFX 实时画质增强（\(optical.activeQualityPipelineLabel)）",
                                        systemImage: "wand.and.stars"
                                    )
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(optical.isDolbyVisionContent ? .yellow : .secondary)
                                    Spacer()
                                    Button {
                                        optical.notifyHUDTransitioning()
                                        withAnimation(.easeOut(duration: 0.16)) {
                                            showQualityPicker = false
                                        }
                                        scheduleHUDAutoHide()
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                }

                                QualityPresetStrip(
                                    coordinator: coordinator,
                                    optical: optical,
                                    compact: true
                                )
                            }
                            .padding(12)
                        }
                        .frame(maxWidth: 700)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }

                    if showFPSPicker {
                        hudPanelSurface(cornerRadius: 20) {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Label(
                                        coordinator.isLowPowerModeEnabled
                                            ? "源帧率 \(PlaybackHUDMetrics.formatSourceFPS(optical.sourceFPS)) fps · 低电量 60Hz 上限"
                                            : "源帧率 \(PlaybackHUDMetrics.formatSourceFPS(optical.sourceFPS)) fps · ProMotion 智能锁频",
                                        systemImage: coordinator.isLowPowerModeEnabled ? "battery.25" : "sparkles"
                                    )
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(coordinator.isLowPowerModeEnabled ? .yellow : .secondary)
                                    Spacer()
                                    Button {
                                        fpsAutoCloseTask?.cancel()
                                        optical.notifyHUDTransitioning()
                                        withAnimation(.easeOut(duration: 0.16)) {
                                            showFPSPicker = false
                                        }
                                        scheduleHUDAutoHide()
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                }

                                FrameRatePresetStrip(
                                    coordinator: coordinator,
                                    optical: optical,
                                    compact: true
                                ) {
                                    scheduleFPSPickerAutoClose()
                                }
                            }
                            .padding(12)
                        }
                        .frame(maxWidth: 700)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }

                    hudPanelSurface(cornerRadius: 22) {
                        VStack(spacing: 10) {
                            HStack(spacing: 10) {
                                Text(formatTime(displayTime))
                                    .font(.caption2.monospacedDigit().weight(.medium))
                                    .foregroundStyle(.white.opacity(0.92))
                                    .frame(width: 48, alignment: .leading)

                                CinemaScrubBar(
                                    currentTime: displayTime,
                                    bufferedTime: optical.bufferedDurationSeconds,
                                    duration: coordinator.activeDuration,
                                    onScrubChanged: { newVal in
                                        isScrubbing = true
                                        scrubTime = newVal
                                        hudAutoHideTask?.cancel()
                                    },
                                    onScrubEnded: { target in
                                        coordinator.seek(to: target)
                                        isScrubbing = false
                                        scheduleHUDAutoHide()
                                    }
                                )

                                Button {
                                    PlayerHaptics.selection()
                                    showRemainingTime.toggle()
                                    scheduleHUDAutoHide()
                                } label: {
                                    Text(trailingDurationText)
                                        .font(.caption2.monospacedDigit().weight(.medium))
                                        .foregroundStyle(.white.opacity(0.85))
                                        .frame(width: 54, alignment: .trailing)
                                }
                                .buttonStyle(.plain)
                            }

                            HStack(spacing: 10) {
                                let fpsSummary = OpticalFlowTargetFPS.activeCapsuleSummary(
                                    isOff: coordinator.interpolationMode == .off,
                                    requested: coordinator.opticalFlowTargetFPS,
                                    effective: optical.effectiveTargetFPS,
                                    sourceFPS: optical.sourceFPS,
                                    spatial2x: coordinator.vtSpatial2x
                                )
                                let isInterpActive = (coordinator.interpolationMode == .vtOpticalFlow)
                                Button {
                                    fpsAutoCloseTask?.cancel()
                                    optical.notifyHUDTransitioning()
                                    withAnimation(.easeOut(duration: 0.16)) {
                                        showQualityPicker = false
                                        showFPSPicker.toggle()
                                    }
                                    if showFPSPicker {
                                        hudAutoHideTask?.cancel()
                                    } else {
                                        scheduleHUDAutoHide()
                                    }
                                } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: coordinator.interpolationMode == .off ? "film" : "sparkles")
                                            .font(.caption2.weight(.bold))
                                        Text(fpsSummary.title)
                                            .font(.caption2.monospacedDigit().weight(.bold))
                                    }
                                    .foregroundStyle(isInterpActive ? .black : .white)
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 7)
                                    .background(
                                        Capsule().fill(isInterpActive ? Color.cyan : Color.white.opacity(0.14))
                                    )
                                }
                                .buttonStyle(.plain)

                                let isQualityActive = (coordinator.videoEnhancementPreset != .off)
                                Button {
                                    fpsAutoCloseTask?.cancel()
                                    optical.notifyHUDTransitioning()
                                    withAnimation(.easeOut(duration: 0.16)) {
                                        showFPSPicker = false
                                        showQualityPicker.toggle()
                                    }
                                    if showQualityPicker {
                                        hudAutoHideTask?.cancel()
                                    } else {
                                        scheduleHUDAutoHide()
                                    }
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: coordinator.videoEnhancementPreset.iconName)
                                            .font(.caption2.weight(.bold))
                                        Text(coordinator.videoEnhancementPreset.shortBadge)
                                            .font(.caption2.weight(.bold))
                                    }
                                    .foregroundStyle(isQualityActive ? .white : .white.opacity(0.9))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .background(
                                        Capsule().fill(isQualityActive ? Color.purple.opacity(0.90) : Color.white.opacity(0.14))
                                    )
                                }
                                .buttonStyle(.plain)

                                if coordinator.currentStreamVariants.count > 1 {
                                    Menu {
                                        ForEach(coordinator.orderedStreamVariantsForPicker) { variant in
                                            let isCurrent = coordinator.isCurrentStreamVariant(variant)
                                            let badReason = coordinator.unplayableVariantReasons[variant.id]
                                            let menuTitle = badReason.map { "\(variant.label)（\($0)）" } ?? variant.label
                                            Button {
                                                coordinator.switchStreamVariant(variant)
                                                scheduleHUDAutoHide()
                                            } label: {
                                                if isCurrent {
                                                    Label(menuTitle, systemImage: "checkmark")
                                                } else if badReason != nil {
                                                    Label(menuTitle, systemImage: "exclamationmark.triangle")
                                                } else {
                                                    Text(menuTitle)
                                                }
                                            }
                                        }
                                    } label: {
                                        HStack(spacing: 3) {
                                            Image(systemName: "4k.tv")
                                                .font(.caption2.weight(.bold))
                                            Text(PlayerOverlayLayoutPolicy.compactStreamVariantLabel(from: optical.activeStreamLabel))
                                                .font(.caption2.weight(.bold))
                                            Image(systemName: "chevron.up.chevron.down")
                                                .font(.system(size: 8, weight: .bold))
                                        }
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 7)
                                        .background(Capsule().fill(Color.white.opacity(0.14)))
                                    }
                                }

                                Spacer(minLength: 4)

                                Menu {
                                    ForEach([0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { rate in
                                        Button {
                                            PlayerHaptics.selection()
                                            coordinator.setSpeed(rate)
                                            scheduleHUDAutoHide()
                                        } label: {
                                            let label = rate == 1.0 ? "1.0× 正常" : String(format: "%.2g×", rate)
                                            if abs(coordinator.speed - rate) < 0.01 {
                                                Label(label, systemImage: "checkmark")
                                            } else {
                                                Text(label)
                                            }
                                        }
                                    }
                                } label: {
                                    let isFastOrSlow = abs(coordinator.speed - 1.0) >= 0.01
                                    Text(String(format: "%.2g×", coordinator.speed))
                                        .font(.caption2.monospacedDigit().weight(.bold))
                                        .foregroundStyle(isFastOrSlow ? .black : .white.opacity(0.92))
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 7)
                                        .background(
                                            Capsule().fill(isFastOrSlow ? Color.cyan : Color.white.opacity(0.14))
                                        )
                                }

                                if coordinator.activePlaylist.count > 1 {
                                    Button {
                                        hudAutoHideTask?.cancel()
                                        showPlaylistSheet = true
                                    } label: {
                                        HStack(spacing: 4) {
                                            Image(systemName: "list.bullet.rectangle")
                                                .font(.caption2.weight(.bold))
                                            Text("选集 (\((coordinator.activePlaylistIndex ?? 0) + 1)/\(coordinator.activePlaylist.count))")
                                                .font(.caption2.monospacedDigit().weight(.bold))
                                        }
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 7)
                                        .background(Capsule().fill(Color.white.opacity(0.14)))
                                    }
                                    .buttonStyle(.plain)
                                }

                                let isSubActive = subtitleManager.isEnabled && subtitleManager.selectedTrackID != nil
                                Button {
                                    hudAutoHideTask?.cancel()
                                    showFPSPicker = false
                                    showQualityPicker = false
                                    unifiedSettingsInitialTab = .subtitles
                                    showUnifiedSettingsSheet = true
                                } label: {
                                    Image(systemName: isSubActive ? "captions.bubble.fill" : "captions.bubble")
                                        .font(.callout.weight(.semibold))
                                        .foregroundStyle(isSubActive ? .black : .white)
                                        .frame(width: 34, height: 34)
                                        .background(Capsule().fill(isSubActive ? Color.cyan : Color.white.opacity(0.14)))
                                }
                                .buttonStyle(.plain)

                                Button {
                                    hudAutoHideTask?.cancel()
                                    showFPSPicker = false
                                    showQualityPicker = false
                                    unifiedSettingsInitialTab = .video
                                    showUnifiedSettingsSheet = true
                                } label: {
                                    Image(systemName: "gearshape.fill")
                                        .font(.callout.weight(.semibold))
                                        .foregroundStyle(.white)
                                        .frame(width: 34, height: 34)
                                        .background(Circle().fill(Color.white.opacity(0.16)))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                    }
                    .frame(maxWidth: 700)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 10)
            }

            // 左侧独立防误触锁屏键
            HStack {
                Button {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                        isScreenLocked = true
                        showHUD = false
                        showFPSPicker = false
                        showQualityPicker = false
                    }
                    hudAutoHideTask?.cancel()
                    triggerUnlockPill()
                } label: {
                    Image(systemName: "lock.fill")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(Color.black.opacity(0.55), in: Circle())
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.22), lineWidth: 0.8))
                }
                .buttonStyle(.plain)
                .padding(.leading, 18)
                Spacer()
            }

            // 正中 Infuse 风格盲按播控中心（弹层打开、加载预热中或报错时自动避让防重叠）
            if PlayerOverlayLayoutPolicy.shouldShowCenterTransportControls(
                showFPSPicker: showFPSPicker,
                showQualityPicker: showQualityPicker,
                isLoadingPipeline: optical.isLoadingPipeline,
                presentedFrameCount: optical.presentedFrameCount,
                hasError: optical.errorMessage != nil
            ) {
                let skipStep = preferencesStore.skipIntervalSeconds
                HStack(spacing: 24) {
                    if coordinator.activePlaylist.count > 1 {
                        Button {
                            coordinator.playPreviousEpisode()
                            scheduleHUDAutoHide()
                        } label: {
                            Image(systemName: "backward.end.fill")
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(coordinator.hasPreviousEpisode ? .white : .white.opacity(0.35))
                                .frame(width: 42, height: 42)
                                .background(Color.black.opacity(0.48), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!coordinator.hasPreviousEpisode)
                    }

                    Button {
                        PlayerHaptics.light()
                        coordinator.seekRelative(-Double(skipStep))
                        triggerSkipFeedback(delta: -skipStep)
                        scheduleHUDAutoHide()
                    } label: {
                        Image(systemName: "gobackward.\(skipStep)")
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 52, height: 52)
                            .background(Color.black.opacity(0.46), in: Circle())
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8))
                    }
                    .buttonStyle(.plain)

                    Button {
                        PlayerHaptics.light()
                        coordinator.togglePlayPause()
                        scheduleHUDAutoHide()
                    } label: {
                        Image(systemName: coordinator.activePaused ? "play.fill" : "pause.fill")
                            .font(.title.weight(.bold))
                            .foregroundStyle(.white)
                            .frame(width: 66, height: 66)
                            .background(
                                Circle()
                                    .fill(Color.black.opacity(0.48))
                                    .overlay(Circle().fill(Color.white.opacity(0.14)))
                            )
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.32), lineWidth: 1.0))
                            .shadow(color: .black.opacity(0.38), radius: 10, y: 3)
                    }
                    .buttonStyle(.plain)

                    Button {
                        PlayerHaptics.light()
                        coordinator.seekRelative(Double(skipStep))
                        triggerSkipFeedback(delta: skipStep)
                        scheduleHUDAutoHide()
                    } label: {
                        Image(systemName: "goforward.\(skipStep)")
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 52, height: 52)
                            .background(Color.black.opacity(0.46), in: Circle())
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8))
                    }
                    .buttonStyle(.plain)

                    if coordinator.activePlaylist.count > 1 {
                        Button {
                            coordinator.playNextEpisode()
                            scheduleHUDAutoHide()
                        } label: {
                            Image(systemName: "forward.end.fill")
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(coordinator.hasNextEpisode ? .white : .white.opacity(0.35))
                                .frame(width: 42, height: 42)
                                .background(Color.black.opacity(0.48), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!coordinator.hasNextEpisode)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var skipIntroOverlayCard: some View {
        let introSec = coordinator.currentFolderIntroSeconds
        if introSec >= 15,
           !dismissedSkipIntro,
           coordinator.activeCurrentTime >= 1.5,
           coordinator.activeCurrentTime < Double(introSec) - 2.0,
           (coordinator.activeDuration <= 0 || Double(introSec) < coordinator.activeDuration - 10.0),
           (coordinator.activePlaylist.count > 1 || coordinator.activeMediaRequest?.cloudItem != nil) {
            VStack {
                Spacer()
                HStack {
                    Spacer()
                    HStack(spacing: 8) {
                        Button {
                            coordinator.skipIntro()
                            dismissedSkipIntro = true
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "forward.end.fill")
                                    .font(.caption.weight(.bold))
                                Text("跳过片头 · \(WatchHistoryEntry.formatClock(Double(introSec)))")
                                    .font(.caption.monospacedDigit().weight(.bold))
                            }
                            .foregroundStyle(.black)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .background(Capsule().fill(Color.white.opacity(0.94)))
                        }
                        .buttonStyle(.plain)

                        Button {
                            dismissedSkipIntro = true
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white.opacity(0.85))
                                .frame(width: 28, height: 28)
                                .background(Color.black.opacity(0.58), in: Circle())
                        }
                        .buttonStyle(.plain)
                    }
                    .shadow(color: .black.opacity(0.4), radius: 8, y: 2)
                    .padding(.trailing, 20)
                    .padding(.bottom, showHUD ? 132 : 26)
                }
            }
            .transition(.move(edge: .trailing).combined(with: .opacity))
        }
    }

    @ViewBuilder
    private var upNextEpisodeOverlayCard: some View {
        let duration = coordinator.activeDuration
        let remaining = max(0, duration - coordinator.activeCurrentTime)
        if let nextItem = coordinator.nextEpisodeItem,
           !coordinator.isLooping,
           preferencesStore.autoShowUpNextCard,
           !dismissedUpNext,
           duration > 30,
           remaining <= 15.0,
           remaining > 0.5 {
            VStack {
                Spacer()
                HStack {
                    Spacer()
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("即将播放下一集 · \(Int(ceil(remaining)))s")
                                .font(.caption2.monospacedDigit().weight(.bold))
                                .foregroundStyle(.cyan)
                            Text(nextItem.name)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: 190, alignment: .leading)

                        Button {
                            coordinator.playNextEpisode()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "play.fill")
                                    .font(.caption2.weight(.bold))
                                Text("立即播放")
                                    .font(.caption.weight(.bold))
                            }
                            .foregroundStyle(.black)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Capsule().fill(Color.cyan))
                        }
                        .buttonStyle(.plain)

                        Button {
                            dismissedUpNext = true
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white.opacity(0.8))
                                .frame(width: 26, height: 26)
                                .background(Color.white.opacity(0.14), in: Circle())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                    .background(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(Color.black.opacity(0.82))
                            .overlay(
                                RoundedRectangle(cornerRadius: 18, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.20), lineWidth: 0.8)
                            )
                    )
                    .shadow(color: .black.opacity(0.45), radius: 10, y: 3)
                    .padding(.trailing, 20)
                    .padding(.bottom, showHUD ? 132 : 26)
                }
            }
            .transition(.move(edge: .trailing).combined(with: .opacity))
        }
    }

    private var trailingDurationText: String {
        if showRemainingTime && coordinator.activeDuration > 0 {
            let rem = max(0, coordinator.activeDuration - displayTime)
            return "-\(formatTime(rem))"
        }
        return formatTime(coordinator.activeDuration)
    }

    private var toolbarActionButtons: some View {
        HStack(spacing: 8) {
            if coordinator.isPictureInPictureSupported {
                Button {
                    coordinator.togglePictureInPicture()
                    scheduleHUDAutoHide()
                } label: {
                    Image(systemName: coordinator.isPictureInPictureActive ? "pip.exit" : "pip.enter")
                        .font(.body.weight(.semibold))
                        .frame(width: 34, height: 34)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .contentShape(Circle())
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel("后台画中画小窗")
            }
            Button {
                OrientationController.shared.toggleVideoOrientation()
                scheduleHUDAutoHide()
            } label: {
                Image(systemName: "rotate.right")
                    .font(.body.weight(.semibold))
                    .frame(width: 34, height: 34)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .contentShape(Circle())
            .glassEffect(.regular.interactive(), in: .circle)
        }
    }

    private var topRightMetricsBadge: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) {
                showStatsHUD.toggle()
            }
            scheduleHUDAutoHide()
        } label: {
            VStack(alignment: .trailing, spacing: 2) {
                HStack(spacing: 4) {
                    Text(activeResolutionText)
                    if optical.hdrLabel != "SDR" {
                        Text(optical.hdrLabel)
                            .foregroundStyle(optical.isHDRActive ? .yellow : .orange)
                    }
                }
                .font(.caption2.monospacedDigit().weight(.semibold))

                Text("\(coordinator.hudMetrics.interpolationBadge) · \(activeFPSText)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
        .buttonStyle(.plain)
        .glassEffect(
            showStatsHUD ? .regular.tint(.cyan).interactive() : .regular.interactive(),
            in: .capsule
        )
        .contextMenu {
            Button {
                hudAutoHideTask?.cancel()
                showDiagnosticSheet = true
            } label: {
                Label("打开运行日志中心", systemImage: "waveform.path.ecg")
            }

            Button {
                coordinator.setAspectFill(!coordinator.isAspectFill)
                scheduleHUDAutoHide()
            } label: {
                Label(
                    coordinator.isAspectFill ? "恢复原始比例" : "画面铺满全屏",
                    systemImage: coordinator.isAspectFill ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
                )
            }

            Button(role: .destructive) {
                preferencesStore.showDeveloperHUD = false
            } label: {
                Label("隐藏顶部技术角标", systemImage: "eye.slash")
            }
        }
    }

    private func compactStatsHUD(metrics: PlaybackHUDMetrics) -> some View {
        let engineColor: Color = {
            switch metrics.engineBadge {
            case "GPU": return .cyan
            case "PASS": return .green
            default: return .blue
            }
        }()
        let isNativeRes = metrics.resolutionModeBadge.contains("原画")
        let isUpscaled = metrics.resolutionModeBadge.contains("MetalFX")
            || metrics.resolutionModeBadge.contains("VTSR")
            || metrics.resolutionModeBadge.contains("ANE 2×")
            || metrics.resolutionModeBadge.contains("Bicubic")
        let modeBadgeColor: Color = isUpscaled ? .cyan : (isNativeRes ? .green : .orange)

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(metrics.engineBadge)
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(engineColor)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(
                        engineColor.opacity(0.18),
                        in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                    )

                Text(metrics.videoStreamSummary)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced).monospacedDigit())
                    .foregroundStyle(metrics.isHDRActive ? .yellow : .white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)

                HStack(spacing: 4) {
                    Circle()
                        .fill(thermalColor(metrics.thermalLevel))
                        .frame(width: 6, height: 6)
                    Text(metrics.thermalLevel.rawValue)
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(thermalColor(metrics.thermalLevel))
                }
            }

            HStack(spacing: 6) {
                Text("FPS \(metrics.fpsSummary)")
                    .font(.system(size: 11, weight: .medium, design: .monospaced).monospacedDigit())
                    .foregroundStyle(metrics.isStalled ? .yellow : .white.opacity(0.95))
                    .lineLimit(1)

                Text("· 丢帧 \(metrics.droppedFrames)")
                    .font(.system(size: 11, weight: .medium, design: .monospaced).monospacedDigit())
                    .foregroundStyle(metrics.droppedFrames > 0 ? .orange : .white.opacity(0.75))
                    .lineLimit(1)
            }

            HStack(spacing: 5) {
                if !metrics.resolutionModeBadge.isEmpty {
                    Text(metrics.resolutionModeBadge)
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(modeBadgeColor)
                        .padding(.horizontal, 4.5)
                        .padding(.vertical, 1)
                        .background(
                            modeBadgeColor.opacity(0.18),
                            in: RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                        )
                }

                Text(metrics.pipelineSummary)
                    .font(.system(size: 10, weight: .regular, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.82))
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
            }

            if !metrics.resolutionChainSummary.isEmpty {
                Text(metrics.resolutionChainSummary)
                    .font(.system(size: 10, weight: .semibold, design: .monospaced).monospacedDigit())
                    .foregroundStyle(modeBadgeColor.opacity(0.95))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !metrics.performanceSummary.isEmpty {
                Text(metrics.performanceSummary)
                    .font(.system(size: 10, weight: .medium, design: .monospaced).monospacedDigit())
                    .foregroundStyle(.cyan.opacity(0.90))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }

            if optical.videoEnhancementPreset != .off {
                Text("画质 \(optical.videoEnhancementPreset.rawValue) (\(optical.videoEnhancementStrength.rawValue))")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(.purple.opacity(0.95))
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: 440, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.black.opacity(0.64))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.15), lineWidth: 0.8)
                )
        )
    }

    private func thermalColor(_ level: ThermalLevel) -> Color {
        switch level {
        case .nominal: return .green
        case .fair: return .yellow
        case .serious: return .orange
        case .critical: return .red
        }
    }

    private func loadingStatusPill(_ state: String) -> some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text(state)
                .font(.caption.monospacedDigit().weight(.medium))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: .capsule)
    }

    private func playbackErrorBanner(_ message: String) -> some View {
        let alternateVariant = coordinator.orderedStreamVariantsForPicker.first { !coordinator.isCurrentStreamVariant($0) }
        let hasCloudRefresh = coordinator.activeMediaRequest?.cloudItem != nil

        return VStack(spacing: 12) {
            Label("播放遇到异常", systemImage: "exclamationmark.triangle.fill")
                .font(.headline)
                .foregroundStyle(.yellow)
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            if alternateVariant != nil || hasCloudRefresh {
                HStack(spacing: 10) {
                    if let alt = alternateVariant {
                        Button {
                            coordinator.switchStreamVariant(alt)
                        } label: {
                            Text("切换 \(alt.label)")
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 9)
                        }
                        .buttonStyle(.plain)
                        .glassEffect(.regular.tint(.cyan).interactive(), in: .capsule)
                    }

                    if hasCloudRefresh {
                        Button {
                            coordinator.reResolveCurrentCloudStream(preferTranscode: false)
                        } label: {
                            Text("刷新直链重试")
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 9)
                        }
                        .buttonStyle(.plain)
                        .glassEffect(.regular.interactive(), in: .capsule)
                    }
                }
            }

            HStack(spacing: 10) {
                if coordinator.interpolationMode != .off {
                    Button {
                        coordinator.retryWithoutInterpolation()
                    } label: {
                        Text("原帧率直通重试")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(
                        alternateVariant == nil
                            ? .regular.tint(.cyan).interactive()
                            : .regular.interactive(),
                        in: .capsule
                    )
                }

                Button {
                    showDiagnosticSheet = true
                } label: {
                    Text("运行日志")
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .capsule)

                Button {
                    coordinator.closeToHome()
                } label: {
                    Text("返回")
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .capsule)
            }
        }
        .padding(20)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
        .padding()
    }

    private var displayTime: Double {
        isScrubbing ? scrubTime : coordinator.activeCurrentTime
    }

    private var activeResolutionText: String {
        let m = coordinator.hudMetrics
        if m.width > 0 && m.height > 0 {
            return "\(m.width)×\(m.height)"
        }
        if coordinator.interpolationMode == .off {
            return "原帧率"
        }
        return optical.enableSpatial2xUpscale ? "ANE 2×超分" : "ANE 光流"
    }

    private var activeFPSText: String {
        let m = coordinator.hudMetrics
        let fps = m.outputFPS > 0 ? m.outputFPS : m.sourceFPS
        return fps > 0 ? "\(PlaybackHUDMetrics.formatOutputFPS(fps)) fps" : "-- fps"
    }

    private func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00" }
        let total = Int(seconds)
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }
}
