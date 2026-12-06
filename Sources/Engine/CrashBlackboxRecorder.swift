import Darwin
import Foundation

struct CrashBlackboxArchive: Sendable {
    let fileURL: URL
    let summary: String
    let fullText: String
    let createdAt: Date
    let isSignalOrExceptionCrash: Bool
}

nonisolated(unsafe) private var gCrashSignalPathCString: UnsafeMutablePointer<CChar>? = nil
nonisolated(unsafe) private var gSignalBacktraceBuffer: UnsafeMutablePointer<UnsafeMutableRawPointer?>? = nil
nonisolated(unsafe) private var gPreviousExceptionHandler: (@convention(c) (NSException) -> Void)? = nil
nonisolated(unsafe) private var gCrashSignalHandlersInstalled: Bool = false

private func writeRawCString(_ fd: Int32, _ ptr: UnsafePointer<CChar>, _ len: Int) {
    guard fd >= 0, len > 0 else { return }
    var remaining = len
    var offset = 0
    while remaining > 0 {
        let written = Darwin.write(fd, ptr.advanced(by: offset), remaining)
        if written <= 0 {
            break
        }
        offset += written
        remaining -= written
    }
}

private func writeStaticASCII(_ fd: Int32, _ text: StaticString) {
    text.withUTF8Buffer { buf in
        guard let base = buf.baseAddress else { return }
        base.withMemoryRebound(to: CChar.self, capacity: buf.count) { cPtr in
            writeRawCString(fd, cPtr, buf.count)
        }
    }
}

private func writeSignalNumberASCII(_ fd: Int32, _ sig: Int32) {
    var value = sig < 0 ? -sig : sig
    var digits: (CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar, CChar) = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    withUnsafeMutableBytes(of: &digits) { rawBuf in
        let base = rawBuf.baseAddress!.assumingMemoryBound(to: CChar.self)
        var idx = rawBuf.count
        if value == 0 {
            idx -= 1
            base[idx] = CChar(48)
        } else {
            while value > 0 && idx > 1 {
                idx -= 1
                base[idx] = CChar(48 + (value % 10))
                value /= 10
            }
            if sig < 0 && idx > 0 {
                idx -= 1
                base[idx] = CChar(45)
            }
        }
        writeRawCString(fd, base.advanced(by: idx), rawBuf.count - idx)
    }
}

private func writeSignalName(_ fd: Int32, _ sig: Int32) {
    switch sig {
    case SIGABRT: writeStaticASCII(fd, "SIGABRT (Abort)")
    case SIGSEGV: writeStaticASCII(fd, "SIGSEGV (Segmentation Fault)")
    case SIGBUS: writeStaticASCII(fd, "SIGBUS (Bus Error)")
    case SIGILL: writeStaticASCII(fd, "SIGILL (Illegal Instruction)")
    case SIGTRAP: writeStaticASCII(fd, "SIGTRAP (Trace/Breakpoint Trap)")
    case SIGFPE: writeStaticASCII(fd, "SIGFPE (Floating-Point Exception)")
    default:
        writeStaticASCII(fd, "SIGNAL_")
        writeSignalNumberASCII(fd, sig)
    }
}

