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

    func clearArchivedCrashReports() {
        CrashBlackboxRecorder.shared.clearArchivedCrashReports()
        refreshPendingCrashReportState()
    }

    func appendCrashBlackboxSectionIfAvailable(to report: inout String) {
        // 仅当本次启动确实捕获到上次异常终止时才附在报告末尾，并限制内联篇幅以免截断本轮关键遥测与光流日志
        guard let crashText = CrashBlackboxRecorder.shared.latestCrashArchive?.fullText,
              !crashText.isEmpty else {
            return
        }
        let maxInlineChars = 8_000
        let trimmedCrash = crashText.count > maxInlineChars
            ? String(crashText.prefix(maxInlineChars)) + "\n... [已截断，完整崩溃现场请点击「导出崩溃现场」查看]"
            : crashText
        report += "\n\n\(trimmedCrash)"
    }
}
