import AVFoundation
import AVKit
import CoreMedia
import Foundation
import UIKit

enum PictureInPicturePolicy: Sendable {
    static func canAutoStartFromInline(
        autoPreferenceEnabled: Bool,
        hasActiveMedia: Bool,
        isPaused: Bool
    ) -> Bool {
        autoPreferenceEnabled && hasActiveMedia && !isPaused
    }

    static func playbackTimeRange(durationSeconds: Double) -> CMTimeRange {
        guard durationSeconds.isFinite, durationSeconds > 1.0 else {
            return CMTimeRange(start: .zero, duration: .positiveInfinity)
        }
        return CMTimeRange(
            start: .zero,
            duration: CMTime(seconds: durationSeconds, preferredTimescale: 600)
        )
    }

    static func shouldPauseWhenPiPDismissed(
        isAppActive: Bool,
        isRestoringUserInterface: Bool = false
    ) -> Bool {
        !isAppActive && !isRestoringUserInterface
    }

    static func shouldAutoStopPiPOnForegroundReturn(
        wasAppInBackground: Bool,
        isPictureInPictureActive: Bool
    ) -> Bool {
        wasAppInBackground && isPictureInPictureActive
    }
}

private final class PiPVoidCompletionBox: @unchecked Sendable {
    let handler: () -> Void

    init(_ handler: @escaping () -> Void) {
        self.handler = handler
    }
}

private final class PiPBoolCompletionBox: @unchecked Sendable {
    let handler: (Bool) -> Void

    init(_ handler: @escaping (Bool) -> Void) {
        self.handler = handler
    }
}

private final class PiPSnapshotBox: @unchecked Sendable {
    struct State {
        var isPaused: Bool = true
        var currentTime: Double = 0
        var duration: Double = 0
        var speed: Double = 1.0
    }

    private let lock = NSLock()
    private var state = State()

    func read() -> State {
        lock.lock()
        let copy = state
        lock.unlock()
        return copy
    }

    func update(isPaused: Bool, currentTime: Double, duration: Double, speed: Double) -> (durationChanged: Bool, pausedChanged: Bool) {
        lock.lock()
        let durationChanged = abs(state.duration - duration) > 0.5
        let pausedChanged = state.isPaused != isPaused
        state.isPaused = isPaused
        state.currentTime = currentTime
        state.duration = duration
        state.speed = speed
        lock.unlock()
        return (durationChanged, pausedChanged)
    }
}

@MainActor
final class PictureInPictureCoordinator: NSObject, ObservableObject {
    struct Callbacks {
        var isPaused: @MainActor () -> Bool
        var currentTime: @MainActor () -> Double
        var duration: @MainActor () -> Double
        var playbackSpeed: @MainActor () -> Double
        var onSetPlaying: @MainActor (Bool) -> Void
        var onSkipBySeconds: @MainActor (Double) -> Void
        var onPrepareStart: @MainActor () -> Void
        var onActiveChanged: @MainActor (Bool) -> Void
        var onDismissedInBackground: @MainActor () -> Void
        var onRestoreUI: @MainActor (@escaping @MainActor () -> Void) -> Void
        var onLog: @MainActor (String) -> Void
    }

    @Published private(set) var isSupported: Bool = AVPictureInPictureController.isPictureInPictureSupported()
    @Published private(set) var isPossible: Bool = false
    @Published private(set) var isActive: Bool = false

    private weak var attachedLayer: AVSampleBufferDisplayLayer?
    private var pipController: AVPictureInPictureController?
    private var possibleObservation: NSKeyValueObservation?
    private var activeObservation: NSKeyValueObservation?
    private var callbacks: Callbacks?
    private nonisolated let snapshotBox = PiPSnapshotBox()
    private var pendingManualStartTask: Task<Void, Never>?
    private var isRestoringUserInterface: Bool = false

