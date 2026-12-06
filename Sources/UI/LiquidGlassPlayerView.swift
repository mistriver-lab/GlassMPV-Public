import Combine
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers


struct LiquidGlassPlayerView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var coordinator: PlayerCoordinator
    private let optical: OpticalFlowPlayerController
    @ObservedObject private var mediaSourceStore: MediaSourceStore
    private let subtitleManager: SubtitleManager
    @ObservedObject private var watchHistoryStore: WatchHistoryStore
    @ObservedObject private var preferencesStore: UserPreferencesStore

    @State private var showHUD: Bool = true
    @State private var showStatsHUD: Bool = false
    @State private var activeDrawer: PlayerDrawer?
    @State private var lightweightHUD: Bool = false
    @State private var isPausedMirror: Bool = true
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var showURLPrompt: Bool = false
    @State private var streamURLInput: String = ""
    @State private var showEnhancementSheet: Bool = false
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
        self.optical = coordinator.opticalFlowController
        self._mediaSourceStore = ObservedObject(wrappedValue: coordinator.mediaSourceStore)
        self.subtitleManager = coordinator.subtitleManager
        self._watchHistoryStore = ObservedObject(wrappedValue: coordinator.watchHistoryStore)
        self._preferencesStore = ObservedObject(wrappedValue: coordinator.preferencesStore)
    }

    private var rootStack: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if coordinator.currentURL != nil {
                OpticalFlowVideoSurface(controller: optical)
                    .ignoresSafeArea()

                PlayerGestureOverlay(
                    isLocked: isScreenLocked,
                    isGesturesEnabled: preferencesStore.gesturesEnabled,
                    isDrawerOpen: activeDrawer != nil,
                    skipIntervalSeconds: preferencesStore.skipIntervalSeconds,
                    isAspectFill: coordinator.isAspectFill,
                    currentTimeProvider: { coordinator.activeCurrentTime },
                    durationProvider: { coordinator.activeDuration },
                    onSingleTap: {
                        if isScreenLocked {
                            triggerUnlockPill()
                            return
                        }
                        if activeDrawer != nil {
                            optical.notifyHUDTransitioning()
                            withAnimation(PlayerMotion.resolved(PlayerMotion.drawer, reduceMotion: reduceMotion)) {
                                activeDrawer = nil
                            }
                            fpsAutoCloseTask?.cancel()
                            scheduleHUDAutoHide()
                            return
                        }
                        optical.notifyHUDTransitioning()
                        withAnimation(PlayerMotion.resolved(PlayerMotion.hud, reduceMotion: reduceMotion)) {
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
                        withAnimation(PlayerMotion.resolved(PlayerMotion.hud, reduceMotion: reduceMotion)) {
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
                        withAnimation(PlayerMotion.resolved(PlayerMotion.feedback, reduceMotion: reduceMotion)) {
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
                        withAnimation(PlayerMotion.resolved(PlayerMotion.feedback, reduceMotion: reduceMotion)) {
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
                                .foregroundStyle(.white)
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
                if !coordinator.isPictureInPictureActive {
                    PlayerSubtitleLayer(
                        subtitleManager: subtitleManager,
                        optical: optical,
                        bottomInset: (showHUD && !isScreenLocked) ? (hasOpenBottomDrawer ? 196.0 : 108.0) : 0.0
                    )
                }

                PlayerGestureFeedbackOverlay(
                    feedback: gestureFeedback,
                    isHoldFastForwarding: coordinator.isHoldFastForwarding,
                    holdSpeedRate: coordinator.activeHoldFastForwardRate,
                    isLightweightGlass: usesLightweightHighFPSHUD
                )

                if showStatsHUD {
                    VStack {
                        HStack {
                            PlayerStatsHUDLayer(
                                optical: optical,
                                coordinator: coordinator,
                                lightweightBackground: usesLightweightHighFPSHUD
                            )
                            Spacer()
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, showHUD ? 60 : 14)
                    .allowsHitTesting(false)
                    .animation(PlayerMotion.resolved(PlayerMotion.hud, reduceMotion: reduceMotion), value: showHUD)
                    .transition(.opacity)
                }

                if isScreenLocked {
                    if showUnlockPill {
                        HStack {
                            Button {
                                withAnimation(PlayerMotion.resolved(PlayerMotion.hud, reduceMotion: reduceMotion)) {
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
                                .background(Capsule().fill(Color.white))
                                .overlay(Capsule().strokeBorder(Color.white.opacity(0.24), lineWidth: 0.8))
                            }
                            .buttonStyle(PlayerChipButtonStyle())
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

                    if !showHUD && coordinator.activePaused && !coordinator.isPictureInPictureActive && !coordinator.isLoadingPipeline && coordinator.errorMessage == nil {
                        Button {
                            PlayerHaptics.light()
                            coordinator.togglePlayPause()
                        } label: {
                            Image(systemName: "play.fill")
                                .font(.system(size: 30, weight: .semibold))
                                .foregroundStyle(.white)
                                .offset(x: 2)
                                .frame(width: 72, height: 72)
                                .contentShape(Circle())
                        }
                        .buttonStyle(PlayerChipButtonStyle())
                        .playerGlass(lightweight: usesLightweightHighFPSHUD, in: Circle(), fillOpacity: 0.52)
                        .transition(.opacity)
                        .accessibilityLabel("继续播放")
                    }

                    PlayerEpisodeOverlayCards(
                        optical: optical,
                        coordinator: coordinator,
                        preferencesStore: preferencesStore,
                        dismissedSkipIntro: $dismissedSkipIntro,
                        dismissedUpNext: $dismissedUpNext,
                        showHUD: showHUD,
                        hasOpenBottomDrawer: hasOpenBottomDrawer
                    )
                }
            }

            PlayerStatusOverlayLayer(
                coordinator: coordinator,
                optical: optical,
                showHUD: showHUD,
                showStatsHUD: showStatsHUD
            )
        }
    }

    private var lifecycleBase: some View {
        rootStack
        .onAppear {
            showStatsHUD = preferencesStore.showDeveloperHUD
            updateLightweightHUD(
                isInterp: optical.isInterpolationEnabled,
                isPaused: optical.isPaused,
                targetFPS: optical.effectiveTargetFPS,
                preset: coordinator.videoEnhancementPreset
            )
            coordinator.ensurePictureInPictureAttachedIfPossible()
            if coordinator.interpolationEnginePreference == .gpu4KNative {
                coordinator.setInterpolationEnginePreference(.aneNeural)
            }
        }
        .onChange(of: preferencesStore.showDeveloperHUD) { _, val in
            if showStatsHUD != val { showStatsHUD = val }
        }
        .onChange(of: showStatsHUD) { _, val in
            if preferencesStore.showDeveloperHUD != val {
                preferencesStore.showDeveloperHUD = val
            }
        }
        .onChange(of: coordinator.videoEnhancementPreset) { _, preset in
            updateLightweightHUD(
                isInterp: optical.isInterpolationEnabled,
                isPaused: isPausedMirror,
                targetFPS: optical.effectiveTargetFPS,
                preset: preset
            )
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
                activeDrawer = nil
                gestureFeedback = .none
                showHUD = true
                scheduleHUDAutoHide()
                coordinator.ensurePictureInPictureAttachedIfPossible()
            } else {
                isScreenLocked = false
                showUnlockPill = false
                dismissedSkipIntro = false
                dismissedUpNext = false
                activeDrawer = nil
                gestureFeedback = .none
                hudAutoHideTask?.cancel()
            }
            coordinator.refreshPictureInPicturePolicy()
        }
    }

    private var lifecycleObservers: some View {
        lifecycleBase
        .onReceive(optical.$isPaused.removeDuplicates()) { (paused: Bool) in
            isPausedMirror = paused
            if paused {
                hudAutoHideTask?.cancel()
                if !isScreenLocked {
                    withAnimation(PlayerMotion.resolved(PlayerMotion.hud, reduceMotion: reduceMotion)) {
                        showHUD = true
                    }
                }
            } else if showHUD {
                scheduleHUDAutoHide()
            }
            coordinator.refreshPictureInPicturePolicy()
        }
        .onReceive(optical.$isInterpolationEnabled.removeDuplicates()) { (isInterp: Bool) in
            updateLightweightHUD(
                isInterp: isInterp,
                isPaused: isPausedMirror,
                targetFPS: optical.effectiveTargetFPS,
                preset: coordinator.videoEnhancementPreset
            )
        }
        .onReceive(optical.$effectiveTargetFPS.removeDuplicates()) { (targetFPS: OpticalFlowTargetFPS) in
            updateLightweightHUD(
                isInterp: optical.isInterpolationEnabled,
                isPaused: isPausedMirror,
                targetFPS: targetFPS,
                preset: coordinator.videoEnhancementPreset
            )
        }
    }

    private var generalObservers: some View {
        lifecycleObservers
            .onChange(of: anySheetPresented) { _, presented in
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
    }

    var body: some View {
        generalObservers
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
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showChangelogSheet) {
            ReleaseNotesSheet()
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showDiagnosticSheet) {
            DiagnosticLogSheet(coordinator: coordinator)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showAddMediaSourceSheet) {
            AddMediaSourceSheet(store: mediaSourceStore)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showPlaylistSheet) {
            EpisodePlaylistSheet(coordinator: coordinator)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showHistorySheet) {
            WatchHistorySheet(coordinator: coordinator)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showUnifiedSettingsSheet) {
            PlayerUnifiedSettingsSheet(
                coordinator: coordinator,
                initialTab: unifiedSettingsInitialTab
            ) {
                showDiagnosticSheet = true
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
    }

    private var anySheetPresented: Bool {
        showEnhancementSheet
            || showPlaylistSheet
            || showUnifiedSettingsSheet
            || showDiagnosticSheet
            || showHistorySheet
            || showChangelogSheet
            || showAddMediaSourceSheet
    }

    private func updateLightweightHUD(
        isInterp: Bool,
        isPaused: Bool,
        targetFPS: OpticalFlowTargetFPS,
        preset: VideoEnhancementPreset
    ) {
        let next = isInterp && !isPaused && (targetFPS == .fps120 || preset != .off)
        if lightweightHUD != next {
            lightweightHUD = next
        }
    }

    private func scheduleHUDAutoHide() {
        hudAutoHideTask?.cancel()
        guard coordinator.currentURL != nil,
              !isScreenLocked,
              !coordinator.activePaused,
              !isScrubbing,
              activeDrawer == nil,
              !anySheetPresented else {
            return
        }
        hudAutoHideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(4.5))
            guard !Task.isCancelled,
                  coordinator.currentURL != nil,
                  !isScreenLocked,
                  !coordinator.activePaused,
                  !isScrubbing,
                  activeDrawer == nil,
                  !anySheetPresented else {
                return
            }
            optical.notifyHUDTransitioning()
            withAnimation(PlayerMotion.resolved(PlayerMotion.hud, reduceMotion: reduceMotion)) {
                showHUD = false
            }
        }
    }

    private func triggerUnlockPill() {
        unlockPillTask?.cancel()
        withAnimation(PlayerMotion.resolved(PlayerMotion.hud, reduceMotion: reduceMotion)) {
            showUnlockPill = true
        }
        unlockPillTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            withAnimation(PlayerMotion.resolved(PlayerMotion.hud, reduceMotion: reduceMotion)) {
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
        withAnimation(PlayerMotion.resolved(PlayerMotion.feedback, reduceMotion: reduceMotion)) {
            gestureFeedback = .skip(seconds: skipAccumulatedSeconds, isRight: isRight)
        }
        scheduleGestureFeedbackClear(delay: 0.75)
    }

    private func scheduleGestureFeedbackClear(delay: Double = 0.6) {
        gestureFeedbackTask?.cancel()
        gestureFeedbackTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            withAnimation(PlayerMotion.resolved(PlayerMotion.hud, reduceMotion: reduceMotion)) {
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
            withAnimation(PlayerMotion.resolved(PlayerMotion.drawer, reduceMotion: reduceMotion)) {
                if activeDrawer == .frameRate {
                    activeDrawer = nil
                }
            }
            scheduleHUDAutoHide()
        }
    }

    // MARK: - Minimalist Floating Player HUD

    private var usesLightweightHighFPSHUD: Bool {
        lightweightHUD
    }

    private var hasOpenBottomDrawer: Bool {
        activeDrawer == .frameRate || activeDrawer == .speed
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
                    .buttonStyle(PlayerChipButtonStyle())

                    PlayerTopInfoBar(optical: optical, coordinator: coordinator)
                        .layoutPriority(1)

                    Spacer(minLength: 8)

                    PlayerSystemStatusPill()
                    toolbarActionButtons
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)

                Spacer()

                VStack(spacing: 8) {
                    if activeDrawer == .frameRate || activeDrawer == .speed {
                        hudPanelSurface(cornerRadius: 20) {
                            if activeDrawer == .speed {
                                PlayerSpeedStripBar(coordinator: coordinator) {
                                    optical.notifyHUDTransitioning()
                                    withAnimation(PlayerMotion.resolved(PlayerMotion.drawer, reduceMotion: reduceMotion)) {
                                        activeDrawer = nil
                                    }
                                    scheduleHUDAutoHide()
                                }
                            } else {
                                PlayerFrameRateDrawerContent(
                                    optical: optical,
                                    coordinator: coordinator,
                                    onClose: {
                                        fpsAutoCloseTask?.cancel()
                                        optical.notifyHUDTransitioning()
                                        withAnimation(PlayerMotion.resolved(PlayerMotion.drawer, reduceMotion: reduceMotion)) {
                                            activeDrawer = nil
                                        }
                                        scheduleHUDAutoHide()
                                    },
                                    onSelectPreset: {
                                        scheduleFPSPickerAutoClose()
                                    }
                                )
                            }
                        }
                        .frame(maxWidth: 700)
                        .id(activeDrawer)
                        .transition(PlayerMotion.drawerTransition)
                    }

                    hudPanelSurface(cornerRadius: 22) {
                        VStack(spacing: 10) {
                            PlayerTimelineRow(
                                optical: optical,
                                coordinator: coordinator,
                                isScrubbing: $isScrubbing,
                                scrubTime: $scrubTime,
                                showRemainingTime: $showRemainingTime,
                                onScrubBegin: {
                                    hudAutoHideTask?.cancel()
                                },
                                onInteraction: {
                                    scheduleHUDAutoHide()
                                }
                            )

                            bottomActionControlRow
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
                    coordinator.endHoldFastForward()
                    withAnimation(PlayerMotion.resolved(PlayerMotion.hud, reduceMotion: reduceMotion)) {
                        isScreenLocked = true
                        showHUD = false
                        activeDrawer = nil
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
                .buttonStyle(PlayerChipButtonStyle())
                .padding(.leading, 18)
                Spacer()
            }

            PlayerCenterTransportControls(
                optical: optical,
                preferencesStore: preferencesStore,
                coordinator: coordinator,
                activeDrawer: activeDrawer,
                lightweightHUD: usesLightweightHighFPSHUD,
                onTriggerSkipFeedback: { delta in
                    triggerSkipFeedback(delta: delta)
                },
                onInteraction: {
                    scheduleHUDAutoHide()
                }
            )

            if activeDrawer == .quickSettings || activeDrawer == .quality {
                GeometryReader { geo in
                    VStack {
                        Spacer(minLength: 0)
                        HStack {
                            Spacer(minLength: 0)
                            Group {
                                if activeDrawer == .quickSettings {
                                    PlayerRightQuickSettingsDrawer(
                                        coordinator: coordinator,
                                        preferencesStore: preferencesStore,
                                        showStatsHUD: $showStatsHUD,
                                        lightweightHUD: usesLightweightHighFPSHUD,
                                        onLockScreen: {
                                            coordinator.endHoldFastForward()
                                            withAnimation(PlayerMotion.resolved(PlayerMotion.hud, reduceMotion: reduceMotion)) {
                                                isScreenLocked = true; showHUD = false; activeDrawer = nil
                                            }
                                            hudAutoHideTask?.cancel(); triggerUnlockPill()
                                        },
                                        onOpenDiagnostics: {
                                            hudAutoHideTask?.cancel()
                                            withAnimation(PlayerMotion.resolved(PlayerMotion.drawer, reduceMotion: reduceMotion)) {
                                                activeDrawer = nil
                                            }
                                            showDiagnosticSheet = true
                                        },
                                        onOpenMoreSettings: {
                                            hudAutoHideTask?.cancel()
                                            withAnimation(PlayerMotion.resolved(PlayerMotion.drawer, reduceMotion: reduceMotion)) {
                                                activeDrawer = nil
                                            }
                                            unifiedSettingsInitialTab = .video
                                            showUnifiedSettingsSheet = true
                                        },
                                        onClose: {
                                            optical.notifyHUDTransitioning()
                                            withAnimation(PlayerMotion.resolved(PlayerMotion.drawer, reduceMotion: reduceMotion)) {
                                                activeDrawer = nil
                                            }
                                            scheduleHUDAutoHide()
                                        }
                                    )
                                } else {
                                    PlayerRightQualityAudioDrawer(
                                        coordinator: coordinator,
                                        optical: optical,
                                        lightweightHUD: usesLightweightHighFPSHUD
                                    ) {
                                        optical.notifyHUDTransitioning()
                                        withAnimation(PlayerMotion.resolved(PlayerMotion.drawer, reduceMotion: reduceMotion)) {
                                            activeDrawer = nil
                                        }
                                        scheduleHUDAutoHide()
                                    }
                                }
                            }
                            .frame(
                                maxWidth: min(336, max(250, geo.size.width - 28)),
                                maxHeight: max(220, geo.size.height - 156)
                            )
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.top, 64)
                    .padding(.bottom, 86)
                    .padding(.trailing, 14)
                }
                .transition(.opacity.combined(with: .move(edge: .trailing)))
            }
        }
    }

    private var bottomActionControlRow: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                bottomLeftPrimaryControls
                Spacer(minLength: 4)
                bottomRightUtilityControls
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    bottomLeftPrimaryControls
                    bottomRightUtilityControls
                }
                .padding(.horizontal, 1)
            }
        }
    }

    @ViewBuilder
    private var bottomLeftPrimaryControls: some View {
        PlayerFPSChipButton(optical: optical, coordinator: coordinator) {
            fpsAutoCloseTask?.cancel()
            optical.notifyHUDTransitioning()
            withAnimation(PlayerMotion.resolved(PlayerMotion.drawer, reduceMotion: reduceMotion)) {
                activeDrawer = PlayerDrawer.toggled(current: activeDrawer, target: .frameRate)
            }
            if activeDrawer != nil {
                hudAutoHideTask?.cancel()
            } else {
                scheduleHUDAutoHide()
            }
        }

        let isQualityActive = (coordinator.videoEnhancementPreset != .off)
        Button {
            fpsAutoCloseTask?.cancel()
            optical.notifyHUDTransitioning()
            withAnimation(PlayerMotion.resolved(PlayerMotion.drawer, reduceMotion: reduceMotion)) {
                activeDrawer = PlayerDrawer.toggled(current: activeDrawer, target: .quality)
            }
            if activeDrawer != nil {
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
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(isQualityActive ? .black : .white.opacity(0.92))
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(
                Capsule().fill(isQualityActive ? Color.white : Color.white.opacity(0.14))
            )
        }
        .buttonStyle(PlayerChipButtonStyle())

        PlayerStreamVariantMenu(optical: optical, coordinator: coordinator) {
            scheduleHUDAutoHide()
        }
        .simultaneousGesture(TapGesture().onEnded { hudAutoHideTask?.cancel() })
    }

    @ViewBuilder
    private var bottomRightUtilityControls: some View {
        let isSpeedModified = abs(coordinator.speed - 1.0) >= 0.01
        let isSpeedOpen = (activeDrawer == .speed)
        Button {
            fpsAutoCloseTask?.cancel()
            optical.notifyHUDTransitioning()
            withAnimation(PlayerMotion.resolved(PlayerMotion.drawer, reduceMotion: reduceMotion)) {
                activeDrawer = PlayerDrawer.toggled(current: activeDrawer, target: .speed)
            }
            if activeDrawer != nil {
                hudAutoHideTask?.cancel()
            } else {
                scheduleHUDAutoHide()
            }
        } label: {
            Text(String(format: "%.2g×", coordinator.speed))
                .font(.caption2.monospacedDigit().weight(.bold))
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle((isSpeedModified || isSpeedOpen) ? .black : .white.opacity(0.92))
                .padding(.horizontal, 10)
                .frame(height: 32)
                .background(
                    Capsule().fill((isSpeedModified || isSpeedOpen) ? Color.white : Color.white.opacity(0.14))
                )
        }
        .buttonStyle(PlayerChipButtonStyle())

        if coordinator.activePlaylist.count > 1 {
            Button {
                hudAutoHideTask?.cancel()
                activeDrawer = nil
                showPlaylistSheet = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "list.bullet.rectangle")
                        .font(.caption2.weight(.bold))
                    Text("选集 (\((coordinator.activePlaylistIndex ?? 0) + 1)/\(coordinator.activePlaylist.count))")
                        .font(.caption2.monospacedDigit().weight(.bold))
                }
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .frame(height: 32)
                .background(Capsule().fill(Color.white.opacity(0.14)))
            }
            .buttonStyle(PlayerChipButtonStyle())
        }

        PlayerAudioTrackMenu(
            optical: optical,
            onSelectTrack: { trackID in
                coordinator.selectAudioTrack(at: trackID)
                scheduleHUDAutoHide()
            },
            onOpenAudioSettings: {
                hudAutoHideTask?.cancel()
                activeDrawer = nil
                unifiedSettingsInitialTab = .audio
                showUnifiedSettingsSheet = true
            }
        )
        .simultaneousGesture(TapGesture().onEnded { hudAutoHideTask?.cancel() })

        PlayerSubtitleChipButton(subtitleManager: subtitleManager) {
            hudAutoHideTask?.cancel()
            activeDrawer = nil
            unifiedSettingsInitialTab = .subtitles
            showUnifiedSettingsSheet = true
        }
    }

    private var toolbarActionButtons: some View {
        GlassEffectContainer(spacing: 8) {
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
                    .playerGlass(lightweight: usesLightweightHighFPSHUD, in: Circle(), fillOpacity: 0.48)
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
                .playerGlass(lightweight: usesLightweightHighFPSHUD, in: Circle(), fillOpacity: 0.48)
                .accessibilityLabel("切换横竖屏")

                let isSettingsOpen = (activeDrawer == .quickSettings)
                Button {
                    fpsAutoCloseTask?.cancel()
                    optical.notifyHUDTransitioning()
                    withAnimation(PlayerMotion.resolved(PlayerMotion.drawer, reduceMotion: reduceMotion)) {
                        activeDrawer = PlayerDrawer.toggled(current: activeDrawer, target: .quickSettings)
                    }
                    if activeDrawer != nil {
                        hudAutoHideTask?.cancel()
                    } else {
                        scheduleHUDAutoHide()
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.body.weight(.semibold))
                        .foregroundStyle((isSettingsOpen || showStatsHUD) ? Color.white : Color.white.opacity(0.92))
                        .frame(width: 34, height: 34)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .contentShape(Circle())
                .playerGlass(
                    lightweight: usesLightweightHighFPSHUD,
                    in: Circle(),
                    fillOpacity: (isSettingsOpen || showStatsHUD) ? 0.65 : 0.48
                )
                .accessibilityLabel("播放设置与工具")
            }
        }
    }
}
