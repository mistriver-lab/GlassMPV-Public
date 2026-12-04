import Combine
import SwiftUI

/// 夸克风格进度条上方横向倍速药丸条
struct PlayerSpeedStripBar: View {
    let coordinator: PlayerCoordinator
    let onSelect: () -> Void

    @State private var currentSpeed: Double = 1.0

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(SpeedPresetStrip.presets, id: \.rate) { item in
                    let isSelected = abs(currentSpeed - item.rate) < 0.01
                    Button {
                        PlayerHaptics.selection()
                        currentSpeed = item.rate
                        coordinator.setSpeed(item.rate)
                        onSelect()
                    } label: {
                        Text(item.title)
                            .font(.caption.monospacedDigit().weight(isSelected ? .bold : .semibold))
                            .foregroundStyle(isSelected ? .black : .white.opacity(0.92))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(
                                Capsule().fill(isSelected ? Color.cyan : Color.white.opacity(0.12))
                            )
                    }
                    .buttonStyle(PlayerChipButtonStyle())
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        }
        .onAppear { currentSpeed = coordinator.speed }
        .onReceive(coordinator.$speed.removeDuplicates()) { currentSpeed = $0 }
    }
}

/// 右上角 `...` 合并设置后的右侧半屏抽屉（对标夸克播放器设置抽屉 + Liquid Glass）
struct PlayerRightQuickSettingsDrawer: View {
    let coordinator: PlayerCoordinator
    @ObservedObject var preferencesStore: UserPreferencesStore
    @Binding var showStatsHUD: Bool
    let lightweightHUD: Bool
    let onLockScreen: () -> Void
    let onOpenDiagnostics: () -> Void
    let onOpenMoreSettings: () -> Void
    let onClose: () -> Void

    @State private var isLooping: Bool = true
    @State private var isAspectFill: Bool = false
    @State private var isPiPActive: Bool = false

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("播放控制").font(.subheadline.weight(.bold)).foregroundStyle(.white)
                    Spacer()
                    Button(action: onClose) {
                        Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(.white.opacity(0.6))
                    }
                    .buttonStyle(.plain)
                }

                // 顶部快捷图标行（锁屏 / 小窗 / 旋转 / 技术参数 / 日志）
                HStack(spacing: 8) {
                    quickIconTile("锁屏", icon: "lock.fill", active: false, action: onLockScreen)
                    if coordinator.isPictureInPictureSupported {
                        quickIconTile(isPiPActive ? "退小窗" : "小窗", icon: isPiPActive ? "pip.exit" : "pip.enter", active: isPiPActive) {
                            coordinator.togglePictureInPicture(); onClose()
                        }
                    }
                    quickIconTile("旋转", icon: "rotate.right", active: false) {
                        OrientationController.shared.toggleVideoOrientation()
                    }
                    quickIconTile("参数", icon: "info.circle", active: showStatsHUD) {
                        PlayerHaptics.selection(); showStatsHUD.toggle()
                    }
                    quickIconTile("日志", icon: "waveform.path.ecg", active: false) {
                        onClose(); onOpenDiagnostics()
                    }
                }

                Divider().overlay(Color.white.opacity(0.14))

                // 播放方式
                VStack(alignment: .leading, spacing: 6) {
                    Text("播放方式").font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.7))
                    HStack(spacing: 8) {
                        segmentChip("连续播放", active: !isLooping) { isLooping = false; coordinator.setLooping(false) }
                        segmentChip("单集循环", active: isLooping) { isLooping = true; coordinator.setLooping(true) }
                    }
                }

                // 画面比例
                VStack(alignment: .leading, spacing: 6) {
                    Text("画面比例").font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.7))
                    HStack(spacing: 8) {
                        segmentChip("原始比例", active: !isAspectFill) { isAspectFill = false; coordinator.setAspectFill(false) }
                        segmentChip("铺满屏幕", active: isAspectFill) { isAspectFill = true; coordinator.setAspectFill(true) }
                    }
                }

                // 双击快进步长
                VStack(alignment: .leading, spacing: 6) {
                    Text("双击快进 / 快退步长").font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.7))
                    HStack(spacing: 8) {
                        ForEach([10, 15, 30], id: \.self) { step in
                            segmentChip("\(step) 秒", active: preferencesStore.skipIntervalSeconds == step) {
                                preferencesStore.skipIntervalSeconds = step
                            }
                        }
                    }
                }

                Divider().overlay(Color.white.opacity(0.14))

                Toggle("启用触摸手势（滑动 / 长按倍速）", isOn: $preferencesStore.gesturesEnabled)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.white)
                    .tint(.cyan)

                Toggle("片尾显示「即将播放下一集」", isOn: $preferencesStore.autoShowUpNextCard)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.white)
                    .tint(.cyan)

                Button {
                    onClose()
                    onOpenMoreSettings()
                } label: {
                    HStack {
                        Label("更多选项（字幕样式 / 音轨 / 实验室）", systemImage: "slider.horizontal.3")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.cyan)
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.white.opacity(0.5))
                    }
                    .padding(.vertical, 6)
                }
                .buttonStyle(.plain)
            }
            .padding(16)
        }
        .frame(maxWidth: 340)
        .playerGlass(lightweight: lightweightHUD, in: RoundedRectangle(cornerRadius: 24, style: .continuous), fillOpacity: 0.86)
        .onAppear {
            isLooping = coordinator.isLooping
            isAspectFill = coordinator.isAspectFill
            isPiPActive = coordinator.isPictureInPictureActive
        }
        .onReceive(coordinator.$isLooping.removeDuplicates()) { isLooping = $0 }
        .onReceive(coordinator.$isAspectFill.removeDuplicates()) { isAspectFill = $0 }
        .onReceive(coordinator.$isPictureInPictureActive.removeDuplicates()) { isPiPActive = $0 }
    }

    private func quickIconTile(_ title: String, icon: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.callout.weight(.semibold))
                Text(title).font(.system(size: 10, weight: .medium))
            }
            .foregroundStyle(active ? .black : .white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(active ? Color.cyan : Color.white.opacity(0.10)))
        }
        .buttonStyle(PlayerChipButtonStyle())
    }

    private func segmentChip(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button {
            PlayerHaptics.selection(); action()
        } label: {
            Text(title)
                .font(.caption.weight(active ? .bold : .medium))
                .foregroundStyle(active ? .black : .white.opacity(0.9))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(active ? Color.cyan : Color.white.opacity(0.10)))
        }
        .buttonStyle(PlayerChipButtonStyle())
    }
}

