import SwiftUI
import UIKit

// MARK: - App Appearance & User-Selectable Accent Color (iOS 26 Light-First Monochrome Default)

enum AppColorSchemeMode: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return String(localized: "跟随系统")
        case .light: return String(localized: "浅色（白天）")
        case .dark: return String(localized: "深色（夜间）")
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

enum AppAccentPreset: String, CaseIterable, Identifiable {
    case monochrome
    case xiaomanCaramel
    case systemBlue
    case applePink
    case emerald
    case amber

    var id: String { rawValue }

    var title: String {
        switch self {
        case .monochrome: return String(localized: "系统黑白（默认）")
        case .xiaomanCaramel: return String(localized: "小满 · 焦糖奶油")
        case .systemBlue: return String(localized: "系统蓝")
        case .applePink: return String(localized: "经典粉红")
        case .emerald: return String(localized: "翡翠绿")
        case .amber: return String(localized: "琥珀橙")
        }
    }

    var dynamicUIColor: UIColor {
        switch self {
        case .monochrome:
            return UIColor { traits in
                traits.userInterfaceStyle == .dark ? .white : .black
            }
        case .xiaomanCaramel:
            return UIColor { traits in
                traits.userInterfaceStyle == .dark
                    ? UIColor(red: 0.878, green: 0.651, blue: 0.424, alpha: 1.0)
                    : UIColor(red: 0.698, green: 0.451, blue: 0.235, alpha: 1.0)
            }
        case .systemBlue:
            return .systemBlue
        case .applePink:
            return UIColor(red: 0.98, green: 0.18, blue: 0.28, alpha: 1.0)
        case .emerald:
            return UIColor(red: 0.11, green: 0.72, blue: 0.34, alpha: 1.0)
        case .amber:
            return UIColor(red: 0.96, green: 0.58, blue: 0.08, alpha: 1.0)
        }
    }

    var contrastUIColor: UIColor {
        switch self {
        case .monochrome:
            return UIColor { traits in
                traits.userInterfaceStyle == .dark ? .black : .white
            }
        case .xiaomanCaramel:
            return UIColor { traits in
                traits.userInterfaceStyle == .dark
                    ? UIColor(red: 0.145, green: 0.106, blue: 0.082, alpha: 1.0)
                    : .white
            }
        case .systemBlue, .applePink, .emerald, .amber:
            return .white
        }
    }

    var previewColor: Color {
        Color(uiColor: dynamicUIColor)
    }
}

@MainActor
final class AppAppearanceStore: ObservableObject {
    static let shared = AppAppearanceStore()
    nonisolated static let colorSchemeKey = "GlassMusic.appearance.colorSchemeMode"
    nonisolated static let accentPresetKey = "GlassMusic.appearance.accentPreset"

    @Published var colorSchemeMode: AppColorSchemeMode {
        didSet {
            UserDefaults.standard.set(colorSchemeMode.rawValue, forKey: Self.colorSchemeKey)
        }
    }

    @Published var accentPreset: AppAccentPreset {
        didSet {
            UserDefaults.standard.set(accentPreset.rawValue, forKey: Self.accentPresetKey)
        }
    }

    private init() {
        let savedScheme = UserDefaults.standard.string(forKey: Self.colorSchemeKey)
        self.colorSchemeMode = savedScheme.flatMap(AppColorSchemeMode.init(rawValue:)) ?? .system

        let savedAccent = UserDefaults.standard.string(forKey: Self.accentPresetKey)
        self.accentPreset = savedAccent.flatMap(AppAccentPreset.init(rawValue:)) ?? .monochrome
    }

    var preferredColorScheme: ColorScheme? {
        colorSchemeMode.colorScheme
    }

    var accentColor: Color {
        Color(uiColor: accentPreset.dynamicUIColor)
    }

    var contrastColor: Color {
        Color(uiColor: accentPreset.contrastUIColor)
    }

    nonisolated static var activePreset: AppAccentPreset {
        let raw = UserDefaults.standard.string(forKey: accentPresetKey)
        return raw.flatMap(AppAccentPreset.init(rawValue:)) ?? .monochrome
    }

    nonisolated static var dynamicAccentColor: Color {
        Color(uiColor: UIColor { traits in
            activePreset.dynamicUIColor.resolvedColor(with: traits)
        })
    }

    nonisolated static var dynamicContrastOnAccent: Color {
        Color(uiColor: UIColor { traits in
            activePreset.contrastUIColor.resolvedColor(with: traits)
        })
    }
}

