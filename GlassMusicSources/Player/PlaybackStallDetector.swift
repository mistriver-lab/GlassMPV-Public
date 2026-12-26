import Foundation

// MARK: - Mid-stream Playback Stall Detector (Coda-aligned Sliding Window + Grace Period)

struct PlaybackStallConfiguration: Equatable, Sendable {
    /// Sliding window length within which repeated stalls accumulate.
    var windowDuration: TimeInterval = 30.0
    /// Number of stall events inside `windowDuration` that trigger automatic source fallback.
    var triggerCount: Int = 3
    /// Default grace period after track start / seek / resume where buffering is ignored.
    var gracePeriod: TimeInterval = 2.5
    /// Continuous playback duration required to clear accumulated stall history.
    var stableResetDuration: TimeInterval = 15.0
    /// Single continuous stall duration (seconds) after which fallback triggers immediately.
    var singleStallTimeout: TimeInterval = 10.0

    var clampedTriggerCount: Int { max(1, triggerCount) }
}

enum PlaybackStallOutcome: Equatable, Sendable {
    case ignoredInGracePeriod
    case recorded(count: Int, threshold: Int)
    case shouldFallback(reason: String)
}

final class PlaybackStallDetector {
    private let config: PlaybackStallConfiguration
    private let clock: () -> TimeInterval

    private var stallTimestamps: [TimeInterval] = []
    private var graceUntil: TimeInterval = 0
    private var lastPlayingSince: TimeInterval?
    private var didTriggerForCurrentSource = false

    init(
        configuration: PlaybackStallConfiguration = .init(),
        clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.config = configuration
        self.clock = clock
    }

    var configuration: PlaybackStallConfiguration { config }

    func resetForNewTrack(gracePeriod: TimeInterval? = nil) {
        let now = clock()
        stallTimestamps.removeAll()
        didTriggerForCurrentSource = false
        lastPlayingSince = nil
        graceUntil = now + max(0, gracePeriod ?? config.gracePeriod)
    }

    func noteSeek(gracePeriod: TimeInterval? = nil) {
        let now = clock()
        graceUntil = max(graceUntil, now + max(0, gracePeriod ?? config.gracePeriod))
        lastPlayingSince = nil
    }

    func notePaused() {
        lastPlayingSince = nil
    }

    func noteResumed(gracePeriod: TimeInterval? = nil) {
        let now = clock()
        graceUntil = max(graceUntil, now + max(0, gracePeriod ?? config.gracePeriod))
    }

    /// Call when playback enters `.playing`. Returns the number of cleared stalls if a stable reset occurred.
    @discardableResult
    func notePlayingTick() -> Int {
        let now = clock()
        if let since = lastPlayingSince {
            if now - since >= config.stableResetDuration, !stallTimestamps.isEmpty {
                let cleared = stallTimestamps.count
                stallTimestamps.removeAll()
                return cleared
            }
        } else {
            lastPlayingSince = now
        }
        return 0
    }

    /// Record a mid-stream stall event (e.g. `AVPlayerItemPlaybackStalled` or `.waitingToPlayAtSpecifiedRate`).
    func recordStallEvent() -> PlaybackStallOutcome {
        let now = clock()
        lastPlayingSince = nil
        if didTriggerForCurrentSource {
            return .ignoredInGracePeriod
        }
        if now < graceUntil {
            return .ignoredInGracePeriod
        }
        let windowStart = now - config.windowDuration
        stallTimestamps.removeAll { $0 < windowStart }
        // Deduplicate rapid double-signals (e.g., KVO + Notification firing within 0.8s)
        if let last = stallTimestamps.last, now - last < 0.8 {
            return .recorded(count: stallTimestamps.count, threshold: config.clampedTriggerCount)
        }
        stallTimestamps.append(now)
        let count = stallTimestamps.count
        let threshold = config.clampedTriggerCount
        if count >= threshold {
            didTriggerForCurrentSource = true
            return .shouldFallback(reason: "\(Int(config.windowDuration))秒内连续卡顿 \(count) 次，自动切换音源")
        }
        return .recorded(count: count, threshold: threshold)
    }

    /// Record a single continuous stall exceeding `singleStallTimeout`.
    func recordSustainedStallTimeout() -> PlaybackStallOutcome {
        let now = clock()
        if didTriggerForCurrentSource || now < graceUntil {
            return .ignoredInGracePeriod
        }
        didTriggerForCurrentSource = true
        return .shouldFallback(reason: "播放中途持续缓冲超过 \(Int(config.singleStallTimeout)) 秒，自动切换音源")
    }
}
