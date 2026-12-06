import AVFoundation
import MediaPlayer
import SwiftUI
import UIKit

enum PlayerGestureMath: Sendable {
    enum HorizontalZone: Equatable, Sendable {
        case left
        case center
        case right
    }

    static func zone(forX x: Double, inWidth width: Double) -> HorizontalZone {
        guard width > 1 else { return .center }
        let ratio = x / width
        if ratio < 0.30 { return .left }
        if ratio > 0.70 { return .right }
        return .center
    }

    static func seekDeltaSeconds(translationX: Double, viewWidth: Double, duration: Double) -> Double {
        guard viewWidth > 1 else { return 0 }
        let norm = translationX / viewWidth
        let sign: Double = norm >= 0 ? 1.0 : -1.0
        let mag = abs(norm)
        // 轻微非线性：慢滑精确微调，大跨度全屏滑动可快速跨 45s~180s
        let spanSeconds: Double
        if duration.isFinite && duration > 10 {
            spanSeconds = min(max(duration * 0.25, 45.0), 180.0)
        } else {
            spanSeconds = 60.0
        }
        let curved = pow(mag, 1.18) * spanSeconds
        return sign * curved
    }

    static func adjustedLevel(start: Double, translationY: Double, viewHeight: Double) -> Double {
        let clampedStart = min(1.0, max(0.0, start.isFinite ? start : 0.5))
        guard viewHeight > 1 else { return clampedStart }
        let delta = -translationY / max(120.0, viewHeight * 0.62)
        return min(1.0, max(0.0, clampedStart + delta))
    }

    static func pinchTargetAspectFill(scale: Double, currentFill: Bool) -> Bool? {
        guard scale.isFinite else { return nil }
        if scale >= 1.15 && !currentFill {
            return true
        }
        if scale <= 0.85 && currentFill {
            return false
        }
        return nil
    }

    static func isInVerticalEdgeDeadZone(y: Double, height: Double, topInset: Double, bottomInset: Double) -> Bool {
        guard height > 1 else { return false }
        let topGuard = max(topInset + 14.0, 30.0)
        let bottomGuard = max(bottomInset + 14.0, 28.0)
        return y < topGuard || y > (height - bottomGuard)
    }

    static func skipFeedbackSymbolName(seconds: Int, isRight: Bool) -> String {
        let step = abs(seconds)
        let prefix = isRight ? "goforward" : "gobackward"
        switch step {
        case 5, 10, 15, 30, 45, 60, 75, 90:
            return "\(prefix).\(step)"
        default:
            return prefix
        }
    }
}

enum PlayerGestureFeedbackState: Equatable {
    case none
    case skip(seconds: Int, isRight: Bool)
    case scrub(target: Double, duration: Double, delta: Double)
    case brightness(Double)
    case volume(Double)
    case zoom(isFill: Bool)
}

