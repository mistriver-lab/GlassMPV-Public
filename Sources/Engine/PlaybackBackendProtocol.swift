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
protocol PlaybackBackendControlling: AnyObject {
    @MainActor var isPaused: Bool { get }
    @MainActor var isHDRContent: Bool { get }
    @MainActor var isHDRActive: Bool { get }
    @MainActor var currentTime: Double { get }
    @MainActor var duration: Double { get }

    @MainActor func setEDREnabled(_ enabled: Bool)
    @MainActor func setAspectFill(_ enabled: Bool)
    @MainActor func stop()
}

extension PlaybackBackendControlling {
    @MainActor var isPlaying: Bool { !isPaused }
    @MainActor var currentTimeSeconds: Double { currentTime }
    @MainActor var durationSeconds: Double { duration }
}
