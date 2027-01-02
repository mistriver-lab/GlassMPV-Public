import SwiftUI
import UIKit

public enum GlassReadPalette {
    /// 朱砂珊瑚主色（温暖、高辨识度，不刺眼）
    public static let accent = Color(red: 0.93, green: 0.36, blue: 0.22)
    public static let accentSoft = Color(red: 0.93, green: 0.36, blue: 0.22).opacity(0.12)
    /// 暖金徽章色
    public static let gold = Color(red: 0.88, green: 0.64, blue: 0.22)
    /// 翡翠状态色
    public static let emerald = Color(red: 0.16, green: 0.68, blue: 0.45)

    /// 温润纸感页面底色（亮色暖白、暗色深墨）
    public static let pageBackground = Color(UIColor { traits in
        if traits.userInterfaceStyle == .dark {
            return UIColor(red: 0.07, green: 0.07, blue: 0.08, alpha: 1)
        }
        return UIColor(red: 0.965, green: 0.960, blue: 0.949, alpha: 1)
    })

    /// 卡片表面色
    public static let cardSurface = Color(UIColor { traits in
        if traits.userInterfaceStyle == .dark {
            return UIColor(red: 0.125, green: 0.125, blue: 0.138, alpha: 1)
        }
        return UIColor(red: 1.0, green: 0.998, blue: 0.992, alpha: 1)
    })

    /// 次级胶囊/控件底色
    public static let subtleFill = Color(UIColor { traits in
        if traits.userInterfaceStyle == .dark {
            return UIColor(white: 1.0, alpha: 0.08)
        }
        return UIColor(red: 0.93, green: 0.92, blue: 0.90, alpha: 0.85)
    })

    /// 极细卡片描边
    public static let hairlineBorder = Color(UIColor { traits in
        if traits.userInterfaceStyle == .dark {
            return UIColor(white: 1.0, alpha: 0.10)
        }
        return UIColor(red: 0.20, green: 0.16, blue: 0.12, alpha: 0.07)
    })

    /// 柔和卡片投影
    public static let cardShadow = Color.black.opacity(0.06)

    public static let heroGradient = LinearGradient(
        colors: [
            Color(red: 0.95, green: 0.40, blue: 0.24),
            Color(red: 0.85, green: 0.28, blue: 0.20)
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
}

@MainActor
public enum GlassHaptics {
    public static func light() {
        let gen = UIImpactFeedbackGenerator(style: .light)
        gen.impactOccurred()
    }

    public static func selection() {
        let gen = UISelectionFeedbackGenerator()
        gen.selectionChanged()
    }

    public static func success() {
        let gen = UINotificationFeedbackGenerator()
        gen.notificationOccurred(.success)
    }
}

public struct GlassReadPressButtonStyle: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1.0)
            .opacity(configuration.isPressed ? 0.84 : 1.0)
            .animation(.snappy(duration: 0.18), value: configuration.isPressed)
    }
}

public struct GlassReadEdgeScrim: View {
    public enum Edge {
        case top
        case bottom
    }

    public let color: Color
    public let edge: Edge
    public let height: CGFloat

    public init(color: Color, edge: Edge, height: CGFloat) {
        self.color = color
        self.edge = edge
        self.height = height
    }

    public var body: some View {
        LinearGradient(
            stops: [
                .init(color: color.opacity(0.76), location: 0.00),
                .init(color: color.opacity(0.42), location: 0.48),
                .init(color: color.opacity(0.12), location: 0.78),
                .init(color: color.opacity(0.00), location: 1.00),
            ],
            startPoint: edge == .top ? .top : .bottom,
            endPoint: edge == .top ? .bottom : .top
        )
        .frame(height: height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

public struct GlassCardModifier: ViewModifier {
    public var cornerRadius: CGFloat = 16
    public var padding: CGFloat = 14

    public func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(GlassReadPalette.cardSurface)
                    .overlay(
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .strokeBorder(GlassReadPalette.hairlineBorder, lineWidth: 0.75)
                    )
                    .shadow(color: GlassReadPalette.cardShadow, radius: 10, x: 0, y: 4)
            )
    }
}

public extension View {
    func glassCard(cornerRadius: CGFloat = 16, padding: CGFloat = 14) -> some View {
        modifier(GlassCardModifier(cornerRadius: cornerRadius, padding: padding))
    }

    /// iOS 26 native Liquid Glass surface helper for GlassRead floating HUD & overlays.
    @ViewBuilder
    func glassReadLiquidSurface<S: Shape>(
        in shape: S,
        interactive: Bool = false,
        tint: Color? = nil
    ) -> some View {
        if let tint {
            self.glassEffect(
                interactive ? .regular.tint(tint).interactive() : .regular.tint(tint),
                in: shape
            )
        } else {
            self.glassEffect(
                interactive ? .regular.interactive() : .regular,
                in: shape
            )
        }
    }

