import Foundation
import os
import QuartzCore

struct FFmpegMediaMetadata: Sendable {
    let width: Int
    let height: Int
    let fps: Double
    let duration: Double
    let videoCodecName: String
    let isHDR: Bool
    let isTenBit: Bool
    let transferName: String
    let colorMatrixName: String
    let audioTracks: [AudioTrackOption]
    let subtitleTracks: [SubtitleTrackOption]
    let activeAudioTrackIndex: Int?
    let activeSubtitleTrackIndex: Int?
}

final class FFmpegInterruptBox: @unchecked Sendable {
    private let cancelledLock = OSAllocatedUnfairLock(initialState: false)

    func setCancelled(_ value: Bool) {
        cancelledLock.withLock { $0 = value }
    }

    func isCancelled() -> Bool {
        cancelledLock.withLock { $0 }
    }
}

final class FFmpegClockStateBox: @unchecked Sendable {
    struct State {
        var isPaused: Bool = true
        var isAudioStarved: Bool = false
        var rate: Double = 1.0
        var anchorMediaPTS: Double = 0
        var anchorHostTime: Double = 0
        var duration: Double = 0
    }

    private let stateLock = OSAllocatedUnfairLock(initialState: State())

    func reset(pts: Double, isPaused: Bool, rate: Double, duration: Double? = nil) {
        let now = CACurrentMediaTime()
        stateLock.withLock { s in
            s.anchorMediaPTS = max(0, pts.isFinite ? pts : 0)
            s.anchorHostTime = now
            s.isPaused = isPaused
            s.isAudioStarved = false
            s.rate = max(0.25, min(3.0, rate))
            if let duration {
                s.duration = max(0, duration)
            }
        }
    }

    func setPaused(_ paused: Bool) {
        let now = CACurrentMediaTime()
        stateLock.withLock { s in
            guard s.isPaused != paused else { return }
            if paused && !s.isAudioStarved {
                let elapsed = max(0, now - s.anchorHostTime) * s.rate
                s.anchorMediaPTS = max(0, s.anchorMediaPTS + elapsed)
            }
            s.anchorHostTime = now
            s.isPaused = paused
        }
    }

    func setAudioStarved(_ starved: Bool, atPTS pinnedPTS: Double? = nil) {
        let now = CACurrentMediaTime()
        stateLock.withLock { s in
            if starved {
                if !s.isAudioStarved {
                    if let pinnedPTS, pinnedPTS.isFinite, pinnedPTS >= 0 {
                        s.anchorMediaPTS = pinnedPTS
                    } else if !s.isPaused {
                        let elapsed = max(0, now - s.anchorHostTime) * s.rate
                        s.anchorMediaPTS = max(0, s.anchorMediaPTS + elapsed)
                    }
                    s.anchorHostTime = now
                    s.isAudioStarved = true
                }
            } else if s.isAudioStarved {
                s.anchorHostTime = now
                s.isAudioStarved = false
            }
        }
    }

    func setRate(_ newRate: Double) {
        let now = CACurrentMediaTime()
        let clamped = max(0.25, min(3.0, newRate))
        stateLock.withLock { s in
            if !s.isPaused && !s.isAudioStarved {
                let elapsed = max(0, now - s.anchorHostTime) * s.rate
                s.anchorMediaPTS = max(0, s.anchorMediaPTS + elapsed)
            }
            s.anchorHostTime = now
            s.rate = clamped
        }
    }

    func nudgeTowardAudioPTS(_ audioPTS: Double) {
        let now = CACurrentMediaTime()
        stateLock.withLock { s in
            guard !s.isPaused, audioPTS.isFinite else { return }
            let predicted = s.isAudioStarved
                ? s.anchorMediaPTS
                : s.anchorMediaPTS + max(0, now - s.anchorHostTime) * s.rate
            let diff = audioPTS - predicted
            if abs(diff) > 0.08 {
                s.anchorMediaPTS = audioPTS
                s.anchorHostTime = now
            } else if abs(diff) > 0.015 {
                s.anchorMediaPTS = predicted + diff * 0.25
                s.anchorHostTime = now
            }
        }
    }

    func currentClockSeconds() -> Double {
        let now = CACurrentMediaTime()
        return stateLock.withLock { s in
            let raw: Double
            if s.isPaused || s.isAudioStarved {
                raw = s.anchorMediaPTS
            } else {
                raw = s.anchorMediaPTS + max(0, now - s.anchorHostTime) * s.rate
            }
            if s.duration > 0 {
                return min(s.duration, max(0, raw))
            }
            return max(0, raw)
        }
    }
}
