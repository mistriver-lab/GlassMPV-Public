import Foundation

enum FFmpegPlaybackLifecyclePhase: String, Equatable, Sendable {
    case idle
    case prebuffering
    case playing
    case paused
    case rebuffering
    case backgroundAudioOnly
    case recovering
    case stopped
}

enum FFmpegLifecycleEvent: Equatable, Sendable {
    case anchorClock(pts: Double)
    case userPause
    case userResume
    case audioUnderrun(atPTS: Double)
    case prebufferReady
    case rebufferReady
    case enterBackgroundWithoutPiP
    case returnToForeground
    case audioEngineConfigurationChanged
    case mediaServicesReset
    case seekStarted(hasActiveAudio: Bool)
    case stop
}

struct FFmpegLifecycleEffects: Equatable, Sendable {
    var shouldUpdateClockPaused: Bool? = nil
    var shouldClearAudioStarved: Bool = false
    var shouldSetAudioStarvedAtPTS: Double? = nil
    var shouldNotifyBuffering: Bool? = nil
    var shouldPauseAudioNode: Bool = false
    var shouldResumeAudioOutput: Bool = false
    var shouldRebuildAudioEngine: Bool = false
    var shouldFlushVideoPacketQueue: Bool = false
    var shouldResyncVideoDecoder: Bool = false
}

/// 统一管理 FFmpeg 解封装/硬解/音频/后台挂起/恢复生命周期的显式有限状态机
struct FFmpegPlaybackStateMachine: Sendable {
    var stopped: Bool = false
    var paused: Bool = true
    var isRebuffering: Bool = false
    var awaitingInitialAudioPrebuffer: Bool = false
    var rebufferCount: Int = 0
    var isClockAnchored: Bool = false
    var videoDecodingSuspended: Bool = false
    var needsVideoCodecReopen: Bool = false

    var phase: FFmpegPlaybackLifecyclePhase {
        if stopped { return .stopped }
        if !isClockAnchored { return .idle }
        if paused { return .paused }
        if videoDecodingSuspended { return .backgroundAudioOnly }
        if needsVideoCodecReopen { return .recovering }
        if awaitingInitialAudioPrebuffer { return .prebuffering }
        if isRebuffering { return .rebuffering }
        return .playing
    }

    mutating func reduce(_ event: FFmpegLifecycleEvent) -> FFmpegLifecycleEffects {
        if stopped && event != .stop {
            return FFmpegLifecycleEffects()
        }
        switch event {
        case .anchorClock(let pts):
            guard !isClockAnchored else { return FFmpegLifecycleEffects() }
            isClockAnchored = true
            let starvedPTS = (!paused && awaitingInitialAudioPrebuffer) ? pts : nil
            return FFmpegLifecycleEffects(shouldSetAudioStarvedAtPTS: starvedPTS)

        case .userPause:
            let clearedRebuffer = isRebuffering
            paused = true
            isRebuffering = false
            return FFmpegLifecycleEffects(
                shouldUpdateClockPaused: true,
                shouldClearAudioStarved: true,
                shouldNotifyBuffering: clearedRebuffer ? false : nil,
                shouldPauseAudioNode: true
            )

        case .userResume:
            paused = false
            let readyNow = isClockAnchored && !isRebuffering && !awaitingInitialAudioPrebuffer
            return FFmpegLifecycleEffects(
                shouldUpdateClockPaused: isClockAnchored ? false : nil,
                shouldClearAudioStarved: readyNow,
                shouldResumeAudioOutput: true
            )

        case .audioUnderrun(let atPTS):
            guard isClockAnchored && !paused && !isRebuffering && !awaitingInitialAudioPrebuffer else {
                return FFmpegLifecycleEffects()
            }
            isRebuffering = true
            rebufferCount += 1
            return FFmpegLifecycleEffects(
                shouldSetAudioStarvedAtPTS: atPTS,
                shouldNotifyBuffering: true,
                shouldPauseAudioNode: true
            )

        case .prebufferReady:
            guard awaitingInitialAudioPrebuffer else { return FFmpegLifecycleEffects() }
            awaitingInitialAudioPrebuffer = false
            let canPlay = !paused && !isRebuffering
            return FFmpegLifecycleEffects(
                shouldClearAudioStarved: canPlay,
                shouldResumeAudioOutput: canPlay
            )

        case .rebufferReady:
            guard isRebuffering else { return FFmpegLifecycleEffects() }
            isRebuffering = false
            return FFmpegLifecycleEffects(
                shouldClearAudioStarved: !paused,
                shouldNotifyBuffering: false,
                shouldResumeAudioOutput: !paused
            )

        case .enterBackgroundWithoutPiP:
            let wasSuspended = videoDecodingSuspended
            videoDecodingSuspended = true
            return FFmpegLifecycleEffects(shouldFlushVideoPacketQueue: !wasSuspended)

        case .returnToForeground:
            guard videoDecodingSuspended else { return FFmpegLifecycleEffects() }
            videoDecodingSuspended = false
            needsVideoCodecReopen = true
            return FFmpegLifecycleEffects(shouldResyncVideoDecoder: isClockAnchored)

        case .audioEngineConfigurationChanged:
            let shouldResume = !paused && !isRebuffering && !awaitingInitialAudioPrebuffer
            return FFmpegLifecycleEffects(
                shouldResumeAudioOutput: shouldResume,
                shouldRebuildAudioEngine: true
            )

        case .mediaServicesReset:
            needsVideoCodecReopen = true
            let shouldResume = !paused && !isRebuffering && !awaitingInitialAudioPrebuffer
            return FFmpegLifecycleEffects(
                shouldResumeAudioOutput: shouldResume,
                shouldRebuildAudioEngine: true,
                shouldResyncVideoDecoder: isClockAnchored
            )

        case .seekStarted(let hasActiveAudio):
            isClockAnchored = false
            isRebuffering = false
            awaitingInitialAudioPrebuffer = hasActiveAudio
            rebufferCount = 0
            return FFmpegLifecycleEffects(
                shouldClearAudioStarved: true,
                shouldNotifyBuffering: false
            )

        case .stop:
            stopped = true
            isRebuffering = false
            return FFmpegLifecycleEffects()
        }
    }
}
