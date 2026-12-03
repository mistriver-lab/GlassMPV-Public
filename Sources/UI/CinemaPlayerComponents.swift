import SwiftUI
import UIKit

@MainActor
enum PlayerHaptics {
    static func light() {
        let generator = UIImpactFeedbackGenerator(style: .light)
        generator.prepare()
        generator.impactOccurred(intensity: 0.7)
    }

    static func selection() {
        let generator = UISelectionFeedbackGenerator()
        generator.prepare()
        generator.selectionChanged()
    }
}

/// 电影感交互式进度条：支持真实缓冲进度显示、平滑触控扩展与悬浮预览时间气泡
struct CinemaScrubBar: View {
    let currentTime: Double
    let bufferedTime: Double
    let duration: Double
    let onScrubChanged: (Double) -> Void
    let onScrubEnded: (Double) -> Void

    @State private var isDragging: Bool = false
    @State private var dragTargetSeconds: Double = 0
    @State private var dragStartSeconds: Double = 0

    var body: some View {
        let safeDuration = max(duration.isFinite ? duration : 0, 1.0)
        let activeSeconds = isDragging ? dragTargetSeconds : currentTime
        let playedFraction = min(1.0, max(0.0, activeSeconds / safeDuration))
        let bufferedFraction = min(1.0, max(playedFraction, bufferedTime / safeDuration))

        GeometryReader { geo in
            let width = max(geo.size.width, 1.0)
            let trackHeight: CGFloat = isDragging ? 7.5 : 4.2
            let thumbSize: CGFloat = isDragging ? 15.0 : 10.0
            let thumbX = playedFraction * width
            let playedWidth = width * playedFraction
            let rawBufferedWidth = width * bufferedFraction
            let bufferedWidth: CGFloat = (bufferedTime > activeSeconds + 0.5 && playedFraction < 0.995)
                ? min(width, max(rawBufferedWidth, playedWidth + thumbSize * 0.5 + 4))
                : max(trackHeight, rawBufferedWidth)
            let bubbleHalfWidth: CGFloat = 58
            let clampedBubbleX = min(max(thumbX, bubbleHalfWidth), max(bubbleHalfWidth, width - bubbleHalfWidth))

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.20))
                    .frame(height: trackHeight)

                if bufferedFraction > 0.002 {
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [Color.white.opacity(0.46), Color.cyan.opacity(0.44)],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: bufferedWidth, height: trackHeight)
                        .animation(.linear(duration: 0.22), value: bufferedFraction)
                }

                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [.white, Color.cyan.opacity(0.95)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: max(trackHeight, width * playedFraction), height: trackHeight)

                Circle()
                    .fill(.white)
                    .frame(width: thumbSize, height: thumbSize)
                    .shadow(color: .black.opacity(0.42), radius: 3, y: 1)
                    .offset(x: min(max(0, thumbX - thumbSize * 0.5), width - thumbSize))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            .overlay(alignment: .topLeading) {
                if isDragging && duration > 1 {
                    let delta = dragTargetSeconds - dragStartSeconds
                    scrubPreviewBubble(targetSeconds: dragTargetSeconds, deltaSeconds: delta)
                        .position(x: clampedBubbleX, y: -22)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let fraction = min(1.0, max(0.0, value.location.x / width))
                        let target = fraction * safeDuration
                        if !isDragging {
                            isDragging = true
                            dragStartSeconds = currentTime
                            PlayerHaptics.light()
                        }
                        dragTargetSeconds = target
                        onScrubChanged(target)
                    }
                    .onEnded { value in
                        let fraction = min(1.0, max(0.0, value.location.x / width))
                        let target = fraction * safeDuration
                        isDragging = false
                        dragTargetSeconds = target
                        PlayerHaptics.light()
                        onScrubEnded(target)
                    }
            )
            .animation(.easeOut(duration: 0.14), value: isDragging)
        }
        .frame(height: 26)
    }

    private func scrubPreviewBubble(targetSeconds: Double, deltaSeconds: Double) -> some View {
        HStack(spacing: 5) {
            Text(WatchHistoryEntry.formatClock(targetSeconds))
                .font(.caption.monospacedDigit().weight(.bold))
                .foregroundStyle(.white)
            if abs(deltaSeconds) >= 1.0 {
                let sign = deltaSeconds >= 0 ? "+" : "-"
                Text("\(sign)\(WatchHistoryEntry.formatClock(abs(deltaSeconds)))")
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(deltaSeconds >= 0 ? Color.cyan : Color.orange)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
            Capsule()
                .fill(Color.black.opacity(0.84))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.22), lineWidth: 0.8))
        )
        .shadow(color: .black.opacity(0.4), radius: 6, y: 2)
    }
}

/// 全屏顶栏系统时钟与电量微状态胶囊（横屏观影不打扰且无需下拉控制中心）
struct PlayerSystemStatusPill: View {
    @State private var batteryLevel: Float = UIDevice.current.batteryLevel
    @State private var batteryState: UIDevice.BatteryState = UIDevice.current.batteryState

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            HStack(spacing: 6) {
                Text(Self.clockFormatter.string(from: context.date))
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.white.opacity(0.88))

                if batteryLevel >= 0 {
                    HStack(spacing: 3) {
                        Image(systemName: batteryIconName)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(batteryTint)
                        Text("\(Int((batteryLevel * 100).rounded()))%")
                            .font(.system(size: 10, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.78))
                    }
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(
                Capsule()
                    .fill(Color.black.opacity(0.40))
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.7))
            )
        }
        .onAppear {
            UIDevice.current.isBatteryMonitoringEnabled = true
            batteryLevel = UIDevice.current.batteryLevel
            batteryState = UIDevice.current.batteryState
        }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryLevelDidChangeNotification)) { _ in
            batteryLevel = UIDevice.current.batteryLevel
        }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryStateDidChangeNotification)) { _ in
            batteryState = UIDevice.current.batteryState
        }
    }

    private var batteryIconName: String {
        if batteryState == .charging || batteryState == .full {
            return "battery.100percent.bolt"
        }
        switch batteryLevel {
        case 0.85...: return "battery.100percent"
        case 0.60..<0.85: return "battery.75percent"
        case 0.35..<0.60: return "battery.50percent"
        case 0.15..<0.35: return "battery.25percent"
        default: return "battery.0percent"
        }
    }

    private var batteryTint: Color {
        if batteryState == .charging || batteryState == .full {
            return .green
        }
        return batteryLevel < 0.20 ? .red : .white.opacity(0.86)
    }

    private static let clockFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm"
        return df
    }()
}

/// 播中实时缓冲与网速提示胶囊（紧凑、无压迫感、等宽数字防抖）
struct BufferingSpeedPill: View {
    let text: String

    var body: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
                .tint(.white)
            Text(text)
                .font(.caption.monospacedDigit().weight(.semibold))
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(
            Capsule()
                .fill(Color.black.opacity(0.76))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.20), lineWidth: 0.8))
        )
        .shadow(color: .black.opacity(0.35), radius: 8, y: 2)
    }
}
