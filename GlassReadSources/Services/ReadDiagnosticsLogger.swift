import Foundation
import UIKit

/// GlassRead 结构化诊断日志引擎（参考 Legado 调试日志与 GlassMusic AppLogger）
public actor ReadDiagnosticsLogger {
    public static let shared = ReadDiagnosticsLogger()

    public enum Level: String, CaseIterable, Codable, Sendable {
        case debug = "DEBUG"
        case info = "INFO"
        case warn = "WARN"
        case error = "ERROR"
    }

    public enum Category: String, CaseIterable, Codable, Sendable {
        case sync = "SYNC"
        case network = "NET"
        case source = "SOURCE"
        case subscription = "SUB"
        case reader = "READER"
        case ui = "UI"
    }

    public struct Entry: Identifiable, Codable, Hashable, Sendable {
        public let id: UUID
        public let timestamp: String
        public let level: Level
        public let category: Category
        public let message: String
        public let detail: String?

        public init(
            id: UUID = UUID(),
            timestamp: String,
            level: Level,
            category: Category,
            message: String,
            detail: String? = nil
        ) {
            self.id = id
            self.timestamp = timestamp
            self.level = level
            self.category = category
            self.message = message
            self.detail = detail
        }

        public var formatted: String {
            let base = "[\(timestamp)] [\(level.rawValue)] [\(category.rawValue)] \(message)"
            if let detail, !detail.isEmpty {
                return "\(base) | \(detail)"
            }
            return base
        }
    }

    private var entries: [Entry] = []
    private let maxEntries = 1000
    private let formatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss.SSS"
        df.locale = Locale(identifier: "en_US_POSIX")
        return df
    }()

    public init() {}

    public func log(
        _ level: Level = .info,
        category: Category,
        _ message: String,
        detail: String? = nil
    ) {
        let ts = formatter.string(from: Date())
        let entry = Entry(
            timestamp: ts,
            level: level,
            category: category,
            message: message,
            detail: detail
        )
        entries.append(entry)
        if entries.count > maxEntries {
            entries.removeFirst(entries.count - maxEntries)
        }
        persistLine(entry.formatted)
    }

    public func recentEntries(
        levelFilter: Level? = nil,
        categoryFilter: Category? = nil,
        keyword: String = ""
    ) -> [Entry] {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return entries.reversed().filter { entry in
            if let levelFilter, entry.level != levelFilter { return false }
            if let categoryFilter, entry.category != categoryFilter { return false }
            if !trimmed.isEmpty {
                let hay = (entry.message + " " + (entry.detail ?? "") + " " + entry.category.rawValue).lowercased()
                if !hay.contains(trimmed) { return false }
            }
            return true
        }
    }

    public func errorAndWarnCount() -> (errors: Int, warns: Int, total: Int) {
        var errors = 0
        var warns = 0
        for e in entries {
            if e.level == .error { errors += 1 }
            else if e.level == .warn { warns += 1 }
        }
        return (errors, warns, entries.count)
    }

    public func exportText() -> String {
        let info = Bundle.main.infoDictionary
        let ver = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        let header = "=== GlassRead 诊断日志 v\(ver) build \(build) (\(Date().ISO8601Format())) ===\n"
        if !entries.isEmpty {
            let body = entries.map(\.formatted).joined(separator: "\n")
            return header + body + "\n"
        }
        if let url = logFileURL(),
           let raw = try? String(contentsOf: url, encoding: .utf8),
           !raw.isEmpty {
            let lines = raw.components(separatedBy: .newlines).filter { !$0.isEmpty }
            return header + lines.suffix(800).joined(separator: "\n") + "\n"
        }
        return header + "(暂无日志)\n"
    }

    public func writeExportFile() -> URL? {
        let df = DateFormatter()
        df.dateFormat = "yyyyMMdd-HHmmss"
        df.locale = Locale(identifier: "en_US_POSIX")
        let stamp = df.string(from: Date())
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("GlassRead-Diag-\(stamp).txt")
        do {
            try exportText().write(to: fileURL, atomically: true, encoding: .utf8)
            return fileURL
        } catch {
            return nil
        }
    }

    public func clear() {
        entries.removeAll()
        if let url = logFileURL() {
            try? FileManager.default.removeItem(at: url)
        }
    }

    public func logFileURL() -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("GlassRead-diag.log")
    }

    private func persistLine(_ line: String) {
        guard let url = logFileURL() else { return }
        let data = Data((line + "\n").utf8)
        if FileManager.default.fileExists(atPath: url.path) {
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
            }
        } else {
            try? data.write(to: url, options: .atomic)
        }
    }
}

/// 便捷全局日志辅助（非阻塞异步写入）
public enum ReadLog {
    public static func debug(_ category: ReadDiagnosticsLogger.Category, _ message: String, detail: String? = nil) {
        Task { await ReadDiagnosticsLogger.shared.log(.debug, category: category, message, detail: detail) }
    }

    public static func info(_ category: ReadDiagnosticsLogger.Category, _ message: String, detail: String? = nil) {
        Task { await ReadDiagnosticsLogger.shared.log(.info, category: category, message, detail: detail) }
    }

    public static func warn(_ category: ReadDiagnosticsLogger.Category, _ message: String, detail: String? = nil) {
        Task { await ReadDiagnosticsLogger.shared.log(.warn, category: category, message, detail: detail) }
    }

    public static func error(_ category: ReadDiagnosticsLogger.Category, _ message: String, detail: String? = nil) {
        Task { await ReadDiagnosticsLogger.shared.log(.error, category: category, message, detail: detail) }
    }
}

/// iOS 原生分享面板封装（支持微信、隔空投送、文件 App 导出 .txt 日志）
@MainActor
public enum GlassReadSharePresenter {
    public static func present(fileURL: URL) {
        let windowScenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
        let activeScene = windowScenes.first { $0.activationState == .foregroundActive }
            ?? windowScenes.first { $0.activationState == .foregroundInactive }
            ?? windowScenes.first

        guard let scene = activeScene,
              let rootWindow = scene.windows.first(where: \.isKeyWindow) ?? scene.windows.first,
              var topVC = rootWindow.rootViewController else {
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
