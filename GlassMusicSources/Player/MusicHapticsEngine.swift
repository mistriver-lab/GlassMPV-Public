import Foundation
import MediaAccessibility
import SwiftUI
import UIKit

// MARK: - Native iOS Music Haptics (Apple MediaAccessibility Only)
//
// 1. Declares `MusicHapticsSupported = YES` in Info.plist so GlassMusic appears in
//    iOS Settings -> 辅助功能 -> 音乐触感反馈 -> 可用 App.
// 2. Monitors `MAMusicHapticsManager.shared` and feeds track ISRC to MPNowPlayingInfoCenter
//    so iOS plays Apple's official synced Music Haptics track whenever available.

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
    @Published private(set) var systemHapticsStreamCode: String?
    @Published private(set) var activeISRC: String?

    /// Invoked on the main actor when iOS Music Haptics becomes active (or foregrounds while active & not yet streaming)
    /// so `AudioPlayerManager` can flush and republish `MPNowPlayingInfoCenter` to trigger `hapticd`.
    var onSystemActiveNeedsResync: (() -> Void)?

    private var statusObserverToken: (any NSCopying)?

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
        streamCode: String?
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
                subtitle: "当前曲目 ISRC：\(codeText) · 系统正在同步触感流",
                tone: .streaming
            )
        }
        if let code = effectiveISRC {
            if hasAppleHaptics {
                return StatusDisplay(
                    pillText: "已匹配·待下发",
                    subtitle: "当前曲目 ISRC：\(code) · 已匹配 Apple 触感轨，等待系统下发（轻点重同步；请确认系统触感已开且未开低电量）",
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
            streamCode: systemHapticsStreamCode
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
                } else if !wasActive || !self.isSystemHapticsStreaming {
                    self.recheckAvailabilityIfNeeded()
                    self.onSystemActiveNeedsResync?()
                }
            }
        }

        NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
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
            isSystemHapticsStreaming = false
        } else if let code = activeISRC, !systemTrackHasAppleHaptics {
            MAMusicHapticsManager.shared.checkHapticTrackAvailabilityForMedia(matchingCode: code) { [weak self] (available: Bool) in
                Task { @MainActor [weak self] in
                    guard let self, self.activeISRC == code else { return }
                    self.systemTrackHasAppleHaptics = available
                }
            }
        }
    }
}
