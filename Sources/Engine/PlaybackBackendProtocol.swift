import Foundation

/// Playable core backend selection for GlassMPV's two-phase engine architecture.
enum PlaybackBackendKind: String, CaseIterable, Sendable {
    case nativeAVFoundation = "Native AVFoundation"
    case ffmpegKSPlayer = "FFmpeg / KSPlayer"
}

/// Normalized color pipeline metadata extracted from the active media track or frame.
struct PlaybackColorMetadata: Equatable, Sendable {
    let isHDRContent: Bool
    let isDolbyVision: Bool
    let transferName: String?
    let colorMatrixName: String?
    let isTenBit: Bool
}

/// Unified player backend contract decoupling SwiftUI/HUD layers from concrete decoding & rendering engines.
@MainActor
protocol PlaybackBackendControlling: AnyObject {
    var isPaused: Bool { get }
    var isHDRContent: Bool { get }
    var isHDRActive: Bool { get }
    var currentTime: Double { get }
    var duration: Double { get }

    func setEDREnabled(_ enabled: Bool)
    func setAspectFill(_ enabled: Bool)
    func stop()
}

extension PlaybackBackendControlling {
    var isPlaying: Bool { !isPaused }
    var currentTimeSeconds: Double { currentTime }
    var durationSeconds: Double { duration }
}
