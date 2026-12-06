import Combine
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
    let coordinator: PlayerCoordinator
    private let optical: OpticalFlowPlayerController
    private let subtitleManager: SubtitleManager
    private let preferencesStore: UserPreferencesStore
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
        self.subtitleManager = coordinator.subtitleManager
        self.preferencesStore = coordinator.preferencesStore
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

                Text("2× 模式以 1080p/810p 高清稳帧驱动；60/120fps 默认采用适配高帧算力的分辨率阶梯。")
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

        LabExperimentalSection(
            coordinator: coordinator,
            preferencesStore: preferencesStore
        )

        VideoStreamVariantsSection(coordinator: coordinator) {
            dismiss()
        }
    }

    @ViewBuilder
    private var playbackSectionContent: some View {
        PlaybackSpeedSection(coordinator: coordinator)
        PlaybackChaseSection(
            coordinator: coordinator,
            preferencesStore: preferencesStore,
            onDismiss: { dismiss() }
        )
        PlaybackSystemSection(
            coordinator: coordinator,
            preferencesStore: preferencesStore,
            onDismiss: { dismiss() },
            onOpenDiagnostics: onOpenDiagnostics
        )
    }
}

private struct VideoPictureSection: View {
    let coordinator: PlayerCoordinator
    let optical: OpticalFlowPlayerController
    @ObservedObject var preferencesStore: UserPreferencesStore

    @State private var isAspectFill: Bool = false
    @State private var isHDRContent: Bool = false
    @State private var isEDREnabled: Bool = true

    var body: some View {
        Section("画面与色彩") {
            Picker("缩放模式", selection: Binding(
                get: { isAspectFill },
                set: {
                    isAspectFill = $0
                    coordinator.setAspectFill($0)
                }
            )) {
                Text("原始比例 (适应)").tag(false)
                Text("充满屏幕 (裁边)").tag(true)
            }

            if isHDRContent {
                Toggle("HDR / EDR 峰值亮度渲染", isOn: Binding(
                    get: { isEDREnabled },
                    set: {
                        isEDREnabled = $0
                        coordinator.setEDREnabled($0)
                    }
                ))
            }

            Toggle("在播放顶部显示技术参数角标", isOn: $preferencesStore.showDeveloperHUD)
        }
        .onAppear {
            isAspectFill = coordinator.isAspectFill
            isHDRContent = optical.isHDRContent
            isEDREnabled = coordinator.isEDREnabled
        }
        .onReceive(coordinator.$isAspectFill.removeDuplicates()) { isAspectFill = $0 }
        .onReceive(optical.$isHDRContent.removeDuplicates()) { isHDRContent = $0 }
        .onReceive(coordinator.$isEDREnabled.removeDuplicates()) { isEDREnabled = $0 }
    }
}

private struct LabExperimentalSection: View {
    let coordinator: PlayerCoordinator
    @ObservedObject var preferencesStore: UserPreferencesStore

