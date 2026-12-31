import AVFoundation
import CoreHaptics
import Foundation
import MediaAccessibility
import QuartzCore
import SwiftUI
import UIKit

// MARK: - Dual-Track Music Haptics Engine (Apple MediaAccessibility + CoreHaptics Rhythm Fallback)
//
// 1. Declares `MusicHapticsSupported = YES` in Info.plist so GlassMusic appears in
//    iOS Settings -> 辅助功能 -> 音乐触感反馈 -> 可用 App.
// 2. Primary track: Monitors `MAMusicHapticsManager.shared` and feeds track ISRC to
//    MPNowPlayingSession's NowPlayingInfoCenter so iOS plays Apple's official synced Music Haptics
//    whenever `hapticd` delivers a haptic stream.
// 3. Adaptive fallback track: On sideloaded/third-party builds or tracks where `hapticd` does not
//    attach an official haptic stream within 1.8s despite `isActive == true`, automatically engages
//    a gentle `CHHapticEngine` rhythm engine (audio-muted, zero MTAudioProcessingTap interference)
//    so users always feel tactile rhythm feedback. Immediately yields if Apple's official stream starts.

@MainActor
final class MusicHapticsEngine: ObservableObject {
    static let shared = MusicHapticsEngine()

    struct StatusDisplay: Equatable, Sendable {
        enum Tone: Equatable, Sendable {
            case inactive
            case activeIdle
            case matchedWaiting
            case streaming
        }
        let pillText: String
        let subtitle: String
        let tone: Tone
    }

    @Published private(set) var isSystemMusicHapticsActive: Bool = false
    @Published private(set) var systemTrackHasAppleHaptics: Bool = false
    @Published private(set) var isSystemHapticsStreaming: Bool = false
    @Published private(set) var isFallbackHapticsActive: Bool = false
    @Published private(set) var systemHapticsStreamCode: String?
    @Published private(set) var activeISRC: String?

    /// Invoked on the main actor when iOS Music Haptics becomes active (or foregrounds while active & not yet streaming)
    /// so `AudioPlayerManager` can flush and republish `MPNowPlayingInfoCenter` to trigger `hapticd`.
    var onSystemActiveNeedsResync: (() -> Void)?

    private var statusObserverToken: (any NSCopying)?
    private var isAudiblyPlaying: Bool = false
    private var hapticEngine: CHHapticEngine?
    private var fallbackStartTask: Task<Void, Never>?
    private var fallbackLoopTask: Task<Void, Never>?
    private var fallbackSupportsHaptics: Bool {
        CHHapticEngine.capabilitiesForHardware().supportsHaptics
    }

    /// Normalizes raw ISRC strings (strips hyphens/spaces, uppercases) and validates standard 12-char format.
    /// Apple MediaAccessibility (`MAMusicHapticsManager`) requires clean 12-char alphanumeric ISRC codes.
    nonisolated static func normalizeISRC(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let cleaned = raw
            .uppercased()
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: " ", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count == 12 else { return nil }
        let scalars = Array(cleaned.unicodeScalars)
        // CC (2 letters) + XXX (3 alphanumeric) + YY (2 digits) + NNNNN (5 digits)
        let isLetter: (UnicodeScalar) -> Bool = { $0.value >= 65 && $0.value <= 90 }
        let isDigit: (UnicodeScalar) -> Bool = { $0.value >= 48 && $0.value <= 57 }
        guard isLetter(scalars[0]), isLetter(scalars[1]),
              (isLetter(scalars[2]) || isDigit(scalars[2])),
              (isLetter(scalars[3]) || isDigit(scalars[3])),
              (isLetter(scalars[4]) || isDigit(scalars[4])),
              scalars[5..<12].allSatisfy(isDigit) else {
            return nil
        }
        return cleaned
    }

