import SwiftUI
import UIKit

// MARK: - Progressive Top Edge Gradient & Variable Blur Veil (iOS 26 Liquid Glass Parity)

/// Adaptive surface tone for the top progressive blur + eased color scrim veil.
/// Mirrors the seamless dark/light top dissolve where scrolled content melts smoothly
/// behind the status bar and floating glass toolbar controls with zero hard horizontal seam.
enum ProgressiveEdgeTone: Sendable {
    /// Standard page background (`Color(.systemBackground)` — crisp white in light, pure black in dark).
    case systemBackground
    /// Grouped settings/form background (`Color(.systemGroupedBackground)`).
    case groupedBackground
    /// Immersive detail/hero canvas with dynamic artwork-extracted background color.
    case immersive(Color, isDark: Bool)
    /// Dark translucent veil for full-screen player / queue overlays.
    case darkScrim

    func resolvedColor(for colorScheme: ColorScheme) -> Color {
        switch self {
        case .systemBackground:
            return Color(.systemBackground)
        case .groupedBackground:
            return Color(.systemGroupedBackground)
        case .immersive(let color, _):
            return color
        case .darkScrim:
            return .black
        }
    }

    func effectiveIsDark(for colorScheme: ColorScheme) -> Bool {
        switch self {
        case .systemBackground, .groupedBackground:
            return colorScheme == .dark
        case .immersive(_, let isDark):
            return isDark
        case .darkScrim:
            return true
        }
    }
}

/// Pure, testable mathematical curve for non-linear multi-stop progressive edge fades.
/// Using a cubic ease-out curve eliminates Mach-band horizontal seams at the bottom of the veil.
enum ProgressiveEdgeCurve {
    struct Stop: Equatable, Sendable {
        let location: CGFloat
        let opacity: Double
    }

    /// Multi-stop background color scrim curve from top edge (0.0) to full transparency (1.0).
    nonisolated static func scrimStops(isDark: Bool, isImmersiveHero: Bool = false) -> [Stop] {
        if isImmersiveHero {
            let peak = isDark ? 0.78 : 0.72
            return [
                Stop(location: 0.00, opacity: peak),
                Stop(location: 0.30, opacity: peak * 0.84),
                Stop(location: 0.54, opacity: peak * 0.54),
                Stop(location: 0.74, opacity: peak * 0.24),
                Stop(location: 0.90, opacity: peak * 0.06),
                Stop(location: 1.00, opacity: 0.00),
            ]
        }
        let peak = isDark ? 0.96 : 0.94
        return [
            Stop(location: 0.00, opacity: peak),
            Stop(location: 0.34, opacity: isDark ? 0.88 : 0.84),
            Stop(location: 0.56, opacity: isDark ? 0.68 : 0.60),
            Stop(location: 0.74, opacity: isDark ? 0.34 : 0.28),
            Stop(location: 0.89, opacity: isDark ? 0.10 : 0.08),
            Stop(location: 1.00, opacity: 0.00),
        ]
    }

    /// Multi-stop alpha mask applied to `.ultraThinMaterial` to simulate progressive variable blur
    /// (strongest under status bar & title, smoothly tapering to zero with no hard edge).
    nonisolated static func blurMaskStops(isImmersiveHero: Bool = false) -> [Stop] {
        if isImmersiveHero {
            return [
                Stop(location: 0.00, opacity: 0.92),
                Stop(location: 0.34, opacity: 0.78),
                Stop(location: 0.60, opacity: 0.42),
                Stop(location: 0.82, opacity: 0.12),
                Stop(location: 1.00, opacity: 0.00),
            ]
        }
        return [
            Stop(location: 0.00, opacity: 1.00),
            Stop(location: 0.36, opacity: 0.92),
            Stop(location: 0.60, opacity: 0.58),
            Stop(location: 0.80, opacity: 0.20),
            Stop(location: 0.93, opacity: 0.04),
            Stop(location: 1.00, opacity: 0.00),
        ]
    }

    /// Smooth top & bottom fade mask stops for scrollable lyrics & queue lists.
    nonisolated static func verticalScrollMaskStops(
        topFadeFraction: CGFloat = 0.11,
        bottomFadeFraction: CGFloat = 0.16
    ) -> [Stop] {
        let top = max(0.02, min(topFadeFraction, 0.28))
        let bottom = max(0.02, min(bottomFadeFraction, 0.30))
        return [
            Stop(location: 0.00, opacity: 0.00),
            Stop(location: top * 0.35, opacity: 0.22),
            Stop(location: top * 0.70, opacity: 0.72),
            Stop(location: top, opacity: 1.00),
            Stop(location: 1.00 - bottom, opacity: 1.00),
            Stop(location: 1.00 - bottom * 0.65, opacity: 0.70),
            Stop(location: 1.00 - bottom * 0.30, opacity: 0.20),
            Stop(location: 1.00, opacity: 0.00),
        ]
    }

