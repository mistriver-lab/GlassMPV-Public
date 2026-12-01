import Foundation

/// Playable core backend selection for GlassMPV's two-phase engine architecture.
enum PlaybackBackendKind: String, CaseIterable, Sendable {
    case nativeAVFoundation = "Native AVFoundation"
    case ffmpegKSPlayer = "FFmpeg / KSPlayer"
}

/// Capability matrix exposed by a concrete playback backend.
struct PlaybackBackendCapabilities: Equatable, Sendable {
    let supportsHardwareOpticalFlow: Bool
    let supportsTrueEDR: Bool
    let supportsNativeMKVDemux: Bool
    let supportsDTSAudio: Bool

    static let nativeAVFoundation = PlaybackBackendCapabilities(
        supportsHardwareOpticalFlow: true,
        supportsTrueEDR: true,
        supportsNativeMKVDemux: false,
        supportsDTSAudio: false
    )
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
    @MainActor var backendKind: PlaybackBackendKind { get }
    @MainActor var capabilities: PlaybackBackendCapabilities { get }
    @MainActor var isPaused: Bool { get }
    @MainActor var isHDRContent: Bool { get }
    @MainActor var isHDRActive: Bool { get }
    @MainActor var sourceWidth: Int { get }
    @MainActor var sourceHeight: Int { get }
    @MainActor var sourceFPS: Double { get }
    @MainActor var actualOutputFPS: Double { get }
    @MainActor var droppedFrameCount: Int64 { get }
    @MainActor var currentTime: Double { get }
    @MainActor var duration: Double { get }

    @MainActor func setPaused(_ paused: Bool)
    @MainActor func seek(to seconds: Double)
    @MainActor func setSpeed(_ speed: Double)
    @MainActor func setEDREnabled(_ enabled: Bool)
    @MainActor func setAspectFill(_ enabled: Bool)
    @MainActor func stop()
}

extension PlaybackBackendControlling {
    @MainActor var isPlaying: Bool { !isPaused }
    @MainActor var currentTimeSeconds: Double { currentTime }
    @MainActor var durationSeconds: Double { duration }
}

/// Pure-native backend router preserving zero-SPM build compliance until Phase 2B FFmpegKit/KSPlayer opt-in.
enum PlaybackBackendRouter: Sendable {
    static func recommendedBackend(for url: URL, fileExtension: String? = nil) -> PlaybackBackendKind {
        let ext = (fileExtension ?? url.pathExtension)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        switch ext {
        case "mkv", "avi", "flv", "wmv", "rmvb", "ts", "m2ts":
            return .ffmpegKSPlayer
        default:
            return .nativeAVFoundation
        }
    }

    static func activeBackend(preferred: PlaybackBackendKind) -> PlaybackBackendKind {
        _ = preferred
        // Phase 2A keeps zero third-party SPM dependencies; native AVFoundation + Metal/ANE handles playback.
        return .nativeAVFoundation
    }
}
