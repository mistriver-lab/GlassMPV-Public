import Foundation
import MediaPlayer

@MainActor
final class NowPlayingRemoteControlManager {
    struct Handlers {
        var onPlay: @MainActor () -> Void
        var onPause: @MainActor () -> Void
        var onTogglePlayPause: @MainActor () -> Void
        var onSeek: @MainActor (Double) -> Void
        var onSkip: @MainActor (Double) -> Void
        var onNextTrack: @MainActor () -> Void
        var onPreviousTrack: @MainActor () -> Void
    }

    private var handlers: Handlers?
    private var isActivated = false
    private var lastUpdateHostTime: CFTimeInterval = 0
    private var lastWasPlaying: Bool?
    private var lastTitle: String = ""

    func activate(handlers: Handlers) {
        self.handlers = handlers
        guard !isActivated else { return }
        isActivated = true

        let center = MPRemoteCommandCenter.shared()
        center.playCommand.isEnabled = true
        center.pauseCommand.isEnabled = true
        center.togglePlayPauseCommand.isEnabled = true
        center.changePlaybackPositionCommand.isEnabled = true
        center.skipForwardCommand.isEnabled = true
        center.skipForwardCommand.preferredIntervals = [15]
        center.skipBackwardCommand.isEnabled = true
        center.skipBackwardCommand.preferredIntervals = [15]

        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handlers?.onPlay()
            }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handlers?.onPause()
            }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handlers?.onTogglePlayPause()
            }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            let pos = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime ?? 0
            Task { @MainActor [weak self] in
                self?.handlers?.onSeek(pos)
            }
            return .success
        }
        center.skipForwardCommand.addTarget { [weak self] event in
            let interval = (event as? MPSkipIntervalCommandEvent)?.interval ?? 15.0
            Task { @MainActor [weak self] in
                self?.handlers?.onSkip(interval)
            }
            return .success
        }
        center.skipBackwardCommand.addTarget { [weak self] event in
            let interval = (event as? MPSkipIntervalCommandEvent)?.interval ?? 15.0
            Task { @MainActor [weak self] in
                self?.handlers?.onSkip(-interval)
            }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handlers?.onNextTrack()
            }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handlers?.onPreviousTrack()
            }
            return .success
        }
    }

    func updateNowPlaying(
        title: String,
        subtitle: String,
        duration: Double,
        elapsed: Double,
        rate: Double,
        isPlaying: Bool,
        hasNext: Bool,
        hasPrevious: Bool,
        force: Bool = false
    ) {
        let now = Date().timeIntervalSinceReferenceDate
        if !force,
           lastWasPlaying == isPlaying,
           lastTitle == title,
           (now - lastUpdateHostTime) < 1.5 {
            return
        }
        lastUpdateHostTime = now
        lastWasPlaying = isPlaying
        lastTitle = title

        let center = MPRemoteCommandCenter.shared()
        center.nextTrackCommand.isEnabled = hasNext
        center.previousTrackCommand.isEnabled = hasPrevious

        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title.isEmpty ? "GlassMPV" : title,
            MPMediaItemPropertyArtist: subtitle.isEmpty ? "GlassMPV 原生硬件播放器" : subtitle,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: max(0, elapsed.isFinite ? elapsed : 0),
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? max(0.25, rate) : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0
        ]
        if duration.isFinite && duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    func clear() {
        lastWasPlaying = nil
        lastTitle = ""
        lastUpdateHostTime = 0
        let center = MPRemoteCommandCenter.shared()
        center.nextTrackCommand.isEnabled = false
        center.previousTrackCommand.isEnabled = false
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }
}
