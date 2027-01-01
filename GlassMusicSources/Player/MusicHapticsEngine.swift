import Foundation
import MediaAccessibility
import SwiftUI

// MARK: - Passive Track ISRC Normalizer & System Music Haptics Metadata Helper
//
// Zero custom/synthetic CoreHaptics vibration:
// Only normalizes standard 12-character ISRC identifiers for MPNowPlayingInfoCenter metadata
// and passively tracks Apple MediaAccessibility availability without generating any synthetic haptics.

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

    var onSystemActiveNeedsResync: (() -> Void)?

    /// Normalizes raw ISRC strings (strips hyphens/spaces, uppercases) and validates standard 12-char format.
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
                subtitle: "当前曲目 ISRC：\(codeText) · 系统正在同步官方触感流",
                tone: .streaming
            )
        }
        if let code = effectiveISRC {
            if hasAppleHaptics {
                return StatusDisplay(
                    pillText: "系统受限",
                    subtitle: "当前曲目 ISRC：\(code) · Apple 官方触感流仅对 App Store 合作应用开放",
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
            subtitle: "当前曲目未获取到 ISRC",
            tone: .activeIdle
        )
    }

    private init() {
        self.isSystemMusicHapticsActive = MAMusicHapticsManager.shared.isActive
    }

    func updateTrack(isrc: String?) {
        let normalized = Self.normalizeISRC(isrc)
        guard normalized != activeISRC else { return }
        activeISRC = normalized
        systemTrackHasAppleHaptics = false
        isSystemHapticsStreaming = false
        systemHapticsStreamCode = nil
        isSystemMusicHapticsActive = MAMusicHapticsManager.shared.isActive
    }

    func setPlaying(_ playing: Bool) {
        isSystemMusicHapticsActive = MAMusicHapticsManager.shared.isActive
        if !playing {
            isSystemHapticsStreaming = false
        }
    }

    func setAudiblyPlaying(_ audiblyPlaying: Bool) {
        // Intentionally no synthetic CoreHaptics playback.
        _ = audiblyPlaying
    }
}
