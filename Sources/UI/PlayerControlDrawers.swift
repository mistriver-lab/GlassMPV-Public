import Combine
import SwiftUI

/// 播放器底部可折叠倍速抽屉（Liquid Glass 风格）
struct SpeedPresetStrip: View {
    let coordinator: PlayerCoordinator
    var onSelectSpeed: () -> Void = {}
    @State private var currentSpeed: Double = 1.0

    static let presets: [(rate: Double, title: String, subtitle: String)] = [
        (0.5, "0.5×", "慢放"),
        (0.75, "0.75×", "细品"),
        (1.0, "1.0×", "原速"),
        (1.25, "1.25×", "轻快"),
        (1.5, "1.5×", "加速"),
        (2.0, "2.0×", "二倍速"),
        (2.5, "2.5×", "极速")
    ]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Self.presets, id: \.rate) { item in
                    let isSelected = abs(currentSpeed - item.rate) < 0.01
                    Button {
                        PlayerHaptics.selection()
                        coordinator.setSpeed(item.rate)
                        onSelectSpeed()
                    } label: {
                        VStack(spacing: 2) {
                            Text(item.title)
                                .font(.caption.monospacedDigit().weight(.bold))
                            Text(item.subtitle)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(isSelected ? .black.opacity(0.78) : .white.opacity(0.68))
                        }
                        .foregroundStyle(isSelected ? .black : .white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .frame(minWidth: 56)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(isSelected ? Color.white : Color.white.opacity(0.11))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(isSelected ? Color.white : Color.white.opacity(0.16), lineWidth: 0.75)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 2)
        }
        .onAppear { currentSpeed = coordinator.speed }
        .onReceive(coordinator.$speed.removeDuplicates()) { currentSpeed = $0 }
    }
}

/// 顶栏 `(i)` 切换的紧凑硬件/管线实时参数浮层
struct PlayerCompactStatsHUD: View {
    let metrics: PlaybackHUDMetrics
    let enhancementPreset: VideoEnhancementPreset
    let enhancementStrength: VideoEnhancementStrength
    var lightweightBackground: Bool = false

    private var engineColor: Color {
        switch metrics.engineBadge {
        case "GPU": return .cyan
        case "PASS": return .green
        default: return .blue
        }
    }

    private var thermalColor: Color {
        switch metrics.thermalLevel {
        case .nominal: return .green
        case .fair: return .yellow
        case .serious: return .orange
        case .critical: return .red
        }
    }

    var body: some View {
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
                        .fill(thermalColor)
                        .frame(width: 6, height: 6)
                    Text(metrics.thermalLevel.rawValue)
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(thermalColor)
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

            if enhancementPreset != .off {
                Text("画质 \(enhancementPreset.rawValue) (\(enhancementStrength.rawValue))")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(.purple.opacity(0.95))
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: 440, alignment: .leading)
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .background {
            if lightweightBackground {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.black.opacity(0.76))
            } else {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.clear)
                    .glassEffect(.regular, in: .rect(cornerRadius: 14))
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.75)
        )
    }
}