    /// Computes total veil height from top of screen down past the navigation bar with a feathered tail.
    nonisolated static func resolvedTopVeilHeight(
        safeAreaTop: CGFloat,
        hardwareStatusBarTop: CGFloat,
        extraTail: CGFloat,
        includesNavBarInSafeArea: Bool
    ) -> CGFloat {
        let baseTop: CGFloat
        if includesNavBarInSafeArea {
            baseTop = max(safeAreaTop, hardwareStatusBarTop + 44)
        } else {
            baseTop = max(safeAreaTop, hardwareStatusBarTop) + 44
        }
        return max(76, baseTop + extraTail)
    }
}

/// GPU-composited progressive top blur + eased multi-stop background color gradient veil.
struct ProgressiveTopEdgeBackdrop: View {
    let tone: ProgressiveEdgeTone
    var isImmersiveHero: Bool = false

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isDark = tone.effectiveIsDark(for: colorScheme)
        let baseColor = tone.resolvedColor(for: colorScheme)
        let scrimStops = ProgressiveEdgeCurve.scrimStops(isDark: isDark, isImmersiveHero: isImmersiveHero)
        let blurStops = ProgressiveEdgeCurve.blurMaskStops(isImmersiveHero: isImmersiveHero)

        ZStack {
            // Layer 1: Progressive variable-style blur (ultraThinMaterial feathered by cubic alpha mask)
            Rectangle()
                .fill(.ultraThinMaterial)
                .mask {
                    LinearGradient(
                        stops: blurStops.map { Gradient.Stop(color: Color.black.opacity($0.opacity), location: $0.location) },
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }

            // Layer 2: Multi-stop eased background scrim matching the canvas tone
            LinearGradient(
                stops: scrimStops.map { Gradient.Stop(color: baseColor.opacity($0.opacity), location: $0.location) },
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Subtle feathered dissolve veil placed directly beneath a pinned header (such as SearchView's persistent search bar)
/// so scrolling content never clips against a sharp horizontal bar edge.
struct ProgressiveHeaderSeamFade: View {
    var color: Color = Color(.systemBackground)
    var height: CGFloat = 20

    var body: some View {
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

private struct ProgressiveTopEdgeFadeModifier: ViewModifier {
    let tone: ProgressiveEdgeTone
    let extraTail: CGFloat
    let isImmersiveHero: Bool
    let hideSystemEdgeEffect: Bool

    private static var hardwareStatusBarTop: CGFloat {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
            ?? scenes.first?.windows.first
        return window?.safeAreaInsets.top ?? 54
    }

    func body(content: Content) -> some View {
        baseContent(content)
            .overlay(alignment: .top) {
                GeometryReader { geo in
                    let veilHeight = ProgressiveEdgeCurve.resolvedTopVeilHeight(
                        safeAreaTop: geo.safeAreaInsets.top,
                        hardwareStatusBarTop: Self.hardwareStatusBarTop,
                        extraTail: extraTail,
                        includesNavBarInSafeArea: !isImmersiveHero
                    )
                    ProgressiveTopEdgeBackdrop(tone: tone, isImmersiveHero: isImmersiveHero)
                        .frame(width: geo.size.width, height: veilHeight)
                        .ignoresSafeArea(edges: .top)
                }
                .allowsHitTesting(false)
            }
    }

    @ViewBuilder
    private func baseContent(_ content: Content) -> some View {
        if hideSystemEdgeEffect {
            content
                .toolbarBackground(.hidden, for: .navigationBar)
                .scrollEdgeEffectHidden(true, for: .top)
        } else {
            content
                .scrollEdgeEffectStyle(.soft, for: .top)
        }
    }
}

extension View {
    /// Applies the unified iOS 26 progressive top blur + eased multi-stop gradient veil,
    /// eliminating harsh horizontal navigation bar seams across all GlassMusic modules.
    func progressiveTopEdgeFade(
        _ tone: ProgressiveEdgeTone = .systemBackground,
        extraTail: CGFloat = 22,
        isImmersiveHero: Bool = false,
        hideSystemEdgeEffect: Bool = true
    ) -> some View {
        modifier(
            ProgressiveTopEdgeFadeModifier(
                tone: tone,
                extraTail: extraTail,
                isImmersiveHero: isImmersiveHero,
                hideSystemEdgeEffect: hideSystemEdgeEffect
            )
        )
    }

    /// Applies a smooth cubic-eased vertical dissolve mask to scrolling lists (Lyrics, Queue).
    func progressiveVerticalScrollMask(
        topFraction: CGFloat = 0.11,
        bottomFraction: CGFloat = 0.16
    ) -> some View {
        let stops = ProgressiveEdgeCurve.verticalScrollMaskStops(
            topFadeFraction: topFraction,
            bottomFadeFraction: bottomFraction
        )
        return mask(
            LinearGradient(
                stops: stops.map { Gradient.Stop(color: Color.black.opacity($0.opacity), location: $0.location) },
                startPoint: .top,
                endPoint: .bottom
            )
        )
    }
}