    func attach(
        to displayLayer: AVSampleBufferDisplayLayer,
        autoStartEnabled: Bool,
        callbacks: Callbacks
    ) {
        self.callbacks = callbacks
        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            isSupported = false
            return
        }
        isSupported = true
        if attachedLayer === displayLayer, let existing = pipController {
            existing.canStartPictureInPictureAutomaticallyFromInline = autoStartEnabled
            return
        }

        detach()
        let contentSource = AVPictureInPictureController.ContentSource(
            sampleBufferDisplayLayer: displayLayer,
            playbackDelegate: self
        )
        let controller = AVPictureInPictureController(contentSource: contentSource)
        controller.delegate = self
        controller.canStartPictureInPictureAutomaticallyFromInline = autoStartEnabled
        self.attachedLayer = displayLayer
        self.pipController = controller
        self.isPossible = controller.isPictureInPicturePossible
        self.isActive = controller.isPictureInPictureActive

        possibleObservation = controller.observe(\.isPictureInPicturePossible, options: [.new]) { [weak self] ctrl, _ in
            let possibleNow = ctrl.isPictureInPicturePossible
            Task { @MainActor [weak self] in
                self?.isPossible = possibleNow
            }
        }
        activeObservation = controller.observe(\.isPictureInPictureActive, options: [.new]) { [weak self] ctrl, _ in
            let activeNow = ctrl.isPictureInPictureActive
            Task { @MainActor [weak self] in
                guard let self, self.isActive != activeNow else { return }
                self.isActive = activeNow
                self.callbacks?.onActiveChanged(activeNow)
            }
        }
    }

    func detach() {
        pendingManualStartTask?.cancel()
        pendingManualStartTask = nil
        possibleObservation?.invalidate()
        possibleObservation = nil
        activeObservation?.invalidate()
        activeObservation = nil
        if let ctrl = pipController, ctrl.isPictureInPictureActive {
            ctrl.stopPictureInPicture()
        }
        pipController = nil
        attachedLayer = nil
        isPossible = false
        if isActive {
            isActive = false
            callbacks?.onActiveChanged(false)
        }
    }

    func updatePlaybackSnapshot(
        isPaused: Bool,
        currentTime: Double,
        duration: Double,
        speed: Double,
        autoStartFromInline: Bool
    ) {
        let diff = snapshotBox.update(
            isPaused: isPaused,
            currentTime: currentTime,
            duration: duration,
            speed: speed
        )

        if let pipController {
            if pipController.canStartPictureInPictureAutomaticallyFromInline != autoStartFromInline {
                pipController.canStartPictureInPictureAutomaticallyFromInline = autoStartFromInline
            }
            if diff.durationChanged || diff.pausedChanged {
                pipController.invalidatePlaybackState()
            }
        }
    }

    func invalidatePlaybackState() {
        pipController?.invalidatePlaybackState()
    }

    func togglePictureInPicture() {
        guard isSupported, let controller = pipController else {
            callbacks?.onLog("[pip] 当前系统或播放器图层暂不支持画中画小窗")
            return
        }
        if controller.isPictureInPictureActive {
            pendingManualStartTask?.cancel()
            pendingManualStartTask = nil
            controller.stopPictureInPicture()
            return
        }

        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        callbacks?.onPrepareStart()
        controller.invalidatePlaybackState()

        if controller.isPictureInPicturePossible {
            controller.startPictureInPicture()
            return
        }

        pendingManualStartTask?.cancel()
        pendingManualStartTask = Task { @MainActor [weak self] in
            for _ in 0..<8 {
                try? await Task.sleep(for: .milliseconds(60))
                guard !Task.isCancelled, let self, let ctrl = self.pipController else { return }
                if ctrl.isPictureInPicturePossible {
                    ctrl.startPictureInPicture()
                    return
                }
            }
            self?.callbacks?.onLog("[pip][warn] 画中画图层尚未就绪，请先播放出画面后再试")
        }
    }

    func stopIfActive() {
        pendingManualStartTask?.cancel()
        pendingManualStartTask = nil
        if let ctrl = pipController, ctrl.isPictureInPictureActive {
            ctrl.stopPictureInPicture()
        }
    }

    func stopForForegroundReturn() {
        pendingManualStartTask?.cancel()
        pendingManualStartTask = nil
        if let ctrl = pipController, ctrl.isPictureInPictureActive {
            isRestoringUserInterface = true
            ctrl.stopPictureInPicture()
        }
    }

    private nonisolated func readSnapshot() -> PiPSnapshotBox.State {
        snapshotBox.read()
    }

    private nonisolated func runOnMain(_ work: @escaping @MainActor () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { work() }
        } else {
            Task { @MainActor in work() }
        }
    }
}

