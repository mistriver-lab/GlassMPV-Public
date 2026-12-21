import Foundation
import UIKit

// MARK: - Structured in-app logger for diagnostics & real-device debugging

actor AppLogger {
    static let shared = AppLogger()

    enum Category: String, Sendable {
        case audio = "AUDIO"
        case spotify = "SPOTIFY"
        case lyrics = "LYRICS"
        case metadata = "META"
        case player = "PLAYER"
        case home = "HOME"
        case account = "ACCOUNT"
    }

    struct Entry: Identifiable, Sendable {
        let id = UUID()
        let timestamp: String
        let category: Category
        let message: String

        var formatted: String {
            "[\(timestamp)] [\(category.rawValue)] \(message)"
        }
    }

    private var entries: [Entry] = []
    private let maxEntries = 800
    private let formatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss.SSS"
        return df
    }()

    func log(_ category: Category, _ message: String) {
        let ts = formatter.string(from: Date())
        let entry = Entry(timestamp: ts, category: category, message: message)
        entries.append(entry)
        if entries.count > maxEntries {
            entries.removeFirst(entries.count - maxEntries)
        }
        persistLine(entry.formatted)
    }

    func recentEntries() -> [Entry] {
        entries.reversed()
    }

    func exportText() -> String {
        let info = Bundle.main.infoDictionary
        let ver = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        let header = "=== GlassMusic 诊断日志 v\(ver) build \(build) (\(Date().ISO8601Format())) ===\n"
        var persistedTail = ""
        if let url = logFileURL(),
           let raw = try? String(contentsOf: url, encoding: .utf8),
           !raw.isEmpty {
            let lines = raw.components(separatedBy: .newlines).filter { !$0.isEmpty }
            let tail = lines.suffix(600).joined(separator: "\n")
            if !tail.isEmpty {
                persistedTail = tail + "\n"
            }
        }
        if !persistedTail.isEmpty {
            return header + persistedTail
        }
        let body = entries.map(\.formatted).joined(separator: "\n")
        return header + (body.isEmpty ? "(暂无日志)" : body) + "\n"
    }

    /// Writes a timestamped `.txt` file in temporaryDirectory so iOS WeChat / AirDrop / Files
    /// can receive it natively as a file attachment (WeChat rejects raw long String shares).
    func writeExportFile() -> URL? {
        let df = DateFormatter()
        df.dateFormat = "yyyyMMdd-HHmmss"
        df.locale = Locale(identifier: "en_US_POSIX")
        let stamp = df.string(from: Date())
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("GlassMusic-Log-\(stamp).txt")
        let content = exportText()
        do {
            try content.write(to: fileURL, atomically: true, encoding: .utf8)
            return fileURL
        } catch {
            return nil
        }
    }

    func clear() {
        entries.removeAll()
        if let url = logFileURL() {
            try? FileManager.default.removeItem(at: url)
        }
    }

    func logFileURL() -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("GlassMusic-diag.log")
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

/// Native UIActivityViewController presenter for sharing `.txt` log files to WeChat, AirDrop, and Files.
@MainActor
enum GlassMusicSharePresenter {
    static func present(fileURL: URL) {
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
