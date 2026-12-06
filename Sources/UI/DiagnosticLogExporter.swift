import Foundation
import UIKit

/// 诊断报告构造与 .txt 日志文件导出器
enum DiagnosticLogExporter: Sendable {
    static func buildReport(
        version: String,
        deviceInfo: String = "",
        engineName: String,
        playbackState: String,
        resolution: String,
        fpsSummary: String,
        decoderSummary: String,
        is4KGated: Bool,
        telemetrySummary: [String] = [],
        runtimeTimeline: [String] = [],
        uiAuditLogs: [String] = [],
        selfCheck: String,
        hardwareSelfTest: String = "",
        proxyTelemetry: String = "",
        opticalLogs: [String]
    ) -> String {
        var sections: [String] = [
            "GlassMPV \(version)",
            "Generated: \(ISO8601DateFormatter().string(from: Date()))"
        ]
        if !deviceInfo.isEmpty {
            sections.append("Device: \(deviceInfo)")
        }
        sections.append(contentsOf: [
            "Engine: \(engineName)",
            "State: \(playbackState)",
            "Resolution: \(resolution)",
            "FPS: \(fpsSummary)",
            "Decoder: \(decoderSummary)",
            "4K Super-Res Gated: \(is4KGated ? "YES" : "NO")"
        ])
        if !telemetrySummary.isEmpty {
            sections.append("")
            sections.append("--- Interpolation Telemetry ---")
            sections.append(contentsOf: telemetrySummary)
        }
        let compactedTimeline = compactTimelineLines(runtimeTimeline)
        sections.append("")
        if compactedTimeline.count < runtimeTimeline.count {
            sections.append("--- Runtime Telemetry Timeline (\(runtimeTimeline.count), 折叠后 \(compactedTimeline.count)) ---")
        } else {
            sections.append("--- Runtime Telemetry Timeline (\(runtimeTimeline.count)) ---")
        }
        if compactedTimeline.isEmpty {
            sections.append("(no runtime samples captured)")
        } else {
            sections.append(contentsOf: compactedTimeline)
        }
        sections.append("")
        sections.append("--- UI Switch Audit (\(uiAuditLogs.count)) ---")
        if uiAuditLogs.isEmpty {
            sections.append("(no ui switch events)")
        } else {
            sections.append(contentsOf: uiAuditLogs)
        }
        sections.append(contentsOf: [
            "",
            "--- Self Check ---",
            selfCheck.isEmpty ? "(none)" : selfCheck
        ])
        if !hardwareSelfTest.isEmpty {
            sections.append("")
            sections.append("--- Hardware Self-Test Suite ---")
            sections.append(hardwareSelfTest)
        }
        if !proxyTelemetry.isEmpty {
            sections.append("")
            sections.append("--- Proxy & Pipeline Diagnostics ---")
            sections.append(proxyTelemetry)
        }
        sections.append(contentsOf: [
            "",
            "--- Optical Flow Logs (\(opticalLogs.count)) ---"
        ])
        if opticalLogs.isEmpty {
            sections.append("(no optical flow logs)")
        } else {
            sections.append(contentsOf: opticalLogs)
        }
        return sections.joined(separator: "\n")
    }

    static func compactTimelineLines(_ lines: [String]) -> [String] {
        guard lines.count >= 4 else { return lines }
        var out: [String] = []
        var run: [String] = []
        var runKey: String?

        func flushRun() {
            guard !run.isEmpty else { return }
            if runKey != nil && run.count >= 4, let first = run.first, let last = run.last {
                out.append(first)
                out.append("... (已暂停状态折叠 \(run.count - 2) 条重复采样) ...")
                out.append(last)
            } else {
                out.append(contentsOf: run)
            }
            run.removeAll(keepingCapacity: true)
            runKey = nil
        }

        for line in lines {
            if let key = pausedDedupeKey(for: line) {
                if runKey == key {
                    run.append(line)
                } else {
                    flushRun()
                    runKey = key
                    run = [line]
                }
            } else {
                flushRun()
                out.append(line)
            }
        }
        flushRun()
        return out
    }

    private static func pausedDedupeKey(for line: String) -> String? {
        guard line.contains("已暂停") else { return nil }
        var s = line.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasPrefix("["), let endIdx = s.firstIndex(of: "]") {
            let tag = s[s.index(after: s.startIndex)..<endIdx]
            let isPrefixTag = tag == "telemetry" || tag == "ANE" || tag == "ui" || tag == "engine" || tag.contains(":")
            guard isPrefixTag else { break }
            s = String(s[s.index(after: endIdx)...]).trimmingCharacters(in: .whitespaces)
        }
        if let memRange = s.range(of: #" mem=[0-9.]+MB"#, options: .regularExpression) {
            s.removeSubrange(memRange)
        }
        return s.isEmpty ? nil : s
    }

    static func writeLogFile(content: String) throws -> URL {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let stamp = formatter.string(from: Date())
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("GlassMPV-Log-\(stamp).txt")
        try content.write(to: fileURL, atomically: true, encoding: .utf8)
        return fileURL
    }
}

/// 原生系统分享表单调度器，用于导出诊断日志 .txt 文件
@MainActor
enum NativeShareSheetPresenter {
    static func present(fileURL: URL, onError: ((String) -> Void)? = nil) {
        let windowScenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
        let activeScene = windowScenes.first { $0.activationState == .foregroundActive }
            ?? windowScenes.first { $0.activationState == .foregroundInactive }
            ?? windowScenes.first

        guard let scene = activeScene,
              let rootWindow = scene.windows.first(where: \.isKeyWindow) ?? scene.windows.first,
              var topVC = rootWindow.rootViewController else {
            onError?("无法获取当前窗口控制器，无法弹出系统分享面板。")
            return
        }
        while let presented = topVC.presentedViewController, !presented.isBeingDismissed {
            topVC = presented
        }

        let activityVC = UIActivityViewController(activityItems: [fileURL], applicationActivities: nil)
        if let popover = activityVC.popoverPresentationController {
            popover.sourceView = topVC.view
            popover.sourceRect = CGRect(
                x: topVC.view.bounds.midX,
                y: topVC.view.bounds.midY,
                width: 1,
                height: 1
            )
            popover.permittedArrowDirections = []
        }
        topVC.present(activityVC, animated: true)
    }
}