extension PictureInPictureCoordinator: AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureControllerWillStartPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        runOnMain { [weak self] in
            self?.isRestoringUserInterface = false
            self?.callbacks?.onPrepareStart()
            self?.pipController?.invalidatePlaybackState()
        }
    }

    nonisolated func pictureInPictureControllerDidStartPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        runOnMain { [weak self] in
            guard let self else { return }
            self.isActive = true
            self.callbacks?.onActiveChanged(true)
        }
    }

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: any Error
    ) {
        let message = error.localizedDescription
        runOnMain { [weak self] in
            guard let self else { return }
            self.isRestoringUserInterface = false
            self.isActive = false
            self.callbacks?.onActiveChanged(false)
            self.callbacks?.onLog("[pip][warn] 开启画中画小窗失败: \(message)")
        }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        runOnMain { [weak self] in
            guard let self else { return }
            let restoredToApp = self.isRestoringUserInterface
            self.isRestoringUserInterface = false
            self.isActive = false
            self.callbacks?.onActiveChanged(false)
            let isAppActive = (UIApplication.shared.applicationState == .active)
            if PictureInPicturePolicy.shouldPauseWhenPiPDismissed(
                isAppActive: isAppActive,
                isRestoringUserInterface: restoredToApp
            ) {
                self.callbacks?.onDismissedInBackground()
            }
        }
    }

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        let box = PiPBoolCompletionBox(completionHandler)
        runOnMain { [weak self] in
            guard let self, let callbacks = self.callbacks else {
                box.handler(true)
                return
            }
            self.isRestoringUserInterface = true
            callbacks.onRestoreUI {
                box.handler(true)
            }
        }
    }
}

extension PictureInPictureCoordinator: AVPictureInPictureSampleBufferPlaybackDelegate {
    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        setPlaying playing: Bool
    ) {
        runOnMain { [weak self] in
            guard let self else { return }
            self.callbacks?.onSetPlaying(playing)
            self.pipController?.invalidatePlaybackState()
        }
    }

    nonisolated func pictureInPictureControllerTimeRangeForPlayback(
        _ pictureInPictureController: AVPictureInPictureController
    ) -> CMTimeRange {
        let dur = readSnapshot().duration
        return PictureInPicturePolicy.playbackTimeRange(durationSeconds: dur)
    }

    nonisolated func pictureInPictureControllerIsPlaybackPaused(
        _ pictureInPictureController: AVPictureInPictureController
    ) -> Bool {
        readSnapshot().isPaused
    }

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        didTransitionToRenderSize newRenderSize: CMVideoDimensions
    ) {
        _ = newRenderSize
    }

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        skipByInterval skipInterval: CMTime,
        completion completionHandler: @escaping () -> Void
    ) {
        let delta = skipInterval.seconds.isFinite ? skipInterval.seconds : 0
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                self.callbacks?.onSkipBySeconds(delta)
                self.pipController?.invalidatePlaybackState()
            }
            completionHandler()
        } else {
            let box = PiPVoidCompletionBox(completionHandler)
            Task { @MainActor [weak self] in
                guard let self else {
                    box.handler()
                    return
                }
                self.callbacks?.onSkipBySeconds(delta)
                self.pipController?.invalidatePlaybackState()
                box.handler()
            }
        }
    }
}
