import SwiftUI

/// 顶栏片名与流媒体/HDR/网速参数胶囊（独立观察 optical，避免整树重绘）
struct PlayerTopInfoBar: View {
    @ObservedObject var optical: OpticalFlowPlayerController
    let coordinator: PlayerCoordinator

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(optical.displayTitle.isEmpty ? (coordinator.currentURL?.lastPathComponent ?? "GlassMPV") : optical.displayTitle)
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .layoutPriority(1)
            HStack(spacing: 5) {
                if !optical.activeStreamLabel.isEmpty {
                    Text(PlayerOverlayLayoutPolicy.compactStreamVariantLabel(from: optical.activeStreamLabel))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
                if optical.videoWidth > 0 {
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
    }

    private var activeResolutionText: String {
        if optical.videoWidth > 0 && optical.videoHeight > 0 {
            return "\(optical.videoWidth)×\(optical.videoHeight)"
        }
        if coordinator.interpolationMode == .off {
            return "原帧率"
        }
        return "ANE 光流"
    }
}

/// 底部时间轴与进度拖拽行（独立吸收 4Hz currentTime / bufferedDuration 更新）
struct PlayerTimelineRow: View {
    @ObservedObject var optical: OpticalFlowPlayerController
    let coordinator: PlayerCoordinator
    @Binding var isScrubbing: Bool
    @Binding var scrubTime: Double
    @Binding var showRemainingTime: Bool
    let onScrubBegin: () -> Void
    let onInteraction: () -> Void

    private var displayTime: Double {
        isScrubbing ? scrubTime : optical.currentTime
    }

    private var trailingDurationText: String {
        if showRemainingTime && optical.duration > 0 {
            let rem = max(0, optical.duration - displayTime)
            return "-\(Self.formatTime(rem))"
        }
        return Self.formatTime(optical.duration)
    }

    var body: some View {
        HStack(spacing: 10) {
            Text(Self.formatTime(displayTime))
                .font(.caption2.monospacedDigit().weight(.medium))
                .foregroundStyle(.white.opacity(0.92))
                .frame(width: 48, alignment: .leading)

            CinemaScrubBar(
                currentTime: displayTime,
                bufferedTime: optical.bufferedDurationSeconds,
                duration: optical.duration,
                onScrubChanged: { newVal in
                    isScrubbing = true
                    scrubTime = newVal
                    onScrubBegin()
                },
                onScrubEnded: { target in
                    coordinator.seek(to: target)
                    isScrubbing = false
                    onInteraction()
                }
            )

            Button {
                PlayerHaptics.selection()
                showRemainingTime.toggle()
                onInteraction()
            } label: {
                Text(trailingDurationText)
                    .font(.caption2.monospacedDigit().weight(.medium))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 54, alignment: .trailing)
            }
            .buttonStyle(.plain)
        }
    }

    static func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00" }
        let total = Int(seconds)
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }
}

/// 屏幕中央盲按播控中心（零阴影玻璃胶囊 + 图标平滑替换动效）
struct PlayerCenterTransportControls: View {
    @ObservedObject var optical: OpticalFlowPlayerController
    @ObservedObject var preferencesStore: UserPreferencesStore
    let coordinator: PlayerCoordinator
    let activeDrawer: PlayerDrawer?
    let lightweightHUD: Bool
    let onTriggerSkipFeedback: (Int) -> Void
    let onInteraction: () -> Void

