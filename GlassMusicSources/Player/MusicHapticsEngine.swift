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

    @Published private(set) var isSystemMusicHapticsActive: Bool = false
    @Published private(set) var systemTrackHasAppleHaptics: Bool = false

    private var currentISRC: String?

    private init() {
        self.isSystemMusicHapticsActive = MAMusicHapticsManager.shared.isActive

        NotificationCenter.default.addObserver(
            forName: MAMusicHapticsManager.activeStatusDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.isSystemMusicHapticsActive = MAMusicHapticsManager.shared.isActive
            }
        }

        NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.isSystemMusicHapticsActive = MAMusicHapticsManager.shared.isActive
            }
        }
    }

    func updateTrack(isrc: String?) {
        let cleaned = isrc?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = (cleaned?.isEmpty == false) ? cleaned : nil
        guard normalized != currentISRC else { return }
        currentISRC = normalized
        systemTrackHasAppleHaptics = false

        guard let code = normalized else { return }
        MAMusicHapticsManager.shared.checkHapticTrackAvailabilityForMedia(matchingCode: code) { [weak self] (available: Bool) in
            Task { @MainActor [weak self] in
                guard let self, self.currentISRC == code else { return }
                self.systemTrackHasAppleHaptics = available
            }
        }
    }

    /// Kept as a no-op hook for playback state callers; native iOS Music Haptics tracks NowPlaying automatically.
    func setPlaying(_ playing: Bool) {
        _ = playing
    }
}
