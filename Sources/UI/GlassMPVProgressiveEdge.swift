import SwiftUI
import UIKit

// MARK: - GlassMPV Progressive Top Edge Blur & Non-Linear Gradient Veil

enum GlassMPVProgressiveEdgeCurve {
    struct Stop: Equatable, Sendable {
        let location: CGFloat
        let opacity: Double
    }

    nonisolated static func topScrimStops(isDark: Bool) -> [Stop] {
        [
            Stop(location: 0.00, opacity: isDark ? 0.96 : 0.94),
            Stop(location: 0.34, opacity: isDark ? 0.88 : 0.84),
            Stop(location: 0.56, opacity: isDark ? 0.68 : 0.60),
            Stop(location: 0.74, opacity: isDark ? 0.34 : 0.28),
            Stop(location: 0.89, opacity: isDark ? 0.10 : 0.08),
            Stop(location: 1.00, opacity: 0.00),
        ]
    }

    nonisolated static func hudEdgeStops(peakOpacity: Double) -> [Stop] {
        [
            Stop(location: 0.00, opacity: peakOpacity),
            Stop(location: 0.28, opacity: peakOpacity * 0.78),
            Stop(location: 0.54, opacity: peakOpacity * 0.44),
            Stop(location: 0.76, opacity: peakOpacity * 0.16),
            Stop(location: 0.92, opacity: peakOpacity * 0.04),
            Stop(location: 1.00, opacity: 0.00),
        ]
    }
}

private struct GlassMPVProgressiveTopEdgeModifier: ViewModifier {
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
        let stops = GlassMPVProgressiveEdgeCurve.topScrimStops(isDark: isDark)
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
                            stops: stops.map { .init(color: baseColor.opacity($0.opacity), location: $0.location) },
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

extension View {
    func glassMPVProgressiveTopEdgeFade(
        baseColor: Color = Color(.systemBackground),
        extraTail: CGFloat = 20
    ) -> some View {
        modifier(GlassMPVProgressiveTopEdgeModifier(baseColor: baseColor, extraTail: extraTail))
    }
}