    nonisolated static func statusSummary(
        isSystemActive: Bool,
        hasAppleHaptics: Bool,
        isStreaming: Bool,
        activeISRC: String?,
        streamCode: String?,
        isFallbackActive: Bool = false
    ) -> StatusDisplay {
        guard isSystemActive else {
            return StatusDisplay(
                pillText: "未开启",
                subtitle: "需在 iOS 设置 → 辅助功能 → 音乐触感反馈 中开启",
                tone: .inactive
            )
        }
        let normalizedStreamCode = normalizeISRC(streamCode)
        let effectiveISRC = normalizeISRC(activeISRC) ?? normalizedStreamCode
        if isStreaming {
            let codeText = normalizedStreamCode ?? effectiveISRC ?? "已识别"
            return StatusDisplay(
                pillText: "触感震动中",
                subtitle: "当前曲目 ISRC：\(codeText) · 系统正在同步官方触感流",
                tone: .streaming
            )
        }
        if isFallbackActive {
            let isrcPart = effectiveISRC.map { "ISRC：\($0) · " } ?? ""
            return StatusDisplay(
                pillText: "律动触感中",
                subtitle: "\(isrcPart)系统未下发官方触感轨，已启用 CoreHaptics 实时律动触感",
                tone: .streaming
            )
        }
        if let code = effectiveISRC {
            if hasAppleHaptics {
                return StatusDisplay(
                    pillText: "已匹配·待下发",
                    subtitle: "当前曲目 ISRC：\(code) · 已匹配 Apple 触感轨，等待系统下发（起播 2 秒后自动切换律动触感）",
                    tone: .matchedWaiting
                )
            }
            return StatusDisplay(
                pillText: "系统已开启",
                subtitle: "当前曲目 ISRC：\(code) · Apple 暂无该曲目触感轨",
                tone: .activeIdle
            )
        }
        return StatusDisplay(
            pillText: "系统已开启",
            subtitle: "当前曲目未获取到 ISRC，无法匹配 Apple 触感轨",
            tone: .activeIdle
        )
    }

    var statusDisplay: StatusDisplay {
        Self.statusSummary(
            isSystemActive: isSystemMusicHapticsActive,
            hasAppleHaptics: systemTrackHasAppleHaptics,
            isStreaming: isSystemHapticsStreaming,
            activeISRC: activeISRC,
            streamCode: systemHapticsStreamCode,
            isFallbackActive: isFallbackHapticsActive
        )
    }

    private init() {
        self.isSystemMusicHapticsActive = MAMusicHapticsManager.shared.isActive

        self.statusObserverToken = MAMusicHapticsManager.shared.addStatusObserver { [weak self] (code: String, active: Bool) in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let normalizedCode = Self.normalizeISRC(code) ?? (code.isEmpty ? nil : code)
                self.isSystemHapticsStreaming = active
                self.systemHapticsStreamCode = active ? normalizedCode : nil
                if active {
                    // System official haptics took over — yield immediately to avoid double vibration.
                    self.stopFallbackHaptics()
                } else {
                    self.evaluateFallbackHapticsSchedule()
                }
                Task {
                    await AppLogger.shared.log(
                        .player,
                        "Apple Music Haptics statusObserver code=\(code) active=\(active)"
                    )
                }
            }
        }

