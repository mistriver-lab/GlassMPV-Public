import SwiftUI

enum PlayerSettingsTab: String, CaseIterable, Identifiable {
    case video = "视频"
    case audio = "音频"
    case subtitles = "字幕"
    case playback = "播放"

    var id: Self { self }
}

@MainActor
struct PlayerUnifiedSettingsSheet: View {
    @ObservedObject var coordinator: PlayerCoordinator
    private let optical: OpticalFlowPlayerController
    @ObservedObject private var subtitleManager: SubtitleManager
    @ObservedObject private var preferencesStore: UserPreferencesStore
    @Environment(\.dismiss) private var dismiss

    @State private var selectedTab: PlayerSettingsTab
    let onOpenDiagnostics: () -> Void

    init(
        coordinator: PlayerCoordinator,
        initialTab: PlayerSettingsTab = .video,
        onOpenDiagnostics: @escaping () -> Void
    ) {
        self.coordinator = coordinator
        self.optical = coordinator.opticalFlowController
        self._subtitleManager = ObservedObject(wrappedValue: coordinator.subtitleManager)
        self._preferencesStore = ObservedObject(wrappedValue: coordinator.preferencesStore)
        self._selectedTab = State(initialValue: initialTab)
        self.onOpenDiagnostics = onOpenDiagnostics
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("设置分区", selection: $selectedTab) {
                    ForEach(PlayerSettingsTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 10)

                List {
                    switch selectedTab {
                    case .video:
                        videoSectionContent
                    case .audio:
                        AudioTrackSection(coordinator: coordinator, optical: optical)
                    case .subtitles:
                        SubtitleSettingsSections(
                            coordinator: coordinator,
                            subtitleManager: subtitleManager,
                            onDismissForFilePicker: { dismiss() }
                        )
                    case .playback:
                        playbackSectionContent
                    }
                }
                .listStyle(.insetGrouped)
            }
            .navigationTitle("播放选项")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close) { dismiss() }
                }
            }
        }
    }

    @ViewBuilder
    private var videoSectionContent: some View {
        Section("ANE 光流补帧") {
            FrameRatePresetStrip(coordinator: coordinator, optical: optical, compact: true)
                .listRowInsets(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
                .listRowBackground(Color.white.opacity(0.06))

            VStack(alignment: .leading, spacing: 6) {
                LabeledContent("补帧内核", value: InterpolationEnginePreference.aneNeural.shortBadge)
                    .font(.subheadline)

                Text("统一由 Apple ANE 神经网络插帧 + 硬件超分驱动，兼顾零撕裂鲁棒性与流畅能效（已下线易撕裂的 4K 粗网格 GPU 光流）。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
        }

        Section("Metal 实时画质增强") {
            QualityPresetStrip(coordinator: coordinator, optical: optical, compact: true)
                .listRowInsets(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
                .listRowBackground(Color.white.opacity(0.06))
        }

        VideoPictureSection(
            coordinator: coordinator,
            optical: optical,
            preferencesStore: preferencesStore
        )

        if coordinator.currentStreamVariants.count > 1 {
            Section("片源画质流") {
                ForEach(coordinator.orderedStreamVariantsForPicker) { variant in
                    let isCurrent = coordinator.isCurrentStreamVariant(variant)
                    let badReason = coordinator.unplayableVariantReasons[variant.id]
                    Button {
                        coordinator.switchStreamVariant(variant)
                        dismiss()
                    } label: {
                        HStack {
                            Text(variant.label)
                                .foregroundStyle(badReason == nil ? .primary : .secondary)
                            Spacer()
                            if let badReason {
                                Text(badReason)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.orange)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.orange.opacity(0.15), in: Capsule())
                            } else if variant.isHLS {
                                Text("HLS")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                            if isCurrent {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.cyan)
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var playbackSectionContent: some View {
        Section("倍速调节") {
            HStack(spacing: 6) {
                ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 2.5], id: \.self) { rate in
                    let selected = abs(coordinator.speed - rate) < 0.01
                    Button {
                        coordinator.setSpeed(rate)
                    } label: {
                        Text("\(rate, specifier: "%.2g")×")
                            .font(.caption2.monospacedDigit().weight(.bold))
                            .foregroundStyle(selected ? .black : .primary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(
                                selected ? Color.cyan : Color.white.opacity(0.09),
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(selected ? Color.cyan : Color.white.opacity(0.14), lineWidth: 0.7)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }

        Section("追剧与片头跳过") {
            Toggle("单集循环播放", isOn: Binding(
                get: { coordinator.isLooping },
                set: { coordinator.setLooping($0) }
            ))

            Toggle("片尾自动显示「下一集」倒计时", isOn: $preferencesStore.autoShowUpNextCard)

            Picker("双击 / 按钮快进退秒数", selection: $preferencesStore.skipIntervalSeconds) {
                Text("10 秒").tag(10)
                Text("15 秒").tag(15)
                Text("30 秒").tag(30)
            }

            let introSec = coordinator.currentFolderIntroSeconds
            LabeledContent("当前片头长度", value: introSec > 0 ? "\(introSec) 秒" : "未设定")

            Button {
                coordinator.skipIntro()
                dismiss()
            } label: {
                Label("立即跳过片头至 \(WatchHistoryEntry.formatClock(Double(introSec)))", systemImage: "forward.end.fill")
            }
            .disabled(introSec < 5)

            if coordinator.activeFolderKey != nil {
                Button {
                    coordinator.rememberCurrentPositionAsIntro()
                } label: {
                    Label(
                        "将当前时间 (\(WatchHistoryEntry.formatClock(coordinator.activeCurrentTime))) 记为本目录片头",
                        systemImage: "bookmark.fill"
                    )
                }
                .disabled(coordinator.activeCurrentTime < 15)

                if preferencesStore.hasCustomIntroDuration(forFolderKey: coordinator.activeFolderKey) {
                    Button(role: .destructive) {
                        coordinator.resetCurrentFolderIntro()
                    } label: {
                        Label("恢复默认片头时长", systemImage: "arrow.uturn.backward")
                    }
                }
            }
        }

        Section("小窗、手势与诊断") {
            Toggle("切后台自动开启小窗 (画中画)", isOn: $preferencesStore.autoPictureInPicture)

            if coordinator.isPictureInPictureSupported {
                Button {
                    dismiss()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        coordinator.togglePictureInPicture()
                    }
                } label: {
                    Label(
                        coordinator.isPictureInPictureActive ? "退出后台小窗播放" : "开启后台小窗播放",
                        systemImage: coordinator.isPictureInPictureActive ? "pip.exit" : "pip.enter"
                    )
                }
            }

            Toggle("启用播放触摸手势（滑动/捏合/长按）", isOn: $preferencesStore.gesturesEnabled)

            Button {
                OrientationController.shared.toggleVideoOrientation()
                coordinator.recordUISwitch("toggleOrientation")
            } label: {
                Label("切换横屏 / 竖屏锁定", systemImage: "rotate.right")
            }

            Button {
                dismiss()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    onOpenDiagnostics()
                }
            } label: {
                Label("打开运行日志中心", systemImage: "waveform.path.ecg")
            }
        }
    }
}

private struct VideoPictureSection: View {
    @ObservedObject var coordinator: PlayerCoordinator
    @ObservedObject var optical: OpticalFlowPlayerController
    @ObservedObject var preferencesStore: UserPreferencesStore

    var body: some View {
        Section("画面与色彩") {
            Picker("缩放模式", selection: Binding(
                get: { coordinator.isAspectFill },
                set: { coordinator.setAspectFill($0) }
            )) {
                Text("原始比例 (适应)").tag(false)
                Text("充满屏幕 (裁边)").tag(true)
            }

            if optical.isHDRContent {
                Toggle("HDR / EDR 峰值亮度渲染", isOn: Binding(
                    get: { coordinator.isEDREnabled },
                    set: { coordinator.setEDREnabled($0) }
                ))
            }

            Toggle("在播放顶部显示技术参数角标", isOn: $preferencesStore.showDeveloperHUD)
        }
    }
}

private struct AudioTrackSection: View {
    @ObservedObject var coordinator: PlayerCoordinator
    @ObservedObject var optical: OpticalFlowPlayerController

    var body: some View {
        Section("内嵌音轨") {
            if optical.availableAudioTracks.isEmpty {
                LabeledContent("当前音轨", value: "默认主音轨")
            } else {
                ForEach(optical.availableAudioTracks) { track in
                    let isSelected = (optical.selectedAudioTrackIndex == track.id)
                    Button {
                        coordinator.selectAudioTrack(at: track.id)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(track.displayName)
                                    .foregroundStyle(.primary)
                                if !track.languageCode.isEmpty && track.languageCode != "und" {
                                    Text(track.languageCode)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if isSelected {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.cyan)
                            }
                        }
                    }
                }
            }
        }
    }
}