    var body: some View {
        if PlayerOverlayLayoutPolicy.shouldShowCenterTransportControls(
            showFPSPicker: activeDrawer == .frameRate,
            showQualityPicker: activeDrawer == .quality,
            isLoadingPipeline: optical.isLoadingPipeline,
            presentedFrameCount: optical.presentedFrameCount,
            hasError: optical.errorMessage != nil
        ) {
            let skipStep = preferencesStore.skipIntervalSeconds
            GlassEffectContainer(spacing: 24) {
                HStack(spacing: 24) {
                    if coordinator.activePlaylist.count > 1 {
                        Button {
                            coordinator.playPreviousEpisode()
                            onInteraction()
                        } label: {
                            Image(systemName: "backward.end.fill")
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(coordinator.hasPreviousEpisode ? .white : .white.opacity(0.35))
                                .frame(width: 42, height: 42)
                                .playerGlass(lightweight: lightweightHUD, in: Circle(), fillOpacity: 0.48)
                        }
                        .buttonStyle(PlayerChipButtonStyle())
                        .disabled(!coordinator.hasPreviousEpisode)
                    }

                    Button {
                        PlayerHaptics.light()
                        coordinator.seekRelative(-Double(skipStep))
                        onTriggerSkipFeedback(-skipStep)
                        onInteraction()
                    } label: {
                        Image(systemName: "gobackward.\(skipStep)")
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 52, height: 52)
                            .playerGlass(lightweight: lightweightHUD, in: Circle(), fillOpacity: 0.46)
                    }
                    .buttonStyle(PlayerChipButtonStyle())

                    Button {
                        PlayerHaptics.light()
                        coordinator.togglePlayPause()
                        onInteraction()
                    } label: {
                        Image(systemName: optical.isPaused ? "play.fill" : "pause.fill")
                            .font(.title.weight(.bold))
                            .contentTransition(.symbolEffect(.replace))
                            .foregroundStyle(.white)
                            .frame(width: 66, height: 66)
                            .playerGlass(lightweight: lightweightHUD, in: Circle(), fillOpacity: 0.56)
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.24), lineWidth: 0.8))
                    }
                    .buttonStyle(PlayerChipButtonStyle())

                    Button {
                        PlayerHaptics.light()
                        coordinator.seekRelative(Double(skipStep))
                        onTriggerSkipFeedback(skipStep)
                        onInteraction()
                    } label: {
                        Image(systemName: "goforward.\(skipStep)")
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 52, height: 52)
                            .playerGlass(lightweight: lightweightHUD, in: Circle(), fillOpacity: 0.46)
                    }
                    .buttonStyle(PlayerChipButtonStyle())

                    if coordinator.activePlaylist.count > 1 {
                        Button {
                            coordinator.playNextEpisode()
                            onInteraction()
                        } label: {
                            Image(systemName: "forward.end.fill")
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(coordinator.hasNextEpisode ? .white : .white.opacity(0.35))
                                .frame(width: 42, height: 42)
                                .playerGlass(lightweight: lightweightHUD, in: Circle(), fillOpacity: 0.48)
                        }
                        .buttonStyle(PlayerChipButtonStyle())
                        .disabled(!coordinator.hasNextEpisode)
                    }
                }
            }
        }
    }
}

/// 字幕叠加层（独立观察 subtitleManager，避免每条字幕切换重绘整个 HUD）
struct PlayerSubtitleLayer: View {
    @ObservedObject var subtitleManager: SubtitleManager
    let optical: OpticalFlowPlayerController
    let bottomInset: Double

    var body: some View {
        if subtitleManager.isEnabled, subtitleManager.selectedTrackID != nil {
            SubtitleOverlayView(
                subtitleManager: subtitleManager,
                optical: optical,
                bottomInset: bottomInset
            )
            .allowsHitTesting(false)
        }
    }
}

/// 底栏字幕按钮（独立观察 subtitleManager 高亮状态）
struct PlayerSubtitleChipButton: View {
    @ObservedObject var subtitleManager: SubtitleManager
    let action: () -> Void

    var body: some View {
        let isSubActive = subtitleManager.isEnabled && subtitleManager.selectedTrackID != nil
        Button(action: action) {
            Image(systemName: isSubActive ? "captions.bubble.fill" : "captions.bubble")
                .font(.callout.weight(.semibold))
                .foregroundStyle(isSubActive ? .black : .white)
                .frame(width: 32, height: 32)
                .background(Circle().fill(isSubActive ? Color.cyan : Color.white.opacity(0.14)))
        }
        .buttonStyle(PlayerChipButtonStyle())
    }
}

/// 底栏多音轨菜单（独立观察 optical 音轨列表）
struct PlayerAudioTrackMenu: View {
    @ObservedObject var optical: OpticalFlowPlayerController
    let onSelectTrack: (Int) -> Void
    let onOpenAudioSettings: () -> Void

    var body: some View {
        if optical.availableAudioTracks.count > 1 {
            Menu {
                Section("内嵌音轨") {
                    ForEach(optical.availableAudioTracks) { track in
                        Button {
                            onSelectTrack(track.id)
                        } label: {
                            if optical.selectedAudioTrackIndex == track.id {
                                Label(track.displayName, systemImage: "checkmark")
                            } else {
                                Text(track.displayName)
                            }
                        }
                    }
                }
                Section {
                    Button(action: onOpenAudioSettings) {
                        Label("更多音频设置...", systemImage: "slider.horizontal.3")
                    }
                }
            } label: {
                Image(systemName: "speaker.wave.2.fill")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(Color.white.opacity(0.14)))
            }
            .buttonStyle(PlayerChipButtonStyle())
            .accessibilityLabel("切换音轨")
        }
    }
}

