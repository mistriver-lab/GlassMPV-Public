import Foundation

enum PlayerInteractionEvent: Equatable, Sendable {
    case beginHoldFastForward(hasActiveMedia: Bool)
    case endHoldFastForward
    case setBaseSpeed(Double)
    case userPaused
    case enterInactive(hasActiveMedia: Bool, isPaused: Bool)
    case enterBackground(hasActiveMedia: Bool, isPaused: Bool)
    case returnToForeground(hasActiveMedia: Bool, isPaused: Bool)
    case preparePiPStart(isPaused: Bool)
    case pipActiveChanged(Bool)
    case pipDismissedInBackground
    case pipSetPlaying(Bool)
    case routeDisconnected
    case closeToHome
}

struct PlayerInteractionEffects: Equatable, Sendable {
    var setTemporarySpeedBoost: Bool? = nil
    var applySpeed: Double? = nil
    var shouldAutoStopPiP: Bool = false
    var shouldResumeFromPiPReturn: Bool? = nil
}

/// 统一收口 PlayerCoordinator 倍速长按、暂停、后台挂起、PiP 与音频断开的纯值类型状态机
struct PlayerInteractionStateMachine: Equatable, Sendable {
    var baseSpeed: Double = 1.0
    var isHoldFastForwarding: Bool = false
    var activeHoldRate: Double = 2.0
    var isPictureInPictureActive: Bool = false
    var isAppInBackground: Bool = false
    var wasPlayingBeforeBackgroundOrPiP: Bool = false

    var effectiveSpeed: Double {
        isHoldFastForwarding ? activeHoldRate : baseSpeed
    }

    mutating func reduce(_ event: PlayerInteractionEvent) -> PlayerInteractionEffects {
        var effects = PlayerInteractionEffects()
        switch event {
        case .beginHoldFastForward(let hasActiveMedia):
            guard hasActiveMedia, !isHoldFastForwarding else { return effects }
            let holdRate = baseSpeed >= 2.0 ? min(3.0, baseSpeed + 0.5) : 2.0
            activeHoldRate = holdRate
            isHoldFastForwarding = true
            effects.setTemporarySpeedBoost = true
            effects.applySpeed = holdRate
            return effects

        case .endHoldFastForward:
            guard isHoldFastForwarding else { return effects }
            isHoldFastForwarding = false
            effects.setTemporarySpeedBoost = false
            effects.applySpeed = baseSpeed
            return effects

        case .setBaseSpeed(let newSpeed):
            baseSpeed = newSpeed
            if isHoldFastForwarding {
                isHoldFastForwarding = false
                effects.setTemporarySpeedBoost = false
            }
            effects.applySpeed = newSpeed
            return effects

        case .userPaused:
            cancelHoldBoostIfActive(into: &effects)
            wasPlayingBeforeBackgroundOrPiP = false
            return effects

        case .enterInactive(let hasActiveMedia, let isPaused):
            cancelHoldBoostIfActive(into: &effects)
            wasPlayingBeforeBackgroundOrPiP = (hasActiveMedia && !isPaused)
            return effects

        case .enterBackground(let hasActiveMedia, let isPaused):
            cancelHoldBoostIfActive(into: &effects)
            isAppInBackground = true
            if hasActiveMedia && !isPaused {
                wasPlayingBeforeBackgroundOrPiP = true
            }
            return effects

        case .returnToForeground(let hasActiveMedia, let isPaused):
            let shouldAutoExitPiP = PictureInPicturePolicy.shouldAutoStopPiPOnForegroundReturn(
                wasAppInBackground: isAppInBackground,
                isPictureInPictureActive: isPictureInPictureActive
            )
            let shouldKeepPlaying = wasPlayingBeforeBackgroundOrPiP || !isPaused
            isAppInBackground = false
            if shouldAutoExitPiP {
                effects.shouldAutoStopPiP = true
                effects.shouldResumeFromPiPReturn = shouldKeepPlaying
                wasPlayingBeforeBackgroundOrPiP = false
            } else if !isPictureInPictureActive && hasActiveMedia {
                if shouldKeepPlaying {
                    effects.shouldResumeFromPiPReturn = true
                }
                wasPlayingBeforeBackgroundOrPiP = false
            }
            return effects

        case .preparePiPStart(let isPaused):
            cancelHoldBoostIfActive(into: &effects)
            if !isPaused {
                wasPlayingBeforeBackgroundOrPiP = true
            }
            return effects

        case .pipActiveChanged(let active):
            isPictureInPictureActive = active
            if !active && !isAppInBackground && wasPlayingBeforeBackgroundOrPiP {
                wasPlayingBeforeBackgroundOrPiP = false
                effects.shouldResumeFromPiPReturn = true
            }
            return effects

        case .pipDismissedInBackground:
            cancelHoldBoostIfActive(into: &effects)
            wasPlayingBeforeBackgroundOrPiP = false
            return effects

        case .pipSetPlaying(let playing):
            wasPlayingBeforeBackgroundOrPiP = playing
            if !playing {
                cancelHoldBoostIfActive(into: &effects)
            }
            return effects

        case .routeDisconnected:
            cancelHoldBoostIfActive(into: &effects)
            wasPlayingBeforeBackgroundOrPiP = false
            return effects

        case .closeToHome:
            cancelHoldBoostIfActive(into: &effects)
            wasPlayingBeforeBackgroundOrPiP = false
            isPictureInPictureActive = false
            return effects
        }
    }

    private mutating func cancelHoldBoostIfActive(into effects: inout PlayerInteractionEffects) {
        guard isHoldFastForwarding else { return }
        isHoldFastForwarding = false
        effects.setTemporarySpeedBoost = false
        effects.applySpeed = baseSpeed
    }
}
