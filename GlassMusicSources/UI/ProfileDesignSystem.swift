import SwiftUI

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
