import Foundation
import UIKit

extension PlayerCoordinator {
    func setupCrashBlackboxIntegration() {
        refreshPendingCrashReportState()
        guard memoryWarningObserver == nil else { return }
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let memMB = DeviceDiagnosticsSampler.currentMemoryFootprintMB()
                CrashBlackboxRecorder.shared.recordMemoryWarning(memMB: memMB)
                self.opticalFlowController.handleMemoryWarning(currentMemoryMB: memMB)
            }
        }
    }

    func refreshPendingCrashReportState() {
        if let archive = CrashBlackboxRecorder.shared.latestCrashArchive {
            hasPendingCrashReport = true
            pendingCrashSummary = archive.summary
        } else {
            hasPendingCrashReport = false
            pendingCrashSummary = ""
        }
    }

    func dismissCrashReportBanner() {
        hasPendingCrashReport = false
    }

    func latestCrashReportText() -> String? {
        if let cached = CrashBlackboxRecorder.shared.latestCrashArchive?.fullText, !cached.isEmpty {
            return cached
        }
        guard let newestURL = CrashBlackboxRecorder.shared.archivedCrashFiles().first,
              let text = try? String(contentsOf: newestURL, encoding: .utf8),
              !text.isEmpty else {
            return nil
        }
        return text
    }

    func updateBlackboxSessionMarker(memMB: Double, syncFlush: Bool = false) {
        let state = currentURL == nil
            ? "idle"
            : (opticalFlowController.isPaused ? "paused" : "playing")
        let mediaName = currentURL?.lastPathComponent ?? "none"
        CrashBlackboxRecorder.shared.markSessionActive(
            appVersion: AppReleaseInfo.displayVersion,
            state: state,
            media: mediaName,
            timeSeconds: activeCurrentTime,
            memMB: memMB,
            syncFlush: syncFlush
        )
    }

    func appendCrashBlackboxSectionIfAvailable(to report: inout String) {
        guard let crashText = latestCrashReportText() else { return }
        report = "\(crashText)\n\n\(report)"
    }
}