private func blackboxSignalHandler(_ sig: Int32) {
    if let pathPtr = gCrashSignalPathCString {
        let fd = Darwin.open(pathPtr, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        if fd >= 0 {
            writeStaticASCII(fd, "CrashType: POSIX Signal\nSignal: ")
            writeSignalName(fd, sig)
            writeStaticASCII(fd, " (")
            writeSignalNumberASCII(fd, sig)
            writeStaticASCII(fd, ")\nNativeBacktrace:\n")
            if let btBuf = gSignalBacktraceBuffer {
                let frameCount = Darwin.backtrace(btBuf, 64)
                if frameCount > 0 {
                    Darwin.backtrace_symbols_fd(btBuf, frameCount, fd)
                }
            }
            Darwin.close(fd)
        }
    }
    _ = Darwin.signal(sig, SIG_DFL)
    _ = Darwin.raise(sig)
}

private func blackboxUncaughtExceptionHandler(_ exception: NSException) {
    if let pathPtr = gCrashSignalPathCString {
        let fd = Darwin.open(pathPtr, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        if fd >= 0 {
            let reason = exception.reason ?? "(none)"
            let stack = exception.callStackSymbols.joined(separator: "\n")
            let text = "CrashType: Uncaught NSException\nName: \(exception.name.rawValue)\nReason: \(reason)\nCallStack:\n\(stack)\n"
            text.withCString { cPtr in
                writeRawCString(fd, cPtr, strlen(cPtr))
            }
            Darwin.close(fd)
        }
    }
    gPreviousExceptionHandler?(exception)
}

final class CrashBlackboxStore: @unchecked Sendable {
    let directoryURL: URL
    let liveLogURL: URL
    let activeMarkerURL: URL
    let crashSignalURL: URL

    private let ioQueue = DispatchQueue(label: "com.glassmpv.blackbox.io", qos: .utility)
    private let lock = NSLock()
    private static let maxLiveBytes = 256 * 1024
    private static let trimTargetBytes = 128 * 1024
    private static let maxArchivedReports = 10

    private static let stampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    private static let fileStampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    init(directoryURL: URL) {
        self.directoryURL = directoryURL
        self.liveLogURL = directoryURL.appendingPathComponent("live-flight-recorder.log")
        self.activeMarkerURL = directoryURL.appendingPathComponent("active-session.marker")
        self.crashSignalURL = directoryURL.appendingPathComponent("crash-signal.txt")
        try? FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
    }

    static func defaultDirectoryURL() -> URL {
        let fm = FileManager.default
        if let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first {
            let dir = docs.appendingPathComponent("CrashLogs", isDirectory: true)
            if (try? fm.createDirectory(at: dir, withIntermediateDirectories: true)) != nil {
                return dir
            }
        }
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        let fallback = appSupport.appendingPathComponent("CrashLogs", isDirectory: true)
        try? fm.createDirectory(at: fallback, withIntermediateDirectories: true)
        return fallback
    }

    func appendBreadcrumb(category: String, message: String, syncFlush: Bool = false) {
        let stamp = lock.withLock { Self.stampFormatter.string(from: Date()) }
        let line = "[\(stamp)] [\(category)] \(message)\n"
        let work: @Sendable () -> Void = { [liveLogURL, directoryURL] in
            Self.writeBreadcrumbSync(line: line, liveLogURL: liveLogURL, directoryURL: directoryURL)
        }
        if syncFlush {
            ioQueue.sync(execute: work)
        } else {
            ioQueue.async(execute: work)
        }
    }

    private static func writeBreadcrumbSync(line: String, liveLogURL: URL, directoryURL: URL) {
        try? FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        guard let data = line.data(using: .utf8) else { return }
        if !FileManager.default.fileExists(atPath: liveLogURL.path) {
            try? data.write(to: liveLogURL, options: .atomic)
            return
        }
        if let handle = try? FileHandle(forWritingTo: liveLogURL) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
            try? handle.close()
        }
        if let attrs = try? FileManager.default.attributesOfItem(atPath: liveLogURL.path),
           let size = (attrs[.size] as? NSNumber)?.intValue,
           size > maxLiveBytes,
           let fullData = try? Data(contentsOf: liveLogURL) {
            let tail = fullData.suffix(trimTargetBytes)
            try? tail.write(to: liveLogURL, options: .atomic)
        }
    }

    func updateActiveSessionMarker(_ summary: String, syncFlush: Bool = false) {
        let work: @Sendable () -> Void = { [activeMarkerURL, directoryURL] in
            try? FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            try? summary.write(to: activeMarkerURL, atomically: true, encoding: .utf8)
        }
        if syncFlush {
            ioQueue.sync(execute: work)
        } else {
            ioQueue.async(execute: work)
        }
    }

    func clearActiveSessionMarker(syncFlush: Bool = true) {
        let work: @Sendable () -> Void = { [activeMarkerURL] in
            try? FileManager.default.removeItem(at: activeMarkerURL)
        }
        if syncFlush {
            ioQueue.sync(execute: work)
        } else {
            ioQueue.async(execute: work)
        }
    }

    func flushPendingWrites() {
        ioQueue.sync {}
    }

    func listArchivedCrashReports() -> [URL] {
        let items = (try? FileManager.default.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        return items
            .filter { $0.lastPathComponent.hasPrefix("Crash-") && $0.pathExtension == "txt" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    func clearArchivedCrashReports() {
        flushPendingWrites()
        let fm = FileManager.default
        for url in listArchivedCrashReports() {
            try? fm.removeItem(at: url)
        }
        try? fm.removeItem(at: crashSignalURL)
    }

    func inspectAndArchivePreviousCrashIfNeeded(
        appVersion: String,
        persistedLastReportURL: URL? = nil
    ) -> CrashBlackboxArchive? {
        flushPendingWrites()
        let fm = FileManager.default
        let signalText = (try? String(contentsOf: crashSignalURL, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let markerText = (try? String(contentsOf: activeMarkerURL, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let hasSignalCrash = !signalText.isEmpty || fm.fileExists(atPath: crashSignalURL.path)
        let hasUncleanMarker = !markerText.isEmpty || fm.fileExists(atPath: activeMarkerURL.path)

        guard hasSignalCrash || hasUncleanMarker else {
            return nil
        }

        let liveLogRaw = (try? String(contentsOf: liveLogURL, encoding: .utf8)) ?? ""
        let rawTailLines = liveLogRaw
            .split(separator: "\n", omittingEmptySubsequences: true)
            .suffix(180)
            .map(String.init)
        let liveTailLines = DiagnosticLogExporter.compactTimelineLines(rawTailLines)

        let persistedReport = persistedLastReportURL.flatMap {
            try? String(contentsOf: $0, encoding: .utf8)
        }?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        let classification = hasSignalCrash
            ? "🚨 上次运行捕获到异常/信号闪退"
            : "⚠️ 上次运行异常终止（疑似 iOS Jetsam 内存超限或系统强杀）"

        var sections: [String] = [
            "=== GlassMPV Crash Blackbox Report ===",
            "Version: \(appVersion)",
            "ArchivedAt: \(ISO8601DateFormatter().string(from: Date()))",
            "Classification: \(classification)"
        ]
        if !markerText.isEmpty {
            sections.append("")
            sections.append("--- Last Active Session Marker ---")
            sections.append(markerText)
        }
        if !signalText.isEmpty {
            sections.append("")
            sections.append("--- Native Signal / NSException ---")
            sections.append(signalText)
        }
        if !liveTailLines.isEmpty {
            sections.append("")
            sections.append("--- Flight Recorder Breadcrumbs (Last \(liveTailLines.count)) ---")
            sections.append(contentsOf: liveTailLines)
        }
        if !persistedReport.isEmpty {
            sections.append("")
            sections.append("--- Last Persisted Telemetry Snapshot ---")
            sections.append(persistedReport)
        }

        let fullText = sections.joined(separator: "\n")
        let stamp = lock.withLock { Self.fileStampFormatter.string(from: Date()) }
        var archiveURL = directoryURL.appendingPathComponent("Crash-\(stamp).txt")
        if fm.fileExists(atPath: archiveURL.path) {
            archiveURL = directoryURL.appendingPathComponent("Crash-\(stamp)-\(UUID().uuidString.prefix(4)).txt")
        }
        try? fullText.write(to: archiveURL, atomically: true, encoding: .utf8)

        let existingArchives = listArchivedCrashReports()
        if existingArchives.count > Self.maxArchivedReports {
            for obsolete in existingArchives.dropFirst(Self.maxArchivedReports) {
                try? fm.removeItem(at: obsolete)
            }
        }
        try? fm.removeItem(at: crashSignalURL)
        try? fm.removeItem(at: activeMarkerURL)
        try? Data().write(to: liveLogURL, options: .atomic)

        let summaryDetail = hasSignalCrash
            ? (signalText.split(separator: "\n").prefix(2).joined(separator: " · "))
            : (markerText.split(separator: "\n").first.map(String.init) ?? "未正常退出")
        return CrashBlackboxArchive(
            fileURL: archiveURL,
            summary: "\(classification) | \(summaryDetail)",
            fullText: fullText,
            createdAt: Date(),
            isSignalOrExceptionCrash: hasSignalCrash
        )
    }
}

final class CrashBlackboxRecorder: @unchecked Sendable {
    static let shared = CrashBlackboxRecorder()

    let store: CrashBlackboxStore
    private let lock = NSLock()
    private var latestArchiveStorage: CrashBlackboxArchive?

    private init(store: CrashBlackboxStore = CrashBlackboxStore(directoryURL: CrashBlackboxStore.defaultDirectoryURL())) {
        self.store = store
    }

    var latestCrashArchive: CrashBlackboxArchive? {
        lock.lock()
        let archive = latestArchiveStorage
        lock.unlock()
        return archive
    }

    func installAndInspectPreviousSession(appVersion: String, persistedLastReportURL: URL?) {
        let archived = store.inspectAndArchivePreviousCrashIfNeeded(
            appVersion: appVersion,
            persistedLastReportURL: persistedLastReportURL
        )
        lock.lock()
        latestArchiveStorage = archived
        lock.unlock()
        installHandlersIfNeeded()
        store.appendBreadcrumb(category: "app", message: "launch \(appVersion)", syncFlush: false)
    }

    func installHandlersIfNeeded() {
        lock.lock()
        defer { lock.unlock() }
        guard !gCrashSignalHandlersInstalled else { return }
        gCrashSignalHandlersInstalled = true

        let path = store.crashSignalURL.path
        if let dup = strdup(path) {
            gCrashSignalPathCString = dup
        }
        gSignalBacktraceBuffer = UnsafeMutablePointer<UnsafeMutableRawPointer?>.allocate(capacity: 64)
        gPreviousExceptionHandler = NSGetUncaughtExceptionHandler()
        NSSetUncaughtExceptionHandler(blackboxUncaughtExceptionHandler)

        let fatalSignals: [Int32] = [SIGABRT, SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGFPE]
        for sig in fatalSignals {
            _ = Darwin.signal(sig, blackboxSignalHandler)
        }
    }

    func record(category: String, message: String, syncFlush: Bool = false) {
        store.appendBreadcrumb(category: category, message: message, syncFlush: syncFlush)
    }

    func markSessionActive(
        appVersion: String,
        state: String,
        media: String,
        timeSeconds: Double,
        memMB: Double,
        syncFlush: Bool = false
    ) {
        let summary = "version=\(appVersion) | state=\(state) | media=\(media) | t=\(String(format: "%.2f", timeSeconds))s | mem=\(String(format: "%.1f", memMB))MB | updated=\(ISO8601DateFormatter().string(from: Date()))"
        store.updateActiveSessionMarker(summary, syncFlush: syncFlush)
    }

    func markCleanExit() {
        store.appendBreadcrumb(category: "app", message: "cleanExit", syncFlush: true)
        store.clearActiveSessionMarker(syncFlush: true)
    }

    func recordMemoryWarning(memMB: Double) {
        store.appendBreadcrumb(
            category: "mem-warn",
            message: String(format: "didReceiveMemoryWarning appMem=%.1fMB", memMB),
            syncFlush: true
        )
    }

    func archivedCrashFiles() -> [URL] {
        store.listArchivedCrashReports()
    }

    func clearArchivedCrashReports() {
        lock.lock()
        latestArchiveStorage = nil
        lock.unlock()
        store.clearArchivedCrashReports()
    }
}
