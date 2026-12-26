import Foundation

public struct OfflineCacheStats: Equatable, Sendable {
    public let bookCount: Int
    public let chapterCount: Int
    public let totalBytes: Int64

    public init(bookCount: Int = 0, chapterCount: Int = 0, totalBytes: Int64 = 0) {
        self.bookCount = bookCount
        self.chapterCount = chapterCount
        self.totalBytes = totalBytes
    }

    public var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
    }
}

public struct OfflineDownloadProgress: Equatable, Sendable {
    public let bookKey: String
    public let bookName: String
    public var completed: Int
    public var total: Int
    public var failed: Int
    public var isRunning: Bool
    public var statusText: String

    public var fraction: Double {
        guard total > 0 else { return 0 }
        return min(1.0, max(0.0, Double(completed) / Double(total)))
    }

    public init(
        bookKey: String,
        bookName: String,
        completed: Int = 0,
        total: Int = 0,
        failed: Int = 0,
        isRunning: Bool = false,
        statusText: String = ""
    ) {
        self.bookKey = bookKey
        self.bookName = bookName
        self.completed = completed
        self.total = total
        self.failed = failed
        self.isRunning = isRunning
        self.statusText = statusText
    }
}

/// 磁盘持久化离线章节与目录缓存引擎（actor 隔离，支持断点续下与断网直读）
public actor OfflineChapterCache {
    public static let shared = OfflineChapterCache()

    private let baseDirectory: URL
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(baseDirectory: URL? = nil) {
        if let baseDirectory {
            self.baseDirectory = baseDirectory
        } else {
            let root = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.baseDirectory = root.appendingPathComponent("GlassReadOfflineCache", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: self.baseDirectory, withIntermediateDirectories: true)
    }

    public nonisolated static func safeFileComponent(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let mapped = raw.unicodeScalars.map { scalar -> String in
            if allowed.contains(scalar) {
                return String(scalar)
            }
            return String(format: "_%02X", scalar.value & 0xFF)
        }.joined()
        let trimmed = mapped.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if trimmed.isEmpty { return "empty" }
        return String(trimmed.prefix(120))
    }

    private func bookDirectory(source: String, bookId: String) -> URL {
        let key = Self.safeFileComponent("\(source)__\(bookId)")
        return baseDirectory.appendingPathComponent(key, isDirectory: true)
    }

    private func chapterFileURL(source: String, bookId: String, itemId: String) -> URL {
        let name = Self.safeFileComponent(itemId) + ".json"
        return bookDirectory(source: source, bookId: bookId)
            .appendingPathComponent("chapters", isDirectory: true)
            .appendingPathComponent(name)
    }

    private func catalogFileURL(source: String, bookId: String) -> URL {
        bookDirectory(source: source, bookId: bookId)
            .appendingPathComponent("catalog.json")
    }

    // MARK: - Catalog Persistence

    public func saveCatalog(_ chapters: [ChapterItem], source: String, bookId: String) {
        let dir = bookDirectory(source: source, bookId: bookId)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? encoder.encode(chapters) {
            try? data.write(to: catalogFileURL(source: source, bookId: bookId), options: .atomic)
        }
    }

    public func loadCatalog(source: String, bookId: String) -> [ChapterItem]? {
        let url = catalogFileURL(source: source, bookId: bookId)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? decoder.decode([ChapterItem].self, from: data)
    }

    // MARK: - Chapter Persistence

    public func saveChapter(_ payload: ChapterContentPayload, source: String, bookId: String) {
        let fileURL = chapterFileURL(source: source, bookId: bookId, itemId: payload.itemId)
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? encoder.encode(payload) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    public func loadChapter(source: String, bookId: String, itemId: String) -> ChapterContentPayload? {
        let fileURL = chapterFileURL(source: source, bookId: bookId, itemId: itemId)
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        return try? decoder.decode(ChapterContentPayload.self, from: data)
    }

    public func hasChapter(source: String, bookId: String, itemId: String) -> Bool {
        let fileURL = chapterFileURL(source: source, bookId: bookId, itemId: itemId)
        return FileManager.default.fileExists(atPath: fileURL.path)
    }

    public func cachedItemIds(source: String, bookId: String, candidates: [ChapterItem]) -> Set<String> {
        let chaptersDir = bookDirectory(source: source, bookId: bookId)
            .appendingPathComponent("chapters", isDirectory: true)
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: chaptersDir.path) else {
            return []
        }
        let fileSet = Set(files)
        var result: Set<String> = []
        for ch in candidates where !ch.isVolume {
            let expected = Self.safeFileComponent(ch.itemId) + ".json"
            if fileSet.contains(expected) {
                result.insert(ch.itemId)
            }
        }
        return result
    }

    public func cachedChapterCount(source: String, bookId: String) -> Int {
        let chaptersDir = bookDirectory(source: source, bookId: bookId)
            .appendingPathComponent("chapters", isDirectory: true)
        let files = (try? FileManager.default.contentsOfDirectory(atPath: chaptersDir.path)) ?? []
        return files.filter { $0.hasSuffix(".json") }.count
    }

    // MARK: - Stats & Cleanup

    public func stats() -> OfflineCacheStats {
        let fm = FileManager.default
        guard let bookDirs = try? fm.contentsOfDirectory(
            at: baseDirectory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return OfflineCacheStats()
        }

        var books = 0
        var chapters = 0
        var bytes: Int64 = 0

        for dir in bookDirs {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else { continue }
            books += 1
            if let enumerator = fm.enumerator(
                at: dir,
                includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) {
                for case let fileURL as URL in enumerator {
                    guard let vals = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                          vals.isRegularFile == true else { continue }
                    bytes += Int64(vals.fileSize ?? 0)
                    if fileURL.deletingLastPathComponent().lastPathComponent == "chapters",
                       fileURL.pathExtension == "json" {
                        chapters += 1
                    }
                }
            }
        }

        return OfflineCacheStats(bookCount: books, chapterCount: chapters, totalBytes: bytes)
    }

    public func clearBook(source: String, bookId: String) {
        let dir = bookDirectory(source: source, bookId: bookId)
        try? FileManager.default.removeItem(at: dir)
    }

    public func clearAll() {
        try? FileManager.default.removeItem(at: baseDirectory)
        try? FileManager.default.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
    }
}

/// 批量离线下载管理器（限速顺序/轻量并发，避免触发源站限流）
@MainActor
public final class OfflineDownloadManager: ObservableObject {
    public static let shared = OfflineDownloadManager()

    @Published public private(set) var downloads: [String: OfflineDownloadProgress] = [:]
    private var tasks: [String: Task<Void, Never>] = [:]

    public init() {}

    public func progress(for book: BookItem) -> OfflineDownloadProgress? {
        downloads[book.id]
    }

    public func isDownloading(_ book: BookItem) -> Bool {
        downloads[book.id]?.isRunning == true
    }

    public func cancelDownload(for book: BookItem) {
        tasks[book.id]?.cancel()
        tasks[book.id] = nil
        if var prog = downloads[book.id] {
            prog.isRunning = false
            prog.statusText = "已取消（已缓存 \(prog.completed)/\(prog.total) 章）"
            downloads[book.id] = prog
        }
    }

    public func startDownload(
        book: BookItem,
        chapters: [ChapterItem],
        fromIndex: Int,
        maxCount: Int?,
        account: AccountState,
        showParagraphComments: Bool,
        showChapterReview: Bool,
        onChapterCached: (@MainActor (String) -> Void)? = nil
    ) {
        let bookKey = book.id
        tasks[bookKey]?.cancel()

        let start = max(0, min(fromIndex, chapters.count))
        let slice: ArraySlice<ChapterItem>
        if let maxCount, maxCount > 0 {
            let end = min(chapters.count, start + maxCount)
            slice = chapters[start..<end]
        } else {
            slice = chapters[start..<chapters.count]
        }
        let targets = slice.filter { !$0.isVolume }
        guard !targets.isEmpty else { return }

        downloads[bookKey] = OfflineDownloadProgress(
            bookKey: bookKey,
            bookName: book.cleanDisplayName,
            completed: 0,
            total: targets.count,
            failed: 0,
            isRunning: true,
            statusText: "准备缓存 \(targets.count) 章..."
        )

        ReadLog.info(.reader, "开始离线缓存：\(book.cleanDisplayName)", detail: "目标 \(targets.count) 章（起始 idx=\(start)）")

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await OfflineChapterCache.shared.saveCatalog(chapters, source: book.source, bookId: book.bookId)

            var completed = 0
            var failed = 0
            let host = account.effectiveHost
            let token = account.qtToken
            let deviceId = account.deviceId
            let fanqieSessionId = account.fanqieSessionId

            for chapter in targets {
                if Task.isCancelled { break }

                let already = await OfflineChapterCache.shared.hasChapter(
                    source: book.source,
                    bookId: book.bookId,
                    itemId: chapter.itemId
                )
                if already {
                    completed += 1
                    self.downloads[bookKey] = OfflineDownloadProgress(
                        bookKey: bookKey,
                        bookName: book.cleanDisplayName,
                        completed: completed,
                        total: targets.count,
                        failed: failed,
                        isRunning: true,
                        statusText: "缓存中 \(completed)/\(targets.count)（跳过已缓存）"
                    )
                    continue
                }

                do {
                    let (fetched, _) = try await DahuilangClient.shared.fetchChapterContent(
                        bookId: book.bookId,
                        itemId: chapter.itemId,
                        title: chapter.title,
                        source: chapter.source,
                        tab: chapter.tab,
                        enableReview: showParagraphComments,
                        includeChapterReview: showChapterReview,
                        fanqieSessionId: fanqieSessionId,
                        host: host,
                        token: token,
                        deviceId: deviceId
                    )
                    await OfflineChapterCache.shared.saveChapter(fetched, source: book.source, bookId: book.bookId)
                    completed += 1
                    onChapterCached?(chapter.itemId)
                } catch {
                    failed += 1
                    ReadLog.warn(.reader, "离线缓存单章失败：\(chapter.title)", detail: error.localizedDescription)
                }

                self.downloads[bookKey] = OfflineDownloadProgress(
                    bookKey: bookKey,
                    bookName: book.cleanDisplayName,
                    completed: completed,
                    total: targets.count,
                    failed: failed,
                    isRunning: true,
                    statusText: "缓存中 \(completed)/\(targets.count)\(failed > 0 ? "（失败 \(failed)）" : "")"
                )

                // 轻度节流，防止触发节点限流
                try? await Task.sleep(for: .milliseconds(120))
            }

            if !Task.isCancelled {
                let summary = failed == 0
                    ? "缓存完成：共 \(completed) 章"
                    : "缓存结束：成功 \(completed) 章，失败 \(failed) 章"
                self.downloads[bookKey] = OfflineDownloadProgress(
                    bookKey: bookKey,
                    bookName: book.cleanDisplayName,
                    completed: completed,
                    total: targets.count,
                    failed: failed,
                    isRunning: false,
                    statusText: summary
                )
                ReadLog.info(.reader, "离线缓存结束：\(book.cleanDisplayName)", detail: summary)
            }
            self.tasks[bookKey] = nil
        }

        tasks[bookKey] = task
    }
}