/// 实时技术参数面板叶子容器（独立观察 optical 遥测变化）
struct PlayerStatsHUDLayer: View {
    @ObservedObject var optical: OpticalFlowPlayerController
    let coordinator: PlayerCoordinator
    let lightweightBackground: Bool

    var body: some View {
        compactStatsHUD(metrics: coordinator.hudMetrics)
    }

    private func compactStatsHUD(metrics: PlaybackHUDMetrics) -> some View {
        PlayerCompactStatsHUD(
            metrics: metrics,
            enhancementPreset: optical.videoEnhancementPreset,
            enhancementStrength: optical.videoEnhancementStrength,
            lightweightBackground: lightweightBackground
        )
    }
}

/// 底栏补帧档位胶囊按钮（独立观察 optical.effectiveTargetFPS / sourceFPS）
struct PlayerFPSChipButton: View {
    @ObservedObject var optical: OpticalFlowPlayerController
    @ObservedObject var coordinator: PlayerCoordinator
    let action: () -> Void

    var body: some View {
        let fpsSummary = OpticalFlowTargetFPS.activeCapsuleSummary(
            isOff: coordinator.interpolationMode == .off,
            requested: coordinator.opticalFlowTargetFPS,
            effective: optical.effectiveTargetFPS,
            sourceFPS: optical.sourceFPS,
            spatial2x: coordinator.vtSpatial2x
        )
        let isInterpActive = (coordinator.interpolationMode == .vtOpticalFlow)
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: coordinator.interpolationMode == .off ? "film" : "sparkles")
                    .font(.caption2.weight(.bold))
                Text(fpsSummary.title)
                    .font(.caption2.monospacedDigit().weight(.bold))
            }
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(isInterpActive ? .black : .white)
            .padding(.horizontal, 11)
            .frame(height: 32)
            .background(
                Capsule().fill(isInterpActive ? Color.cyan : Color.white.opacity(0.14))
            )
        }
        .buttonStyle(PlayerChipButtonStyle())
    }
}

/// 底栏片源清晰度流原生菜单（独立观察 optical.activeStreamLabel）
struct PlayerStreamVariantMenu: View {
    @ObservedObject var optical: OpticalFlowPlayerController
    @ObservedObject var coordinator: PlayerCoordinator
    let onSwitch: () -> Void

    var body: some View {
        if coordinator.currentStreamVariants.count > 1 {
            Menu {
                Section("码流 / 清晰度") {
                    ForEach(coordinator.orderedStreamVariantsForPicker) { variant in
                        let isCurrent = coordinator.isCurrentStreamVariant(variant)
                        let badReason = coordinator.unplayableVariantReasons[variant.id]
                        let menuTitle = badReason.map { "\(variant.label)（\($0)）" } ?? variant.label
                        Button {
                            coordinator.switchStreamVariant(variant)
                            onSwitch()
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
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .frame(height: 32)
                .background(Capsule().fill(Color.white.opacity(0.14)))
            }
            .buttonStyle(PlayerChipButtonStyle())
        }
    }
}

/// 画质增强抽屉内容（独立观察 optical.isDolbyVisionContent / activeQualityPipelineLabel）
struct PlayerQualityDrawerContent: View {
    @ObservedObject var optical: OpticalFlowPlayerController
    let coordinator: PlayerCoordinator
    let onClose: () -> Void

    var body: some View {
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
                Button(action: onClose) {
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
}

/// 光流补帧抽屉内容（独立观察 optical.sourceFPS）
struct PlayerFrameRateDrawerContent: View {
    @ObservedObject var optical: OpticalFlowPlayerController
    @ObservedObject var coordinator: PlayerCoordinator
    let onClose: () -> Void
    let onSelectPreset: () -> Void

    var body: some View {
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
                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            FrameRatePresetStrip(
                coordinator: coordinator,
                optical: optical,
                compact: true,
                onSelectPreset: onSelectPreset
            )
        }
        .padding(12)
    }
}
