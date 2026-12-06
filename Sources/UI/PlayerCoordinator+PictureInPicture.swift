import AVFoundation
import Foundation
import SwiftUI
import UIKit

@MainActor
extension PlayerCoordinator {
    var isPictureInPictureSupported: Bool {
        pipCoordinator.isSupported
    }

    func setupPictureInPictureIntegration() {
        guard !didSetupPiP else { return }
        didSetupPiP = true

        opticalFlowController.pipState.onSpatial2xHardwareRejected = { [weak self] reason in
            guard let self else { return }
            if self.vtSpatial2x {
                self.vtSpatial2x = false
                self.recordUISwitch("autoDisableSpatial2x(\(reason))")
                self.showStreamNotice("当前机型 ANE 不支持 2× 空间超分，建议使用低清超分 (MetalFX)")
            }
        }

        opticalFlowController.pipState.onPictureInPicturePlaybackStateChanged = { [weak self] in
            self?.ensurePictureInPictureAttachedIfPossible()
            self?.refreshPictureInPicturePolicy()
        }

        let center = NotificationCenter.default
        let resignObs = center.addObserver(
            forName: UIApplication.willResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleAppWillResignActiveForPiP()
            }
        }
        let bgObs = center.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleAppDidEnterBackgroundForPiP()
            }
        }
        let activeObs = center.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleAppDidBecomeActiveForPiP()
            }
        }
        pipObserverHolders = [resignObs, bgObs, activeObs]
    }

    func ensurePictureInPictureAttachedIfPossible() {
        guard let displayLayer = opticalFlowController.displayLayer else { return }
        let autoStart = PictureInPicturePolicy.canAutoStartFromInline(
            autoPreferenceEnabled: preferencesStore.autoPictureInPicture,
            hasActiveMedia: currentURL != nil,
            isPaused: activePaused
        )
        pipCoordinator.attach(
            to: displayLayer,
            autoStartEnabled: autoStart,
            callbacks: PictureInPictureCoordinator.Callbacks(
                isPaused: { [weak self] in
                    self?.activePaused ?? true
                },
                currentTime: { [weak self] in
                    self?.activeCurrentTime ?? 0
                },
                duration: { [weak self] in
                    self?.activeDuration ?? 0
                },
                playbackSpeed: { [weak self] in
                    self?.speed ?? 1.0
                },
                onSetPlaying: { [weak self] playing in
                    guard let self, self.currentURL != nil else { return }
                    self.wasPlayingBeforeBackgroundOrPiP = playing
                    if playing {
                        if self.activePaused {
                            self.togglePlayPause()
                        }
                    } else if !self.activePaused {
                        self.togglePlayPause()
                    }
                    self.opticalFlowController.syncDisplayTimebaseForPiP(flushRenderer: false)
                    self.refreshPictureInPicturePolicy()
                    self.syncNowPlayingInfo(force: true)
                },
                onSkipBySeconds: { [weak self] delta in
                    guard let self, self.currentURL != nil, abs(delta) > 0.1 else { return }
                    self.seekRelative(delta)
                    self.opticalFlowController.syncDisplayTimebaseForPiP(flushRenderer: true)
                    self.refreshPictureInPicturePolicy()
                    self.syncNowPlayingInfo(force: true)
                },
                onPrepareStart: { [weak self] in
                    guard let self else { return }
                    if !self.activePaused {
                        self.wasPlayingBeforeBackgroundOrPiP = true
                    }
                    self.opticalFlowController.prepareForPictureInPictureTransition()
                    self.refreshPictureInPicturePolicy()
                },
                onActiveChanged: { [weak self] active in
                    guard let self else { return }
                    self.isPictureInPictureActive = active
                    self.opticalFlowController.updatePictureInPictureActiveState(active)
                    if !active && !self.opticalFlowController.pipState.isAppInBackground && self.wasPlayingBeforeBackgroundOrPiP {
                        self.opticalFlowController.resumeIfNeededFromPiPReturn(shouldPlay: true)
                        self.wasPlayingBeforeBackgroundOrPiP = false
                    }
                    self.recordUISwitch("pictureInPictureActive(\(active))")
                    self.refreshPictureInPicturePolicy()
                },
                onDismissedInBackground: { [weak self] in
                    guard let self, self.currentURL != nil else { return }
                    self.wasPlayingBeforeBackgroundOrPiP = false
                    if !self.activePaused {
                        self.opticalFlowController.pause()
                    }
                    self.saveWatchProgressNow(forceThumbnail: true)
                    self.syncNowPlayingInfo(force: true)
                    self.refreshPictureInPicturePolicy()
                },
                onRestoreUI: { [weak self] complete in
                    guard let self else {
                        complete()
                        return
                    }
                    let shouldKeepPlaying = self.wasPlayingBeforeBackgroundOrPiP || !self.activePaused
                    self.opticalFlowController.resumeIfNeededFromPiPReturn(shouldPlay: shouldKeepPlaying)
                    self.refreshPictureInPicturePolicy()
                    complete()
                },
                onLog: { [weak self] msg in
                    self?.opticalFlowController.appendLog(msg)
                }
            )
        )
    }

    func refreshPictureInPicturePolicy() {
        let autoStart = PictureInPicturePolicy.canAutoStartFromInline(
            autoPreferenceEnabled: preferencesStore.autoPictureInPicture,
            hasActiveMedia: currentURL != nil,
            isPaused: activePaused
        )
        pipCoordinator.updatePlaybackSnapshot(
            isPaused: activePaused,
            currentTime: activeCurrentTime,
            duration: activeDuration,
            speed: speed,
            autoStartFromInline: autoStart
        )
    }

    func togglePictureInPicture() {
        ensurePictureInPictureAttachedIfPossible()
        refreshPictureInPicturePolicy()
        recordUISwitch("togglePictureInPicture(active=\(isPictureInPictureActive))")
        pipCoordinator.togglePictureInPicture()
    }

    func stopPictureInPictureIfActive() {
        pipCoordinator.stopIfActive()
        isPictureInPictureActive = false
    }

    func handleScenePhaseChange(_ newPhase: ScenePhase) {
        switch newPhase {
        case .background:
            if currentURL != nil && !activePaused {
                wasPlayingBeforeBackgroundOrPiP = true
            }
            if currentURL != nil {
                saveWatchProgressNow(forceThumbnail: true)
            }
            opticalFlowController.updateAppBackgroundState(true)
        case .inactive:
            handleAppWillResignActiveForPiP()
        case .active:
            handleForegroundReturnFromBackgroundOrPiP()
            Task.detached(priority: .utility) {
                LocalHTTPStreamProxy.shared.refreshListenerIfNeeded()
            }
        @unknown default:
            break
        }
        refreshPictureInPicturePolicy()
    }

    private func handleAppWillResignActiveForPiP() {
        if currentURL != nil && !activePaused {
            wasPlayingBeforeBackgroundOrPiP = true
        } else {
            wasPlayingBeforeBackgroundOrPiP = false
        }
        ensurePictureInPictureAttachedIfPossible()
        refreshPictureInPicturePolicy()
        if PictureInPicturePolicy.canAutoStartFromInline(
            autoPreferenceEnabled: preferencesStore.autoPictureInPicture,
            hasActiveMedia: currentURL != nil,
            isPaused: activePaused
        ) {
            opticalFlowController.prepareForPictureInPictureTransition()
            pipCoordinator.invalidatePlaybackState()
        }
    }

    private func handleAppDidEnterBackgroundForPiP() {
        if currentURL != nil && !activePaused {
            wasPlayingBeforeBackgroundOrPiP = true
        }
        opticalFlowController.updateAppBackgroundState(true)
        if currentURL != nil {
            saveWatchProgressNow(forceThumbnail: true)
        }
    }

    private func handleAppDidBecomeActiveForPiP() {
        handleForegroundReturnFromBackgroundOrPiP()
    }

    private func handleForegroundReturnFromBackgroundOrPiP() {
        let shouldAutoExitPiP = PictureInPicturePolicy.shouldAutoStopPiPOnForegroundReturn(
            wasAppInBackground: opticalFlowController.pipState.isAppInBackground,
            isPictureInPictureActive: isPictureInPictureActive
        )
        let shouldKeepPlaying = wasPlayingBeforeBackgroundOrPiP || !activePaused
        opticalFlowController.updateAppBackgroundState(false)
        if shouldAutoExitPiP {
            pipCoordinator.stopForForegroundReturn()
            opticalFlowController.resumeIfNeededFromPiPReturn(shouldPlay: shouldKeepPlaying)
            wasPlayingBeforeBackgroundOrPiP = false
        } else if !isPictureInPictureActive && currentURL != nil {
            if shouldKeepPlaying {
                opticalFlowController.resumeIfNeededFromPiPReturn(shouldPlay: true)
            }
            wasPlayingBeforeBackgroundOrPiP = false
        }
        refreshPictureInPicturePolicy()
    }
}