/// iOS 26 Apple Music-style grouped card appearance & accent picker page.
struct AppearanceSettingsView: View {
    @ObservedObject private var appearance = AppAppearanceStore.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                ProfileModuleSection(title: "外观模式", trailingNote: "白天默认浅色白色") {
                    ForEach(Array(AppColorSchemeMode.allCases.enumerated()), id: \.element.id) { idx, mode in
                        if idx > 0 {
                            Divider().opacity(0.45).padding(.leading, 16)
                        }
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                                appearance.colorSchemeMode = mode
                            }
                        } label: {
                            HStack {
                                Text(mode.title)
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                Spacer()
                                if appearance.colorSchemeMode == mode {
                                    Image(systemName: "checkmark")
                                        .font(.subheadline.weight(.bold))
                                        .foregroundStyle(appearance.accentColor)
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 13)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }

                ProfileModuleSection(title: "强调色", trailingNote: "默认系统黑白风") {
                    ForEach(Array(AppAccentPreset.allCases.enumerated()), id: \.element.id) { idx, preset in
                        if idx > 0 {
                            Divider().opacity(0.45).padding(.leading, 54)
                        }
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                                appearance.accentPreset = preset
                            }
                        } label: {
                            HStack(spacing: 14) {
                                Circle()
                                    .fill(preset.previewColor)
                                    .frame(width: 24, height: 24)
                                    .overlay(
                                        Circle()
                                            .strokeBorder(Color.primary.opacity(0.18), lineWidth: 1)
                                    )
                                Text(preset.title)
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                Spacer()
                                if appearance.accentPreset == preset {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.title3)
                                        .foregroundStyle(preset.previewColor)
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }

                Text("主界面在白天自动呈现 Apple Music 浅色白色卡片与液态玻璃效果；全屏播放器始终保持封面取色沉浸深色流光。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 110)
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .navigationTitle("外观与强调色")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Unified iOS 26 Liquid Glass Profile & Settings Design System

/// Consistent 34x34 tinted glass icon container replacing legacy solid colored squares.
struct ProfileIconBadge: View {
    let systemName: String
    let tint: Color
    var size: CGFloat = 34

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.29, style: .continuous)
                .fill(tint.opacity(0.16))
                .overlay(
                    RoundedRectangle(cornerRadius: size * 0.29, style: .continuous)
                        .strokeBorder(tint.opacity(0.28), lineWidth: 0.6)
                )
            Image(systemName: systemName)
                .font(.system(size: size * 0.45, weight: .semibold))
                .foregroundStyle(tint)
        }
        .frame(width: size, height: size)
    }
}

/// Compact pill badge used uniformly across profile cards, module rows, and sub-pages.
struct ProfileStatusPill: View {
    let text: String
    var tint: Color = .secondary

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(tint.opacity(0.14), in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(tint.opacity(0.22), lineWidth: 0.5)
            )
            .lineLimit(1)
    }
}

/// Unified Liquid Glass grouped card container for Profile / Settings modules.
struct ProfileModuleSection<Content: View>: View {
    let title: String
    var trailingNote: String? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .textCase(nil)
                Spacer()
                if let trailingNote, !trailingNote.isEmpty {
                    Text(trailingNote)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 6)

            VStack(spacing: 0) {
                content()
            }
            .liquidGlassCard(cornerRadius: 22)
        }
    }
}

/// Subtle inset divider aligned with `ProfileModuleRow` text column.
struct ProfileRowDivider: View {
    var body: some View {
        Divider()
            .opacity(0.45)
            .padding(.leading, 62)
    }
}

/// Unified module row used inside `ProfileModuleSection` for both NavigationLinks and sheet-triggering Buttons.
struct ProfileModuleRow: View {
    let icon: String
    let tint: Color
    let title: String
    let subtitle: String
    var badgeText: String? = nil
    var badgeTint: Color = .secondary
    var showsChevron: Bool = true

    var body: some View {
        HStack(spacing: 14) {
            ProfileIconBadge(systemName: icon, tint: tint)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            if let badgeText, !badgeText.isEmpty {
                ProfileStatusPill(text: badgeText, tint: badgeTint)
            }

            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
        .contentShape(Rectangle())
    }
}

/// Metric chip displayed in the 3-column summary strip inside the Profile Hero Card.
struct ProfileMetricChip: View {
    let label: String
    let value: String
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(value)
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(tint.opacity(0.18), lineWidth: 0.5)
        )
    }
}
