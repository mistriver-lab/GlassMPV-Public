import SwiftUI

// MARK: - Smart Source-Adaptive Frame-Rate Preset Strip

struct FrameRatePresetStrip: View {
    @ObservedObject var coordinator: PlayerCoordinator
    @ObservedObject var optical: OpticalFlowPlayerController
    var compact: Bool = false
    var onSelectPreset: () -> Void = {}

    var body: some View {
        let presets = OpticalFlowTargetFPS.smartPresets(forSourceFPS: optical.sourceFPS)
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: compact ? 8 : 10) {
                ForEach(presets) { preset in
                    let isSelected: Bool = {
                        if let target = preset.target {
                            return coordinator.interpolationMode == .vtOpticalFlow && coordinator.opticalFlowTargetFPS == target
                        }
                        return coordinator.interpolationMode == .off
                    }()
                    let isEffectiveLower = isSelected
                        && preset.target != nil
                        && coordinator.currentURL != nil
                        && optical.effectiveTargetFPS != preset.target
                    let titleText = isEffectiveLower
                        ? "\(preset.primaryTitle)→\(Int(optical.effectiveTargetFPS.effectiveTargetFPS(sourceFPS: optical.sourceFPS).rounded()))"
                        : preset.primaryTitle
                    let subtitleText = isEffectiveLower
                        ? "已自动稳帧"
                        : preset.subtitle

                    presetCardButton(
                        title: titleText,
                        subtitle: subtitleText,
                        isSelected: isSelected,
                        accent: preset.target == nil ? .white : .cyan
                    ) {
                        coordinator.selectFrameRateOption(preset.target)
                        onSelectPreset()
                    }
                }

                if coordinator.interpolationMode == .vtOpticalFlow
                    && coordinator.opticalFlowTargetFPS.allowsSpatial2x
                    && !coordinator.isSuperResolutionDisabledBy4K {
                    presetCardButton(
                        title: "2× 超分",
                        subtitle: coordinator.vtSpatial2x ? "已开启" : "ANE 细节",
                        isSelected: coordinator.vtSpatial2x,
                        accent: .indigo
                    ) {
                        coordinator.setVTSpatial2x(!coordinator.vtSpatial2x)
                        onSelectPreset()
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func presetCardButton(
        title: String,
        subtitle: String,
        isSelected: Bool,
        accent: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Text(title)
                    .font(.system(size: compact ? 13 : 14, weight: .bold, design: .rounded))
                    .monospacedDigit()
                Text(subtitle)
                    .font(.system(size: compact ? 9.5 : 10.5, weight: .medium))
                    .opacity(isSelected ? 0.85 : 0.72)
            }
            .foregroundStyle(isSelected ? .black : .white.opacity(0.92))
            .padding(.horizontal, compact ? 12 : 14)
            .padding(.vertical, compact ? 7 : 9)
            .background(
                RoundedRectangle(cornerRadius: compact ? 13 : 15, style: .continuous)
                    .fill(isSelected ? accent : Color.white.opacity(0.11))
            )
            .overlay(
                RoundedRectangle(cornerRadius: compact ? 13 : 15, style: .continuous)
                    .strokeBorder(isSelected ? accent.opacity(0.9) : Color.white.opacity(0.16), lineWidth: 0.7)
            )
            .contentShape(RoundedRectangle(cornerRadius: compact ? 13 : 15, style: .continuous))
        }
        .buttonStyle(.plain)
        .contentShape(RoundedRectangle(cornerRadius: compact ? 13 : 15, style: .continuous))
    }
}

// MARK: - Quality Enhancement Preset & Comparison Strip

struct QualityPresetStrip: View {
    @ObservedObject var coordinator: PlayerCoordinator
    @ObservedObject var optical: OpticalFlowPlayerController
    var compact: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 8 : 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: compact ? 8 : 10) {
                    ForEach(VideoEnhancementPreset.allCases) { preset in
                        let isSelected = (coordinator.videoEnhancementPreset == preset)
                        Button {
                            coordinator.setVideoEnhancementPreset(preset)
                        } label: {
                            VStack(spacing: 2) {
                                Text(preset.rawValue)
                                    .font(.system(size: compact ? 13 : 14, weight: .bold, design: .rounded))
                                Text(preset.subtitle)
                                    .font(.system(size: compact ? 9.5 : 10.5, weight: .medium))
                                    .opacity(isSelected ? 0.85 : 0.72)
                            }
                            .foregroundStyle(isSelected ? .black : .white.opacity(0.92))
                            .padding(.horizontal, compact ? 12 : 14)
                            .padding(.vertical, compact ? 7 : 9)
                            .background(
                                RoundedRectangle(cornerRadius: compact ? 13 : 15, style: .continuous)
                                    .fill(isSelected ? (preset == .off ? .white : .purple.opacity(0.95)) : Color.white.opacity(0.11))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: compact ? 13 : 15, style: .continuous)
                                    .strokeBorder(
                                        isSelected ? (preset == .off ? Color.white.opacity(0.9) : Color.purple.opacity(0.9)) : Color.white.opacity(0.16),
                                        lineWidth: 0.7
                                    )
                            )
                            .contentShape(RoundedRectangle(cornerRadius: compact ? 13 : 15, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 2)
            }

            if coordinator.videoEnhancementPreset != .off {
                HStack(spacing: 8) {
                    HStack(spacing: 4) {
                        ForEach(VideoEnhancementStrength.allCases) { strength in
                            let selected = (coordinator.videoEnhancementStrength == strength)
                            Button {
                                coordinator.setVideoEnhancementStrength(strength)
                            } label: {
                                Text(strength.rawValue)
                                    .font(.caption2.weight(selected ? .bold : .medium))
                                    .foregroundStyle(selected ? .black : .white.opacity(0.85))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(
                                        Capsule().fill(selected ? Color.cyan : Color.white.opacity(0.12))
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    Spacer(minLength: 4)

                    if coordinator.currentURL != nil {
                        HStack(spacing: 6) {
                            let isSplit = (coordinator.qualityCompareMode == .split)
                            Button {
                                coordinator.setQualityCompareMode(isSplit ? .off : .split)
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "rectangle.split.2x1")
                                        .font(.caption2.weight(.semibold))
                                    Text(isSplit ? "分屏中" : "分屏对比")
                                        .font(.caption2.weight(.semibold))
                                }
                                .foregroundStyle(isSplit ? .black : .white)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(
                                    Capsule().fill(isSplit ? Color.cyan : Color.white.opacity(0.16))
                                )
                            }
                            .buttonStyle(.plain)

                            let isOriginal = (coordinator.qualityCompareMode == .original)
                            Button {
                                coordinator.setQualityCompareMode(isOriginal ? .off : .original)
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "eye")
                                        .font(.caption2.weight(.semibold))
                                    Text(isOriginal ? "原画中" : "对比原画")
                                        .font(.caption2.weight(.semibold))
                                }
                                .foregroundStyle(isOriginal ? .black : .white)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(
                                    Capsule().fill(isOriginal ? Color.yellow : Color.white.opacity(0.16))
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }
}
