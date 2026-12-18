import Foundation

// MARK: - Structured in-app logger for diagnostics & real-device debugging

actor AppLogger {
    static let shared = AppLogger()

    enum Category: String, Sendable {
        case audio = "AUDIO"
        case spotify = "SPOTIFY"
        case lyrics = "LYRICS"
        case metadata = "META"
        case player = "PLAYER"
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
    private let maxEntries = 400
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
        let header = "=== GlassMusic 诊断日志 (\(Date().ISO8601Format())) ===\n"
        let body = entries.map(\.formatted).joined(separator: "\n")
        return header + (body.isEmpty ? "(暂无日志)" : body) + "\n"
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
