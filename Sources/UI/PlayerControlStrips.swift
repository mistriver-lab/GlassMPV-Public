import Combine
import SwiftUI

// MARK: - Smart Source-Adaptive Frame-Rate Preset Strip

struct FrameRatePresetStrip: View {
    let coordinator: PlayerCoordinator
    let optical: OpticalFlowPlayerController
    var compact: Bool = false
    var onSelectPreset: () -> Void = {}

    @State private var sourceFPS: Double = 0
    @State private var effectiveTargetFPS: OpticalFlowTargetFPS = .x2
    @State private var interpolationMode: InterpolationMode = .vtOpticalFlow
    @State private var requestedTargetFPS: OpticalFlowTargetFPS = .x2
    @State private var hasCurrentURL: Bool = false

    var body: some View {
        let presets = OpticalFlowTargetFPS.smartPresets(forSourceFPS: sourceFPS)
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: compact ? 8 : 10) {
                ForEach(presets) { preset in
                    let isSelected: Bool = {
                        if let target = preset.target {
                            return interpolationMode == .vtOpticalFlow && requestedTargetFPS == target
                        }
                        return interpolationMode == .off
                    }()
                    let isEffectiveLower = isSelected
                        && preset.target != nil
                        && hasCurrentURL
                        && effectiveTargetFPS != preset.target
                    let titleText = isEffectiveLower
                        ? "\(preset.primaryTitle)→\(Int(effectiveTargetFPS.effectiveTargetFPS(sourceFPS: sourceFPS).rounded()))"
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
            }
            .padding(.vertical, 2)
        }
        .onAppear {
            sourceFPS = optical.sourceFPS
            effectiveTargetFPS = optical.effectiveTargetFPS
            interpolationMode = coordinator.interpolationMode
            requestedTargetFPS = coordinator.opticalFlowTargetFPS
            hasCurrentURL = coordinator.currentURL != nil
        }
        .onReceive(optical.$sourceFPS.removeDuplicates()) { sourceFPS = $0 }
        .onReceive(optical.$effectiveTargetFPS.removeDuplicates()) { effectiveTargetFPS = $0 }
        .onReceive(coordinator.$interpolationMode.removeDuplicates()) { interpolationMode = $0 }
        .onReceive(coordinator.$opticalFlowTargetFPS.removeDuplicates()) { requestedTargetFPS = $0 }
        .onReceive(coordinator.$currentURL.map { $0 != nil }.removeDuplicates()) { hasCurrentURL = $0 }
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
    let coordinator: PlayerCoordinator
    let optical: OpticalFlowPlayerController
    var compact: Bool = false
    var showPresets: Bool = true

    @State private var activePreset: VideoEnhancementPreset = .off
    @State private var activeStrength: VideoEnhancementStrength = .standard
    @State private var compareMode: VideoEnhancementCompareMode = .off
    @State private var hasCurrentURL: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 8 : 10) {
            if showPresets {
                ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: compact ? 8 : 10) {
                    ForEach(VideoEnhancementPreset.allCases) { preset in
                        let isSelected = (activePreset == preset)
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
            }

            if activePreset != .off {
                HStack(spacing: 8) {
                    HStack(spacing: 4) {
                        ForEach(VideoEnhancementStrength.allCases) { strength in
                            let selected = (activeStrength == strength)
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

                    if hasCurrentURL {
                        HStack(spacing: 6) {
                            let isSplit = (compareMode == .split)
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

                            let isOriginal = (compareMode == .original)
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
        .onAppear {
            activePreset = coordinator.videoEnhancementPreset
            activeStrength = coordinator.videoEnhancementStrength
            compareMode = coordinator.qualityCompareMode
            hasCurrentURL = coordinator.currentURL != nil
        }
        .onReceive(coordinator.$videoEnhancementPreset.removeDuplicates()) { activePreset = $0 }
        .onReceive(coordinator.$videoEnhancementStrength.removeDuplicates()) { activeStrength = $0 }
        .onReceive(coordinator.$qualityCompareMode.removeDuplicates()) { compareMode = $0 }
        .onReceive(coordinator.$currentURL.map { $0 != nil }.removeDuplicates()) { hasCurrentURL = $0 }
    }
}