@MainActor
struct PlayerGestureOverlay: UIViewRepresentable {
    let isLocked: Bool
    let isGesturesEnabled: Bool
    let isDrawerOpen: Bool
    let skipIntervalSeconds: Int
    let isAspectFill: Bool
    let currentTimeProvider: @MainActor () -> Double
    let durationProvider: @MainActor () -> Double
    let onSingleTap: () -> Void
    let onTogglePlayPause: () -> Void
    let onDoubleTapSkip: (Double) -> Void
    let onHoldSpeedChanged: (Bool) -> Void
    let onScrubChanged: (Double, Double) -> Void
    let onScrubEnded: (Double) -> Void
    let onBrightnessChanged: (Double) -> Void
    let onVolumeChanged: (Double) -> Void
    let onPinchZoomChanged: (Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> GestureHostView {
        let view = GestureHostView()
        view.backgroundColor = .clear
        view.isMultipleTouchEnabled = true

        let coord = context.coordinator

        let singleTap = UITapGestureRecognizer(target: coord, action: #selector(Coordinator.handleSingleTap(_:)))
        singleTap.numberOfTapsRequired = 1
        singleTap.numberOfTouchesRequired = 1
        singleTap.delegate = coord
        coord.singleTapRef = singleTap

        let doubleTap = UITapGestureRecognizer(target: coord, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.numberOfTouchesRequired = 1
        doubleTap.delegate = coord
        coord.doubleTapRef = doubleTap

        singleTap.require(toFail: doubleTap)

        let twoFingerTap = UITapGestureRecognizer(target: coord, action: #selector(Coordinator.handleTwoFingerTap(_:)))
        twoFingerTap.numberOfTapsRequired = 1
        twoFingerTap.numberOfTouchesRequired = 2
        twoFingerTap.delegate = coord

        let longPress = UILongPressGestureRecognizer(target: coord, action: #selector(Coordinator.handleLongPress(_:)))
        longPress.minimumPressDuration = 0.35
        longPress.allowableMovement = 20
        longPress.delegate = coord

        let pan = UIPanGestureRecognizer(target: coord, action: #selector(Coordinator.handlePan(_:)))
        pan.minimumNumberOfTouches = 1
        pan.maximumNumberOfTouches = 1
        pan.delegate = coord

        let pinch = UIPinchGestureRecognizer(target: coord, action: #selector(Coordinator.handlePinch(_:)))
        pinch.delegate = coord

        view.addGestureRecognizer(singleTap)
        view.addGestureRecognizer(doubleTap)
        view.addGestureRecognizer(twoFingerTap)
        view.addGestureRecognizer(longPress)
        view.addGestureRecognizer(pan)
        view.addGestureRecognizer(pinch)

        coord.setupVolumeHelper(in: view)
        return view
    }

    func updateUIView(_ uiView: GestureHostView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.doubleTapRef?.isEnabled = !isLocked && isGesturesEnabled && !isDrawerOpen
    }

    final class GestureHostView: UIView {
        let volumeView = MPVolumeView(frame: CGRect(x: -2000, y: -2000, width: 10, height: 10))
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        enum PanMode {
            case undecided
            case horizontalScrub
            case leftBrightness
            case rightVolume
        }

        var parent: PlayerGestureOverlay
        weak var singleTapRef: UITapGestureRecognizer?
        weak var doubleTapRef: UITapGestureRecognizer?
        private weak var hostView: GestureHostView?
        private var panMode: PanMode = .undecided
        private var startTime: Double = 0
        private var startLevel: Double = 0.5
        private var lastScrubTarget: Double = 0
        private var didTriggerPinch: Bool = false

        init(parent: PlayerGestureOverlay) {
            self.parent = parent
        }

        func setupVolumeHelper(in view: GestureHostView) {
            hostView = view
            view.volumeView.alpha = 0.001
            view.volumeView.isUserInteractionEnabled = false
            view.addSubview(view.volumeView)
        }

        private func findVolumeSlider() -> UISlider? {
            guard let volumeView = hostView?.volumeView else { return nil }
            for subview in volumeView.subviews {
                if let slider = subview as? UISlider {
                    return slider
                }
            }
            return nil
        }

        private func currentSystemVolume() -> Double {
            if let slider = findVolumeSlider() {
                return Double(slider.value)
            }
            return Double(AVAudioSession.sharedInstance().outputVolume)
        }

        private func setSystemVolume(_ level: Double) {
            let clamped = Float(min(1.0, max(0.0, level)))
            if let slider = findVolumeSlider() {
                slider.setValue(clamped, animated: false)
                slider.sendActions(for: .valueChanged)
            }
        }

        private func currentBrightness(in view: UIView) -> Double {
            Double(view.window?.windowScene?.screen.brightness ?? 0.5)
        }

        private func setBrightness(_ level: Double, in view: UIView) {
            view.window?.windowScene?.screen.brightness = CGFloat(min(1.0, max(0.0, level)))
        }

        @objc func handleSingleTap(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended else { return }
            parent.onSingleTap()
        }

        @objc func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended, !parent.isLocked, parent.isGesturesEnabled, let view = recognizer.view else { return }
            let loc = recognizer.location(in: view)
            let zone = PlayerGestureMath.zone(forX: Double(loc.x), inWidth: Double(view.bounds.width))
            let step = Double(max(5, parent.skipIntervalSeconds))
            let haptic = UIImpactFeedbackGenerator(style: .light)
            haptic.impactOccurred()
            switch zone {
            case .left:
                parent.onDoubleTapSkip(-step)
            case .right:
                parent.onDoubleTapSkip(step)
            case .center:
                parent.onTogglePlayPause()
            }
        }

        @objc func handleTwoFingerTap(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended, !parent.isLocked else { return }
            let haptic = UIImpactFeedbackGenerator(style: .light)
            haptic.impactOccurred()
            parent.onTogglePlayPause()
        }

        @objc func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
            guard !parent.isLocked else {
                if recognizer.state == .ended || recognizer.state == .cancelled {
                    parent.onHoldSpeedChanged(false)
                }
                return
            }
            switch recognizer.state {
            case .began:
                let haptic = UIImpactFeedbackGenerator(style: .medium)
                haptic.impactOccurred()
                parent.onHoldSpeedChanged(true)
            case .ended, .cancelled, .failed:
                parent.onHoldSpeedChanged(false)
            default:
                break
            }
        }

        @objc func handlePan(_ recognizer: UIPanGestureRecognizer) {
            guard !parent.isLocked, let view = recognizer.view else { return }
            let translation = recognizer.translation(in: view)

            switch recognizer.state {
            case .began:
                panMode = .undecided
                startTime = parent.currentTimeProvider()
                lastScrubTarget = startTime
                let loc = recognizer.location(in: view)
                startLevel = (loc.x < view.bounds.width * 0.5)
                    ? currentBrightness(in: view)
                    : currentSystemVolume()

            case .changed:
                if panMode == .undecided {
                    if abs(translation.x) < 10 && abs(translation.y) < 10 {
                        return
                    }
                    if abs(translation.x) > abs(translation.y) {
                        panMode = .horizontalScrub
                    } else {
                        let loc = recognizer.location(in: view)
                        if loc.x < view.bounds.width * 0.5 {
                            panMode = .leftBrightness
                            startLevel = currentBrightness(in: view)
                        } else {
                            panMode = .rightVolume
                            startLevel = currentSystemVolume()
                        }
                    }
                }

                switch panMode {
                case .undecided:
                    break
                case .horizontalScrub:
                    let currentDuration = parent.durationProvider()
                    let delta = PlayerGestureMath.seekDeltaSeconds(
                        translationX: Double(translation.x),
                        viewWidth: Double(view.bounds.width),
                        duration: currentDuration
                    )
                    let maxDur = currentDuration > 1 ? currentDuration : (startTime + 600)
                    let target = min(maxDur, max(0, startTime + delta))
                    lastScrubTarget = target
                    parent.onScrubChanged(target, target - startTime)
                case .leftBrightness:
                    let next = PlayerGestureMath.adjustedLevel(
                        start: startLevel,
                        translationY: Double(translation.y),
                        viewHeight: Double(view.bounds.height)
                    )
                    setBrightness(next, in: view)
                    parent.onBrightnessChanged(next)
                case .rightVolume:
                    let next = PlayerGestureMath.adjustedLevel(
                        start: startLevel,
                        translationY: Double(translation.y),
                        viewHeight: Double(view.bounds.height)
                    )
                    setSystemVolume(next)
                    parent.onVolumeChanged(next)
                }

            case .ended, .cancelled, .failed:
                if panMode == .horizontalScrub {
                    parent.onScrubEnded(lastScrubTarget)
                } else if panMode == .leftBrightness {
                    parent.onBrightnessChanged(-1)
                } else if panMode == .rightVolume {
                    parent.onVolumeChanged(-1)
                }
                panMode = .undecided

            default:
                break
            }
        }

        @objc func handlePinch(_ recognizer: UIPinchGestureRecognizer) {
            guard !parent.isLocked, parent.isGesturesEnabled else { return }
            switch recognizer.state {
            case .began:
                didTriggerPinch = false
            case .changed:
                guard !didTriggerPinch else { return }
                if let targetFill = PlayerGestureMath.pinchTargetAspectFill(
                    scale: Double(recognizer.scale),
                    currentFill: parent.isAspectFill
                ) {
                    didTriggerPinch = true
                    let haptic = UIImpactFeedbackGenerator(style: .medium)
                    haptic.impactOccurred()
                    parent.onPinchZoomChanged(targetFill)
                }
            case .ended, .cancelled, .failed:
                didTriggerPinch = false
            default:
                break
            }
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            if gestureRecognizer === singleTapRef {
                return true
            }
            guard !parent.isLocked, parent.isGesturesEnabled, !parent.isDrawerOpen else {
                return false
            }
            if let pan = gestureRecognizer as? UIPanGestureRecognizer, let view = pan.view {
                let loc = pan.location(in: view)
                if PlayerGestureMath.isInVerticalEdgeDeadZone(
                    y: Double(loc.y),
                    height: Double(view.bounds.height),
                    topInset: Double(view.safeAreaInsets.top),
                    bottomInset: Double(view.safeAreaInsets.bottom)
                ) {
                    return false
                }
            }
            return true
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            false
        }
    }
}

struct PlayerGestureFeedbackOverlay: View {
    let feedback: PlayerGestureFeedbackState
    let isHoldFastForwarding: Bool
    var holdSpeedRate: Double = 2.0
    var isLightweightGlass: Bool = false

    var body: some View {
        ZStack {
            if isHoldFastForwarding {
                VStack {
                    HStack(spacing: 7) {
                        Image(systemName: "forward.fill")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.white)
                            .symbolEffect(.pulse)
                        Text(String(format: "%.1f× 倍速快进", holdSpeedRate))
                            .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white)
                    }
                    .padding(.horizontal, 15)
                    .padding(.vertical, 8)
                    .playerGlass(lightweight: isLightweightGlass, in: Capsule())
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                LinearGradient(
                                    colors: [Color.white.opacity(0.36), Color.white.opacity(0.18)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 0.75
                            )
                    )
                    .padding(.top, 54)
                    Spacer()
                }
                .transition(.move(edge: .top).combined(with: .opacity))
            }

            switch feedback {
            case .none:
                EmptyView()

            case .skip(let seconds, let isRight):
                HStack {
                    if isRight { Spacer() }
                    VStack(spacing: 6) {
                        Image(systemName: PlayerGestureMath.skipFeedbackSymbolName(seconds: seconds, isRight: isRight))
                            .font(.title2.weight(.bold))
                        Text(seconds >= 0 ? "+\(seconds)s" : "\(seconds)s")
                            .font(.caption.monospacedDigit().weight(.bold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 16)
                    .playerGlass(lightweight: isLightweightGlass, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.75)
                    )
                    .padding(.horizontal, 44)
                    if !isRight { Spacer() }
                }
                .transition(.opacity)

            case .scrub(let target, let duration, let delta):
                VStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: delta >= 0 ? "forward.frame.fill" : "backward.frame.fill")
                            .foregroundStyle(.white)
                        Text(formatClock(target))
                            .font(.title3.monospacedDigit().weight(.bold))
                            .foregroundStyle(.white)
                        if duration > 1 {
                            Text("/ \(formatClock(duration))")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.white.opacity(0.72))
                        }
                    }

                    Text(formatDelta(delta))
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.white)

                    if duration > 1 {
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.20))
                                Capsule()
                                    .fill(Color.white)
                                    .frame(width: max(4, geo.size.width * min(1, max(0, target / duration))))
                            }
                        }
                        .frame(width: 176, height: 4)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
                .playerGlass(lightweight: isLightweightGlass, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.24), lineWidth: 0.75)
                )

            case .brightness(let level):
                verticalEdgeMeter(
                    icon: level > 0.65 ? "sun.max.fill" : (level > 0.25 ? "sun.min.fill" : "moon.stars.fill"),
                    level: level,
                    accentStart: Color.white.opacity(0.95),
                    accentEnd: Color.white.opacity(0.68),
                    isLeading: true
                )

            case .volume(let level):
                verticalEdgeMeter(
                    icon: level <= 0.01
                        ? "speaker.slash.fill"
                        : (level > 0.65 ? "speaker.wave.3.fill" : (level > 0.25 ? "speaker.wave.2.fill" : "speaker.wave.1.fill")),
                    level: level,
                    accentStart: level <= 0.01 ? Color.white.opacity(0.45) : Color.white.opacity(0.95),
                    accentEnd: level <= 0.01 ? Color.white.opacity(0.28) : Color.white.opacity(0.68),
                    isLeading: false
                )

            case .zoom(let isFill):
                HStack(spacing: 8) {
                    Image(systemName: isFill ? "arrow.up.left.and.arrow.down.right" : "arrow.down.right.and.arrow.up.left")
                        .font(.callout.weight(.bold))
                        .foregroundStyle(.white)
                    Text(isFill ? "充满屏幕" : "原始比例")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 11)
                .playerGlass(lightweight: isLightweightGlass, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.24), lineWidth: 0.75))
            }
        }
        .allowsHitTesting(false)
    }

    private func verticalEdgeMeter(
        icon: String,
        level: Double,
        accentStart: Color,
        accentEnd: Color,
        isLeading: Bool
    ) -> some View {
        let clamped = min(1.0, max(0.0, level))
        let pct = Int((clamped * 100).rounded())
        return HStack {
            if !isLeading { Spacer() }
            VStack(spacing: 9) {
                Text("\(pct)")
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.92))

                GeometryReader { geo in
                    let fillHeight = clamped <= 0.005 ? 0 : max(6, geo.size.height * clamped)
                    ZStack(alignment: .bottom) {
                        Capsule()
                            .fill(Color.white.opacity(0.18))
                        if fillHeight > 0 {
                            Capsule()
                                .fill(
                                    LinearGradient(
                                        colors: [accentStart, accentEnd],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )
                                .frame(height: fillHeight)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(width: 5.5, height: 92)

                Image(systemName: icon)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(accentStart)
                    .contentTransition(.symbolEffect(.replace))
            }
            .padding(.vertical, 12)
            .frame(width: 42)
            .playerGlass(lightweight: isLightweightGlass, in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(0.36), Color.white.opacity(0.10)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.75
                    )
            )
            .padding(.horizontal, 22)
            if isLeading { Spacer() }
        }
        .transition(.move(edge: isLeading ? .leading : .trailing).combined(with: .opacity))
    }

    private func formatClock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00" }
        let total = Int(seconds)
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }

    private func formatDelta(_ delta: Double) -> String {
        let sign = delta >= 0 ? "+" : "-"
        let absSec = Int(abs(delta).rounded())
        let m = absSec / 60
        let s = absSec % 60
        return m > 0 ? "\(sign)\(m)分\(s)秒" : "\(sign)\(s)秒"
    }
}
