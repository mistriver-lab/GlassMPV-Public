import CoreHaptics
import Foundation
import MediaAccessibility
import QuartzCore
import SwiftUI
import UIKit

// MARK: - Native iOS Music Haptics (MediaAccessibility) + CoreHaptics Fallback Engine
//
// 1. Declares `MusicHapticsSupported = YES` in Info.plist so GlassMusic appears in
//    iOS Settings -> 辅助功能 -> 音乐触感反馈 -> 可用 App.
// 2. Monitors `MAMusicHapticsManager.shared` and feeds track ISRC to MPNowPlayingInfoCenter
//    so iOS plays Apple's official synced Music Haptics track whenever available.
// 3. When a track has no official Apple Haptics track (or system Music Haptics is off),
//    falls back to real-time AudioSpectrumEngine + CoreHaptics Taptic Engine pulses.

enum MusicHapticsIntensity: String, CaseIterable, Identifiable, Sendable {
    case off = "off"
    case subtle = "subtle"
    case standard = "standard"
    case strong = "strong"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: return "关闭"
        case .subtle: return "轻柔"
        case .standard: return "标准"
        case .strong: return "强劲"
        }
    }

    var gain: Float {
        switch self {
        case .off: return 0
        case .subtle: return 0.55
        case .standard: return 0.85
        case .strong: return 1.15
        }
    }

    var kickThreshold: Float {
        switch self {
        case .off: return 99
        case .subtle: return 0.24
        case .standard: return 0.17
        case .strong: return 0.12
        }
    }

    var melodyThreshold: Float {
        switch self {
        case .off: return 99
        case .subtle: return 0.30
        case .standard: return 0.22
        case .strong: return 0.16
        }
    }
}

@MainActor
final class MusicHapticsEngine: ObservableObject {
    static let shared = MusicHapticsEngine()

    private static let storageKey = "GlassMusic.musicHapticsIntensity.v1"

    @Published var intensity: MusicHapticsIntensity {
        didSet {
            UserDefaults.standard.set(intensity.rawValue, forKey: Self.storageKey)
            reconcileRunningState()
            if intensity != .off {
                playPreviewPulse()
            }
        }
    }

    @Published private(set) var isSystemMusicHapticsActive: Bool = false
    @Published private(set) var systemTrackHasAppleHaptics: Bool = false

    let supportsHaptics: Bool

    private var engine: CHHapticEngine?
    private var loopTask: Task<Void, Never>?
    private var isPlaying = false
    private var isForeground = true
    private var lastKickTime: CFTimeInterval = 0
    private var lastMelodyTime: CFTimeInterval = 0
    private var currentISRC: String?