        NotificationCenter.default.addObserver(
            forName: MAMusicHapticsManager.activeStatusDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                let wasActive = self.isSystemMusicHapticsActive
                let nowActive = MAMusicHapticsManager.shared.isActive
                self.isSystemMusicHapticsActive = nowActive
                let code = self.activeISRC
                Task {
                    await AppLogger.shared.log(
                        .player,
                        "Apple Music Haptics systemActive changed: \(wasActive) -> \(nowActive) (isrc=\(code ?? "none"))"
                    )
                }
                if !nowActive {
                    self.isSystemHapticsStreaming = false
                    self.systemHapticsStreamCode = nil
                    self.stopFallbackHaptics()
                } else if !wasActive || !self.isSystemHapticsStreaming {
                    self.recheckAvailabilityIfNeeded()
                    self.onSystemActiveNeedsResync?()
                    self.evaluateFallbackHapticsSchedule()
                }
            }
        }

        NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                let wasActive = self.isSystemMusicHapticsActive
                let nowActive = MAMusicHapticsManager.shared.isActive
                self.isSystemMusicHapticsActive = nowActive
                if nowActive && (!wasActive || (self.systemTrackHasAppleHaptics && !self.isSystemHapticsStreaming)) {
                    self.recheckAvailabilityIfNeeded()
                    self.onSystemActiveNeedsResync?()
                }
                self.evaluateFallbackHapticsSchedule()
            }
        }

        NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.stopFallbackHaptics()
            }
        }
    }

    private func recheckAvailabilityIfNeeded() {
        guard let code = activeISRC, !systemTrackHasAppleHaptics else { return }
        MAMusicHapticsManager.shared.checkHapticTrackAvailabilityForMedia(matchingCode: code) { [weak self] (available: Bool) in
            Task { @MainActor [weak self] in
                guard let self, self.activeISRC == code else { return }
                self.systemTrackHasAppleHaptics = available
                let active = self.isSystemMusicHapticsActive
                let streaming = self.isSystemHapticsStreaming
                Task {
                    await AppLogger.shared.log(
                        .player,
                        "Apple Music Haptics ISRC=\(code) available=\(available) systemActive=\(active) streaming=\(streaming)"
                    )
                }
            }
        }
    }

    func updateTrack(isrc: String?) {
        let normalized = Self.normalizeISRC(isrc)
        guard normalized != activeISRC else { return }
        activeISRC = normalized
        systemTrackHasAppleHaptics = false
        if normalized == nil || normalized != Self.normalizeISRC(systemHapticsStreamCode) {
            isSystemHapticsStreaming = false
            systemHapticsStreamCode = nil
        }
        isSystemMusicHapticsActive = MAMusicHapticsManager.shared.isActive
        evaluateFallbackHapticsSchedule()

        guard let code = normalized else { return }
        MAMusicHapticsManager.shared.checkHapticTrackAvailabilityForMedia(matchingCode: code) { [weak self] (available: Bool) in
            Task { @MainActor [weak self] in
                guard let self, self.activeISRC == code else { return }
                self.systemTrackHasAppleHaptics = available
                let active = self.isSystemMusicHapticsActive
                let streaming = self.isSystemHapticsStreaming
                Task {
                    await AppLogger.shared.log(
                        .player,
                        "Apple Music Haptics ISRC=\(code) available=\(available) systemActive=\(active) streaming=\(streaming)"
                    )
                }
            }
        }
    }

    /// Keeps system active flag fresh when playback state toggles; native iOS Music Haptics tracks NowPlaying automatically.
    func setPlaying(_ playing: Bool) {
        isSystemMusicHapticsActive = MAMusicHapticsManager.shared.isActive
        if !playing {
            isAudiblyPlaying = false
            isSystemHapticsStreaming = false
            stopFallbackHaptics()
        } else if let code = activeISRC, !systemTrackHasAppleHaptics {
            MAMusicHapticsManager.shared.checkHapticTrackAvailabilityForMedia(matchingCode: code) { [weak self] (available: Bool) in
                Task { @MainActor [weak self] in
                    guard let self, self.activeISRC == code else { return }
                    self.systemTrackHasAppleHaptics = available
                }
            }
        }
    }

    /// Called by `AudioPlayerManager` when `AVPlayer.timeControlStatus` enters/leaves `.playing`.
    func setAudiblyPlaying(_ audiblyPlaying: Bool) {
        isAudiblyPlaying = audiblyPlaying
        isSystemMusicHapticsActive = MAMusicHapticsManager.shared.isActive
        if !audiblyPlaying {
            stopFallbackHaptics()
        } else {
            evaluateFallbackHapticsSchedule()
        }
    }

    // MARK: - Adaptive CoreHaptics Rhythm Fallback

    private func evaluateFallbackHapticsSchedule() {
        guard isSystemMusicHapticsActive,
              isAudiblyPlaying,
              !isSystemHapticsStreaming,
              fallbackSupportsHaptics,
              UIApplication.shared.applicationState == .active else {
            stopFallbackHaptics()
            return
        }
        guard !isFallbackHapticsActive, fallbackStartTask == nil else { return }

        // Give Apple's native `hapticd` 1.8s after audible playback starts to attach an official haptic track.
        fallbackStartTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: 1_800_000_000)
            } catch {
                return
            }
            guard !Task.isCancelled, let self else { return }
            self.fallbackStartTask = nil
            guard self.isSystemMusicHapticsActive,
                  self.isAudiblyPlaying,
                  !self.isSystemHapticsStreaming,
                  UIApplication.shared.applicationState == .active else {
                return
            }
            self.startFallbackHaptics()
        }
    }

    private func startFallbackHaptics() {
        guard fallbackSupportsHaptics, !isFallbackHapticsActive else { return }
        do {
            let engine: CHHapticEngine
            if let existing = hapticEngine {
                engine = existing
            } else {
                let created = try CHHapticEngine(audioSession: AVAudioSession.sharedInstance())
                created.isMutedForAudio = true
                created.isAutoShutdownEnabled = true
                created.stoppedHandler = { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.isFallbackHapticsActive = false
                    }
                }
                created.resetHandler = { [weak self] in
                    Task { @MainActor [weak self] in
                        guard let self, self.isFallbackHapticsActive else { return }
                        try? self.hapticEngine?.start()
                    }
                }
                self.hapticEngine = created
                engine = created
            }
            try engine.start()
            isFallbackHapticsActive = true
            let code = activeISRC ?? "none"
            Task {
                await AppLogger.shared.log(.player, "CoreHaptics rhythm fallback engaged (isrc=\(code))")
            }

            fallbackLoopTask?.cancel()
            fallbackLoopTask = Task { @MainActor [weak self] in
                var tick: Int = 0
                while !Task.isCancelled {
                    guard let self,
                          self.isFallbackHapticsActive,
                          self.isSystemMusicHapticsActive,
                          self.isAudiblyPlaying,
                          !self.isSystemHapticsStreaming else {
                        break
                    }
                    let snap = AudioSpectrumEngine.shared.sample(isPlaying: true, time: CACurrentMediaTime())
                    self.emitRhythmPulse(from: snap, tick: tick)
                    tick &+= 1
                    try? await Task.sleep(nanoseconds: 125_000_000)
                }
                self?.stopFallbackHaptics()
            }
        } catch {
            isFallbackHapticsActive = false
            let msg = error.localizedDescription
            Task {
                await AppLogger.shared.log(.player, "CoreHaptics fallback start failed: \(msg)")
            }
        }
    }

    private func emitRhythmPulse(from snap: AudioSpectrumSnapshot, tick: Int) {
        guard let engine = hapticEngine, isFallbackHapticsActive else { return }
        // Emit crisp kick taps on beat peaks and subtle textured taps on melodic off-beats.
        let isDownbeat = (tick % 4 == 0)
        let isOffbeat = (tick % 4 == 2)
        guard isDownbeat || (isOffbeat && snap.melodyPulse > 0.10) else { return }

        let baseIntensity: Float = isDownbeat
            ? min(0.72, max(0.32, 0.34 + snap.pulse * 1.15 + snap.energy * 0.45))
            : min(0.45, max(0.20, 0.20 + snap.melodyPulse * 0.95))
        let sharpness: Float = isDownbeat ? 0.32 : 0.62

        let event = CHHapticEvent(
            eventType: .hapticTransient,
            parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: baseIntensity),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: sharpness),
            ],
            relativeTime: 0
        )
        do {
            let pattern = try CHHapticPattern(events: [event], parameters: [])
            let player = try engine.makePlayer(with: pattern)
            try player.start(atTime: CHHapticTimeImmediate)
        } catch {
            // Engine may have auto-stopped after route change; attempt lightweight restart on next tick.
            try? engine.start()
        }
    }

    private func stopFallbackHaptics() {
        fallbackStartTask?.cancel()
        fallbackStartTask = nil
        fallbackLoopTask?.cancel()
        fallbackLoopTask = nil
        if isFallbackHapticsActive {
            isFallbackHapticsActive = false
            hapticEngine?.stop(completionHandler: nil)
        }
    }
}