    /// Unified iOS 26 progressive top blur + cubic-eased background gradient veil (matching GlassMusic).
    func glassReadProgressiveTopEdgeFade(
        baseColor: Color = GlassReadPalette.pageBackground,
        extraTail: CGFloat = 20
    ) -> some View {
        modifier(GlassReadProgressiveTopEdgeFadeModifier(baseColor: baseColor, extraTail: extraTail))
    }
}

public struct GlassReadHeaderSeamFade: View {
    public var color: Color = GlassReadPalette.pageBackground
    public var height: CGFloat = 18

    public init(color: Color = GlassReadPalette.pageBackground, height: CGFloat = 18) {
        self.color = color
        self.height = height
    }

    public var body: some View {
        LinearGradient(
            stops: [
                .init(color: color.opacity(0.92), location: 0.00),
                .init(color: color.opacity(0.56), location: 0.38),
                .init(color: color.opacity(0.18), location: 0.72),
                .init(color: color.opacity(0.00), location: 1.00),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .frame(height: height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct GlassReadProgressiveTopEdgeFadeModifier: ViewModifier {
    let baseColor: Color
    let extraTail: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    private static var hardwareStatusBarTop: CGFloat {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
            ?? scenes.first?.windows.first
        return window?.safeAreaInsets.top ?? 54
    }

    func body(content: Content) -> some View {
        let isDark = colorScheme == .dark
        content
            .toolbarBackground(.hidden, for: .navigationBar)
            .scrollEdgeEffectHidden(true, for: .top)
            .overlay(alignment: .top) {
                GeometryReader { geo in
                    let veilHeight = max(76, max(geo.safeAreaInsets.top, Self.hardwareStatusBarTop + 44) + extraTail)
                    ZStack {
                        Rectangle()
                            .fill(.ultraThinMaterial)
                            .mask {
                                LinearGradient(
                                    stops: [
                                        .init(color: .black.opacity(1.00), location: 0.00),
                                        .init(color: .black.opacity(0.92), location: 0.36),
                                        .init(color: .black.opacity(0.58), location: 0.60),
                                        .init(color: .black.opacity(0.20), location: 0.80),
                                        .init(color: .black.opacity(0.04), location: 0.93),
                                        .init(color: .black.opacity(0.00), location: 1.00),
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            }
                        LinearGradient(
                            stops: [
                                .init(color: baseColor.opacity(isDark ? 0.96 : 0.94), location: 0.00),
                                .init(color: baseColor.opacity(isDark ? 0.88 : 0.84), location: 0.34),
                                .init(color: baseColor.opacity(isDark ? 0.68 : 0.60), location: 0.56),
                                .init(color: baseColor.opacity(isDark ? 0.34 : 0.28), location: 0.74),
                                .init(color: baseColor.opacity(isDark ? 0.10 : 0.08), location: 0.89),
                                .init(color: baseColor.opacity(0.00), location: 1.00),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    }
                    .frame(width: geo.size.width, height: veilHeight)
                    .ignoresSafeArea(edges: .top)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
    }
}

public struct GlassIconBadge: View {
    public let systemName: String
    public let color: Color
    public var size: CGFloat = 30

    public init(systemName: String, color: Color, size: CGFloat = 30) {
        self.systemName = systemName
        self.color = color
        self.size = size
    }

    public var body: some View {
        Image(systemName: systemName)
            .font(.system(size: size * 0.48, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(
                RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                    .fill(color.gradient)
            )
    }
}

public struct GlassEmptyStateView: View {
    public let symbol: String
    public let title: String
    public let subtitle: String
    public var actionTitle: String? = nil
    public var onAction: (() -> Void)? = nil

    public init(
        symbol: String,
        title: String,
        subtitle: String,
        actionTitle: String? = nil,
        onAction: (() -> Void)? = nil
    ) {
        self.symbol = symbol
        self.title = title
        self.subtitle = subtitle
        self.actionTitle = actionTitle
        self.onAction = onAction
    }

    public var body: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(GlassReadPalette.accentSoft)
                    .frame(width: 76, height: 76)
                Image(systemName: symbol)
                    .font(.system(size: 32, weight: .medium))
                    .foregroundStyle(GlassReadPalette.accent)
            }
            Text(title)
                .font(.headline)
                .foregroundStyle(.primary)
            Text(subtitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
                .padding(.horizontal, 28)

            if let actionTitle, let onAction {
                Button(action: onAction) {
                    Text(actionTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 22)
                        .padding(.vertical, 10)
                        .background(GlassReadPalette.heroGradient, in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
    }
}