/// 夸克风格右侧「画质增强 + 影院音效」卡片抽屉（含 SVIP 视觉角标）
struct PlayerRightQualityAudioDrawer: View {
    let coordinator: PlayerCoordinator
    let optical: OpticalFlowPlayerController
    let lightweightHUD: Bool
    let onClose: () -> Void

    @State private var videoPreset: VideoEnhancementPreset = .off
    @State private var audioPreset: AudioEnhancementPreset = .standard

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("画质与音效").font(.subheadline.weight(.bold)).foregroundStyle(.white)
                    Spacer()
                    Button(action: onClose) {
                        Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(.white.opacity(0.6))
                    }
                    .buttonStyle(.plain)
                }

                // 1. 场景化画质超分（2D / 3D / 真人 / 科幻 / 老片 / 原画）
                Text("画面增强 · 场景超分").font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.72))
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    ForEach(VideoEnhancementPreset.allCases) { preset in
                        let selected = (videoPreset == preset)
                        Button {
                            PlayerHaptics.selection()
                            videoPreset = preset
                            coordinator.setVideoEnhancementPreset(preset)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    if preset.isSVIPFeature { svipBadge }
                                    Spacer()
                                    if selected {
                                        Image(systemName: "checkmark.circle.fill").font(.caption).foregroundStyle(.cyan)
                                    }
                                }
                                Text(preset.rawValue).font(.caption.weight(.bold)).foregroundStyle(.white)
                                Text(preset.subtitle).font(.system(size: 10)).foregroundStyle(.white.opacity(0.68))
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(selected ? 0.16 : 0.08)))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(selected ? Color.white.opacity(0.85) : Color.white.opacity(0.12), lineWidth: selected ? 1.2 : 0.6)
                            )
                        }
                        .buttonStyle(PlayerChipButtonStyle())
                    }
                }

                if videoPreset != .off {
                    QualityPresetStrip(coordinator: coordinator, optical: optical, compact: true)
                }

                Divider().overlay(Color.white.opacity(0.14))

                // 2. 影院音效 DSP
                Text("影院音效").font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.72))
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    ForEach(AudioEnhancementPreset.allCases) { preset in
                        let selected = (audioPreset == preset)
                        Button {
                            PlayerHaptics.selection()
                            audioPreset = preset
                            coordinator.setAudioEnhancementPreset(preset)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: preset.iconName).font(.callout).foregroundStyle(selected ? .cyan : .white.opacity(0.85))
                                VStack(alignment: .leading, spacing: 2) {
                                    if preset.isSVIPFeature { svipBadge }
                                    Text(preset.rawValue).font(.caption.weight(.semibold)).foregroundStyle(.white)
                                }
                                Spacer()
                                if selected {
                                    Image(systemName: "checkmark.circle.fill").font(.caption).foregroundStyle(.cyan)
                                }
                            }
                            .padding(10)
                            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(selected ? 0.16 : 0.08)))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(selected ? Color.white.opacity(0.85) : Color.white.opacity(0.12), lineWidth: selected ? 1.2 : 0.6)
                            )
                        }
                        .buttonStyle(PlayerChipButtonStyle())
                    }
                }
            }
            .padding(16)
        }
        .frame(maxWidth: 340)
        .playerGlass(lightweight: lightweightHUD, in: RoundedRectangle(cornerRadius: 24, style: .continuous), fillOpacity: 0.86)
        .onAppear {
            videoPreset = coordinator.videoEnhancementPreset
            audioPreset = coordinator.audioEnhancementPreset
        }
        .onReceive(coordinator.$videoEnhancementPreset.removeDuplicates()) { videoPreset = $0 }
        .onReceive(coordinator.$audioEnhancementPreset.removeDuplicates()) { audioPreset = $0 }
    }

    private var svipBadge: some View {
        Text("SVIP")
            .font(.system(size: 8.5, weight: .heavy))
            .foregroundStyle(.black)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(Color(red: 0.96, green: 0.82, blue: 0.45), in: Capsule())
    }
}