    var body: some View {
        Section("实验室开发功能") {
            Toggle("开放 60 / 120fps 实验性高帧补帧", isOn: Binding(
                get: { preferencesStore.labHighFPSTiersEnabled },
                set: { enabled in
                    preferencesStore.labHighFPSTiersEnabled = enabled
                    if !enabled && coordinator.opticalFlowTargetFPS != .x2 {
                        coordinator.setOpticalFlowTargetFPS(.x2)
                    }
                }
            ))
            Text("默认关闭：主界面专注提供原帧直通与 2× 极致优化补帧；开启后显示 60 / 120fps 高帧实验档位。")
                .font(.caption2)
                .foregroundStyle(.secondary)
            if preferencesStore.labHighFPSTiersEnabled {
                Toggle("强制 60 / 120fps 保持 2× 高清分辨率", isOn: Binding(
                    get: { preferencesStore.labHighFPSLowResFallbackEnabled },
                    set: { coordinator.setLabHighFPSLowResFallbackEnabled($0) }
                ))
                Text("默认关闭：60/120fps 优先稳帧分辨率阶梯；开启后云端流优先尝试 1080p/810p，算力超预算时自动降分辨率。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct VideoStreamVariantsSection: View {
    let coordinator: PlayerCoordinator
    let onSwitch: () -> Void

    @State private var variants: [StreamVariantOption] = []

    var body: some View {
        Group {
            if variants.count > 1 {
                Section("片源画质流") {
                    ForEach(variants) { variant in
                        let isCurrent = coordinator.isCurrentStreamVariant(variant)
                        let badReason = coordinator.unplayableVariantReasons[variant.id]
                        Button {
                            coordinator.switchStreamVariant(variant)
                            onSwitch()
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
                                        .foregroundStyle(.white)
                                }
                            }
                        }
                    }
                }
            }
        }
        .onAppear { variants = coordinator.orderedStreamVariantsForPicker }
        .onReceive(coordinator.$currentStreamVariants) { _ in
            variants = coordinator.orderedStreamVariantsForPicker
        }
    }
}

private struct AudioTrackSection: View {
    let coordinator: PlayerCoordinator
    let optical: OpticalFlowPlayerController

    @State private var tracks: [AudioTrackOption] = []
    @State private var selectedIndex: Int?
    @State private var audioPreset: AudioEnhancementPreset = .standard

    var body: some View {
        Section("影院音效 DSP") {
            ForEach(AudioEnhancementPreset.allCases) { preset in
                let isSelected = (audioPreset == preset)
                Button {
                    audioPreset = preset
                    coordinator.setAudioEnhancementPreset(preset)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: preset.iconName).foregroundStyle(.white)
                        Text(preset.rawValue).foregroundStyle(.primary)
                        Spacer()
                        if isSelected {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.white)
                        }
                    }
                }
            }
        }
        Section("内嵌音轨") {
            if tracks.isEmpty {
                LabeledContent("当前音轨", value: "默认主音轨")
            } else {
                ForEach(tracks) { track in
                    let isSelected = (selectedIndex == track.id)
                    Button {
                        selectedIndex = track.id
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
                                    .foregroundStyle(.white)
                            }
                        }
                    }
                }
            }
        }
        .onAppear {
            tracks = optical.availableAudioTracks
            selectedIndex = optical.selectedAudioTrackIndex
            audioPreset = coordinator.audioEnhancementPreset
        }
        .onReceive(optical.$availableAudioTracks) { tracks = $0 }
        .onReceive(optical.$selectedAudioTrackIndex.removeDuplicates()) { selectedIndex = $0 }
        .onReceive(coordinator.$audioEnhancementPreset.removeDuplicates()) { audioPreset = $0 }
    }
}

private struct PlaybackSpeedSection: View {
    let coordinator: PlayerCoordinator
    @State private var speed: Double = 1.0

    var body: some View {
        Section("倍速调节") {
            HStack(spacing: 6) {
                ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 2.5], id: \.self) { rate in
                    let selected = abs(speed - rate) < 0.01
                    Button {
                        speed = rate
                        coordinator.setSpeed(rate)
                    } label: {
                        Text("\(rate, specifier: "%.2g")×")
                            .font(.caption2.monospacedDigit().weight(.bold))
                            .foregroundStyle(selected ? .black : .primary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(
                                selected ? Color.white : Color.white.opacity(0.09),
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(selected ? Color.white : Color.white.opacity(0.14), lineWidth: 0.7)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .onAppear { speed = coordinator.speed }
        .onReceive(coordinator.$speed.removeDuplicates()) { speed = $0 }
    }
}

private struct PlaybackChaseSection: View {
    let coordinator: PlayerCoordinator
    @ObservedObject var preferencesStore: UserPreferencesStore
    let onDismiss: () -> Void

    @State private var isLooping: Bool = true

    var body: some View {
        Section("追剧与片头跳过") {
            Toggle("单集循环播放", isOn: Binding(
                get: { isLooping },
                set: {
                    isLooping = $0
                    coordinator.setLooping($0)
                }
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
                onDismiss()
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
        .onAppear { isLooping = coordinator.isLooping }
        .onReceive(coordinator.$isLooping.removeDuplicates()) { isLooping = $0 }
    }
}

private struct PlaybackSystemSection: View {
    let coordinator: PlayerCoordinator
    @ObservedObject var preferencesStore: UserPreferencesStore
    let onDismiss: () -> Void
    let onOpenDiagnostics: () -> Void

    @State private var isPiPActive: Bool = false

    var body: some View {
        Section("小窗、手势与诊断") {
            Toggle("切后台自动开启小窗 (画中画)", isOn: $preferencesStore.autoPictureInPicture)

            if coordinator.isPictureInPictureSupported {
                Button {
                    onDismiss()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        coordinator.togglePictureInPicture()
                    }
                } label: {
                    Label(
                        isPiPActive ? "退出后台小窗播放" : "开启后台小窗播放",
                        systemImage: isPiPActive ? "pip.exit" : "pip.enter"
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
                onDismiss()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    onOpenDiagnostics()
                }
            } label: {
                Label("打开运行日志中心", systemImage: "waveform.path.ecg")
            }
        }
        .onAppear { isPiPActive = coordinator.isPictureInPictureActive }
        .onReceive(coordinator.$isPictureInPictureActive.removeDuplicates()) { isPiPActive = $0 }
    }
}