    private init() {
        self.supportsHaptics = CHHapticEngine.capabilitiesForHardware().supportsHaptics
        self.isSystemMusicHapticsActive = MAMusicHapticsManager.shared.isActive
        if let raw = UserDefaults.standard.string(forKey: Self.storageKey),
           let saved = MusicHapticsIntensity(rawValue: raw) {
            self.intensity = saved
        } else {
            self.intensity = .standard
        }

        NotificationCenter.default.addObserver(
            forName: MAMusicHapticsManager.activeStatusDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.isSystemMusicHapticsActive = MAMusicHapticsManager.shared.isActive
                self.reconcileRunningState()
            }
        }

        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.isForeground = false
                self?.stopEngine()
            }
        }

        NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.isForeground = true
                self?.isSystemMusicHapticsActive = MAMusicHapticsManager.shared.isActive
                self?.reconcileRunningState()
            }
        }
    }

    func updateTrack(isrc: String?) {
        let cleaned = isrc?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = (cleaned?.isEmpty == false) ? cleaned : nil
        guard normalized != currentISRC else { return }
        currentISRC = normalized
        systemTrackHasAppleHaptics = false
        reconcileRunningState()

        guard let code = normalized else { return }
        MAMusicHapticsManager.shared.checkHapticTrackAvailabilityForMedia(matchingCode: code) { [weak self] (available: Bool) in
            Task { @MainActor [weak self] in
                guard let self, self.currentISRC == code else { return }
                self.systemTrackHasAppleHaptics = available
                self.reconcileRunningState()
            }
        }
    }

    func setPlaying(_ playing: Bool) {
        guard isPlaying != playing else { return }
        isPlaying = playing
        reconcileRunningState()
    }

    func cycleIntensity() {
        let all = MusicHapticsIntensity.allCases
        if let idx = all.firstIndex(of: intensity) {
            intensity = all[(idx + 1) % all.count]
        }
    }

    private func reconcileRunningState() {
        // When Apple's native iOS Music Haptics is active and has an official haptic track for this ISRC,
        // yield to the system Taptic Engine track so there is never double-vibration.
        if isSystemMusicHapticsActive && systemTrackHasAppleHaptics {
            stopEngine()
            return
        }
        guard supportsHaptics, intensity != .off, isPlaying, isForeground else {
            stopEngine()
            return
        }
        startEngineIfNeeded()
        startLoopIfNeeded()
    }

    private func startEngineIfNeeded() {
        guard supportsHaptics else { return }
        if engine == nil {
            do {
                let newEngine = try CHHapticEngine()
                newEngine.isAutoShutdownEnabled = true
                newEngine.playsHapticsOnly = true
                newEngine.resetHandler = { [weak self] in
                    Task { @MainActor in
                        try? self?.engine?.start()
                    }
                }
                newEngine.stoppedHandler = { _ in }
                engine = newEngine
            } catch {
                return
            }
        }
        try? engine?.start()
    }

    private func stopEngine() {
        loopTask?.cancel()
        loopTask = nil
        engine?.stop(completionHandler: nil)
    }

    private func startLoopIfNeeded() {
        guard loopTask == nil else { return }
        loopTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(40))
                guard !Task.isCancelled, let self else { break }
                self.tick()
            }
        }
    }

    private func tick() {
        guard supportsHaptics, isPlaying, isForeground, intensity != .off else { return }
        let now = CACurrentMediaTime()
        let snap = AudioSpectrumEngine.shared.sample(isPlaying: true, time: now)
        guard snap.energy > 0.04 else { return }

        let kickSignal = max(snap.pulse, (snap.bandsLow.x + snap.bandsLow.y) * 0.42)
        if kickSignal >= intensity.kickThreshold && (now - lastKickTime) >= 0.14 {
            lastKickTime = now
            let strength = min(1.0, max(0.20, kickSignal * 1.35 * intensity.gain))
            let sharpness: Float = min(0.50, max(0.22, 0.26 + snap.bandsLow.y * 0.20))
            fireTransient(intensity: strength, sharpness: sharpness)
            return
        }

        let melodySignal = max(snap.melodyPulse, (snap.bandsHigh.x + snap.bandsHigh.y) * 0.48)
        if melodySignal >= intensity.melodyThreshold && (now - lastMelodyTime) >= 0.19 {
            lastMelodyTime = now
            let strength = min(0.75, max(0.16, melodySignal * 0.95 * intensity.gain))
            let sharpness: Float = min(0.92, max(0.65, 0.72 + snap.bandsHigh.y * 0.18))
            fireTransient(intensity: strength, sharpness: sharpness)
        }
    }

    private func playPreviewPulse() {
        guard supportsHaptics else {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            return
        }
        startEngineIfNeeded()
        fireTransient(intensity: min(1.0, 0.65 * intensity.gain), sharpness: 0.42)
    }

    private func fireTransient(intensity: Float, sharpness: Float) {
        guard let engine else { return }
        let event = CHHapticEvent(
            eventType: .hapticTransient,
            parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: intensity),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: sharpness),
            ],
            relativeTime: 0
        )
        guard let pattern = try? CHHapticPattern(events: [event], parameters: []),
              let player = try? engine.makePlayer(with: pattern) else {
            return
        }
        try? player.start(atTime: CHHapticTimeImmediate)
    }
}
