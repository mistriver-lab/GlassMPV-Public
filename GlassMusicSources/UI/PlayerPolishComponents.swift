import SwiftUI

/// Seamless Apple Music–style marquee text:
/// stays static when the text fits, otherwise pauses briefly and loops smoothly with soft edge fade masks.
struct MarqueeText: View {
    let text: String
    let font: Font
    let color: Color
    var speed: Double = 32
    var spacing: CGFloat = 44
    var startDelay: Double = 1.6
    var fadeWidth: CGFloat = 14

    @State private var textWidth: CGFloat = 0
    @State private var containerWidth: CGFloat = 0
    @State private var offsetX: CGFloat = 0
    @State private var scrollTask: Task<Void, Never>?

    /// Pure decision helper: whether the text overflows the container and needs marquee scrolling.
    nonisolated static func shouldScroll(textWidth: CGFloat, containerWidth: CGFloat, tolerance: CGFloat = 2) -> Bool {
        guard textWidth > 0, containerWidth > 0 else { return false }
        return textWidth > containerWidth + tolerance
    }

    private var needsScroll: Bool {
        Self.shouldScroll(textWidth: textWidth, containerWidth: containerWidth)
    }

    var body: some View {
        GeometryReader { geo in
            let avail = geo.size.width
            ZStack(alignment: .leading) {
                if needsScroll {
                    HStack(spacing: spacing) {
                        labelText
                        labelText
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .offset(x: offsetX)
                } else {
                    labelText
                        .lineLimit(1)
                }
            }
            .frame(width: avail, alignment: .leading)
            .clipped()
            .mask {
                if needsScroll {
                    HStack(spacing: 0) {
                        LinearGradient(
                            colors: [offsetX < -1 ? .clear : .black, .black],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .frame(width: fadeWidth)
                        Color.black
                        LinearGradient(
                            colors: [.black, .clear],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .frame(width: fadeWidth)
                    }
                } else {
                    Color.black
                }
            }
            .onAppear {
                containerWidth = avail
                restartScrollIfNeeded()
            }
            .onChange(of: avail) { _, newWidth in
                containerWidth = newWidth
                restartScrollIfNeeded()
            }
        }
        .frame(height: measuredHeight)
        .background(
            labelText
                .fixedSize(horizontal: true, vertical: false)
                .hidden()
                .background(
                    GeometryReader { proxy in
                        Color.clear
                            .onAppear {
                                textWidth = proxy.size.width
                                measuredHeight = max(proxy.size.height, 20)
                                restartScrollIfNeeded()
                            }
                            .onChange(of: text) { _, _ in
                                textWidth = proxy.size.width
                                measuredHeight = max(proxy.size.height, 20)
                                restartScrollIfNeeded()
                            }
                            .onChange(of: proxy.size.width) { _, newW in
                                textWidth = newW
                                measuredHeight = max(proxy.size.height, 20)
                                restartScrollIfNeeded()
                            }
                    }
                )
        )
        .onDisappear {
            scrollTask?.cancel()
            scrollTask = nil
        }
    }

    @State private var measuredHeight: CGFloat = 24

    private var labelText: some View {
        Text(text)
            .font(font)
            .foregroundStyle(color)
            .lineLimit(1)
    }

    private func restartScrollIfNeeded() {
        scrollTask?.cancel()
        offsetX = 0
        guard needsScroll else { return }
        let travel = textWidth + spacing
        let duration = max(2.5, Double(travel) / max(speed, 10))
        scrollTask = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(startDelay * 1_000_000_000))
                guard !Task.isCancelled else { return }
                withAnimation(.linear(duration: duration)) {
                    offsetX = -travel
                }
                try? await Task.sleep(nanoseconds: UInt64((duration + 0.15) * 1_000_000_000))
                guard !Task.isCancelled else { return }
                var tx = Transaction()
                tx.disablesAnimations = true
                withTransaction(tx) {
                    offsetX = 0
                }
            }
        }
    }
}

/// Lightweight 120Hz water-ripple cover transition overlay triggered on track switches.
struct CoverRippleTransitionModifier: ViewModifier {
    let triggerID: String
    var cornerRadius: CGFloat = 16

    @State private var rippleProgress: CGFloat = 0
    @State private var rippleOpacity: Double = 0
    @State private var hasAppeared: Bool = false

    func body(content: Content) -> some View {
        content
            .overlay {
                if rippleOpacity > 0.001 {
                    ZStack {
                        Circle()
                            .strokeBorder(
                                LinearGradient(
                                    colors: [
                                        Color.white.opacity(0.45),
                                        Color.white.opacity(0.12),
                                        Color.clear,
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: max(1.5, 18 * (1 - rippleProgress))
                            )
                            .scaleEffect(0.18 + rippleProgress * 1.48)
                            .blur(radius: 2 + rippleProgress * 6)

                        Circle()
                            .strokeBorder(Color.white.opacity(0.24), lineWidth: max(1, 8 * (1 - rippleProgress)))
                            .scaleEffect(0.08 + rippleProgress * 1.22)
                            .blur(radius: 1.5 + rippleProgress * 4)
                    }
                    .opacity(rippleOpacity)
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                    .allowsHitTesting(false)
                }
            }
            .onAppear {
                hasAppeared = true
            }
            .onChange(of: triggerID) { oldValue, newValue in
                guard hasAppeared, !oldValue.isEmpty, oldValue != newValue else { return }
                var reset = Transaction()
                reset.disablesAnimations = true
                withTransaction(reset) {
                    rippleProgress = 0
                    rippleOpacity = 0.85
                }
                withAnimation(.easeOut(duration: 0.58)) {
                    rippleProgress = 1.0
                    rippleOpacity = 0.0
                }
            }
    }
}

extension View {
    func coverRippleTransition(triggerID: String, cornerRadius: CGFloat = 16) -> some View {
        modifier(CoverRippleTransitionModifier(triggerID: triggerID, cornerRadius: cornerRadius))
    }
}

/// Compact Apple Music–style circular download progress ring.
struct DownloadProgressRing: View {
    let progress: Double
    var size: CGFloat = 18
    var lineWidth: CGFloat = 2.2

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.secondary.opacity(0.25), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: min(max(progress, 0.04), 1.0))
                .stroke(Color.appleMusicPink, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.easeOut(duration: 0.18), value: progress)
        }
        .frame(width: size, height: size)
    }
}
