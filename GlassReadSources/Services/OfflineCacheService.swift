import Foundation
import Network

public enum ChapterCacheTier: String, Codable, Sendable {
    /// L2 temporary browsing cache in Caches/ (subject to LRU quota eviction).
    case ephemeral
    /// L3 user-requested permanent offline books in Application Support/ (excluded from iCloud backup, never auto-purged by iOS).
    case permanent
}

public struct CachePolicySettings: Codable, Equatable, Sendable {
    public var autoPrefetchAheadCount: Int = 5
    public var temporaryCacheLimitMB: Int = 300
    public var wifiOnlyBatchDownload: Bool = false
    public var catalogTTLMinutes: Int = 30

    public static let prefetchOptions: [Int] = [0, 3, 5, 10]
    public static let cacheLimitOptionsMB: [Int] = [100, 300, 500, 1024]

    public var temporaryCacheLimitBytes: Int64 {
        Int64(max(50, temporaryCacheLimitMB)) * 1024 * 1024
    }

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.autoPrefetchAheadCount = try c.decodeIfPresent(Int.self, forKey: .autoPrefetchAheadCount) ?? 5
        self.temporaryCacheLimitMB = try c.decodeIfPresent(Int.self, forKey: .temporaryCacheLimitMB) ?? 300
        self.wifiOnlyBatchDownload = try c.decodeIfPresent(Bool.self, forKey: .wifiOnlyBatchDownload) ?? false
        self.catalogTTLMinutes = try c.decodeIfPresent(Int.self, forKey: .catalogTTLMinutes) ?? 30
    }
}

public struct OfflineCacheStats: Equatable, Sendable {
    public let bookCount: Int
    public let chapterCount: Int
    public let totalBytes: Int64
    public let temporaryBytes: Int64
    public let permanentBytes: Int64
    public let coverBytes: Int64
    public let coverImageCount: Int

    public init(
        bookCount: Int = 0,
        chapterCount: Int = 0,
        totalBytes: Int64 = 0,
        temporaryBytes: Int64 = 0,
        permanentBytes: Int64 = 0,
        coverBytes: Int64 = 0,
        coverImageCount: Int = 0
    ) {
        self.bookCount = bookCount
        self.chapterCount = chapterCount
        self.totalBytes = totalBytes
        self.temporaryBytes = temporaryBytes
        self.permanentBytes = permanentBytes
        self.coverBytes = coverBytes
        self.coverImageCount = coverImageCount
    }

    public var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
    }

    public var formattedTemporarySize: String {
        ByteCountFormatter.string(fromByteCount: temporaryBytes, countStyle: .file)
    }

    public var formattedPermanentSize: String {
        ByteCountFormatter.string(fromByteCount: permanentBytes, countStyle: .file)
    }

    public var formattedCoverSize: String {
        ByteCountFormatter.string(fromByteCount: coverBytes, countStyle: .file)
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

/// Dirty-chapter content gate: rejects empty, login-expired, or anti-crawl placeholder payloads
/// so bad network responses never poison the local cache.
public enum ChapterContentValidator {
    private static let dirtyMarkers: [String] = [
        "正在手打中",
        "章节内容获取失败",
        "暂无正文",
        "请先登录",
        "请登录后阅读",
        "登录已过期",
        "cookie失效",
        "session已过期",
        "网络异常",
        "防盗章节"
    ]

    public static func isCacheable(_ payload: ChapterContentPayload) -> Bool {
        guard !payload.paragraphs.isEmpty else { return false }
        let combined = payload.paragraphs
            .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined()
        guard !combined.isEmpty else { return false }

        let lowered = combined.lowercased()
        if combined.count < 80 {
            for marker in dirtyMarkers where lowered.contains(marker) {
                return false
            }
        }
        return true
    }
}

/// Lightweight network interface guard for Wi-Fi-only batch download protection.
public final class NetworkPathGuard: @unchecked Sendable {
    public static let shared = NetworkPathGuard()

    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "com.glassmpv.read.netpath")
    private let lock = NSLock()
    private var _isOnWiFiOrWired: Bool = true

    public init() {
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let ok = path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet) || !path.isExpensive
            self.updateStatus(ok)
        }
        monitor.start(queue: queue)
    }

    private func updateStatus(_ ok: Bool) {
        lock.lock()
        _isOnWiFiOrWired = ok
        lock.unlock()
    }

    public var isOnWiFiOrUnmetered: Bool {
        lock.lock()
        let val = _isOnWiFiOrWired
        lock.unlock()
        return val
    }
}

/// 3-tier chapter & catalog cache engine:
/// - L1: Bounded in-memory LRU cache (instant page flips)
/// - L2: Temporary disk cache in `Caches/` with configurable LRU quota
/// - L3: Permanent offline books in `Application Support/` (`isExcludedFromBackup = true`)
public actor OfflineChapterCache {
    public static let shared = OfflineChapterCache()

    private struct MemoryEntry {
        let payload: ChapterContentPayload
        var accessedAt: Date
    }

    private struct CatalogEnvelope: Codable {
        let savedAt: Date
        let chapters: [ChapterItem]
    }

    private let tempDirectory: URL
    private let permanentDirectory: URL
    private let legacyDirectory: URL?
    private let ownsSharedCoverCache: Bool
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    private var memoryCache: [String: MemoryEntry] = [:]
    private let maxMemoryEntries = 60
    private var temporaryQuotaBytes: Int64 = 300 * 1024 * 1024
    private var ephemeralWritesSinceQuotaCheck: Int = 0
    private var lastQuotaCheckAt: Date = .distantPast
    private let quotaCheckIntervalWrites: Int = 20
    private let quotaCheckIntervalSeconds: TimeInterval = 60

    public init(
        baseDirectory: URL? = nil,
        temporaryDirectory: URL? = nil,
        permanentDirectory: URL? = nil,
        temporaryQuotaBytes: Int64 = 300 * 1024 * 1024
    ) {
        self.temporaryQuotaBytes = max(1024 * 1024, temporaryQuotaBytes)

        if let temporaryDirectory, let permanentDirectory {
            self.tempDirectory = temporaryDirectory
            self.permanentDirectory = permanentDirectory
            self.legacyDirectory = nil
            self.ownsSharedCoverCache = false
        } else if let baseDirectory {
            self.tempDirectory = baseDirectory.appendingPathComponent("temp", isDirectory: true)
            self.permanentDirectory = baseDirectory.appendingPathComponent("permanent", isDirectory: true)
            self.legacyDirectory = nil
            self.ownsSharedCoverCache = false
        } else {
            let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? caches
            self.tempDirectory = caches.appendingPathComponent("GlassReadTempCache", isDirectory: true)
            self.permanentDirectory = appSupport.appendingPathComponent("GlassReadOfflineBooks", isDirectory: true)
            self.legacyDirectory = caches.appendingPathComponent("GlassReadOfflineCache", isDirectory: true)
            self.ownsSharedCoverCache = true
        }

        try? FileManager.default.createDirectory(at: self.tempDirectory, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: self.permanentDirectory, withIntermediateDirectories: true)
        Self.markExcludedFromBackup(self.permanentDirectory)
    }

    private static func markExcludedFromBackup(_ url: URL) {
        var mutable = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutable.setResourceValues(values)
    }

    public func updateTemporaryQuota(bytes: Int64) {
        temporaryQuotaBytes = max(1024 * 1024, bytes)
        enforceTemporaryQuota()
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

    private func memoryKey(source: String, bookId: String, itemId: String) -> String {
        "\(source)::\(bookId)::\(itemId)"
    }

    private func rootDirectory(for tier: ChapterCacheTier) -> URL {
        tier == .permanent ? permanentDirectory : tempDirectory
    }

    private func bookDirectory(root: URL, source: String, bookId: String) -> URL {
        let key = Self.safeFileComponent("\(source)__\(bookId)")
        return root.appendingPathComponent(key, isDirectory: true)
    }

    private func chapterFileURL(root: URL, source: String, bookId: String, itemId: String) -> URL {
        let name = Self.safeFileComponent(itemId) + ".json"
        return bookDirectory(root: root, source: source, bookId: bookId)
            .appendingPathComponent("chapters", isDirectory: true)
            .appendingPathComponent(name)
    }

    private func catalogFileURL(root: URL, source: String, bookId: String) -> URL {
        bookDirectory(root: root, source: source, bookId: bookId)
            .appendingPathComponent("catalog.json")
    }

    // MARK: - Catalog Persistence (with TTL support)

    public func saveCatalog(
        _ chapters: [ChapterItem],
        source: String,
        bookId: String,
        tier: ChapterCacheTier = .ephemeral
    ) {
        guard !chapters.isEmpty else { return }
        let root = rootDirectory(for: tier)
        let dir = bookDirectory(root: root, source: source, bookId: bookId)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let envelope = CatalogEnvelope(savedAt: Date(), chapters: chapters)
        if let data = try? encoder.encode(envelope) {
            try? data.write(to: catalogFileURL(root: root, source: source, bookId: bookId), options: .atomic)
        }
    }

    public func loadCatalog(
        source: String,
        bookId: String,
        maxAgeMinutes: Int? = nil
    ) -> [ChapterItem]? {
        let candidates = [permanentDirectory, tempDirectory, legacyDirectory].compactMap { $0 }
        for root in candidates {
            let url = catalogFileURL(root: root, source: source, bookId: bookId)
            guard let data = try? Data(contentsOf: url) else { continue }
            if let envelope = try? decoder.decode(CatalogEnvelope.self, from: data) {
                if let maxAgeMinutes,
                   Date().timeIntervalSince(envelope.savedAt) > Double(maxAgeMinutes * 60) {
                    continue
                }
                return envelope.chapters
            }
            // Legacy raw [ChapterItem] array fallback
            if let legacyList = try? decoder.decode([ChapterItem].self, from: data), maxAgeMinutes == nil {
                return legacyList
            }
        }
        return nil
    }

    // MARK: - Chapter Persistence (L1 -> L3 -> L2 -> Legacy)

    @discardableResult
    public func saveChapter(
        _ payload: ChapterContentPayload,
        source: String,
        bookId: String,
        tier: ChapterCacheTier = .ephemeral
    ) -> Bool {
        guard ChapterContentValidator.isCacheable(payload) else {
            ReadLog.warn(.reader, "拦截脏章节写入缓存：\(payload.title)", detail: "paragraphs=\(payload.paragraphs.count)")
            return false
        }
        storeInMemory(payload, source: source, bookId: bookId)

        let root = rootDirectory(for: tier)
        let fileURL = chapterFileURL(root: root, source: source, bookId: bookId, itemId: payload.itemId)
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? encoder.encode(payload) {
            try? data.write(to: fileURL, options: .atomic)
            if tier == .ephemeral {
                ephemeralWritesSinceQuotaCheck += 1
                let shouldForceSmallQuota = temporaryQuotaBytes <= 2 * 1024 * 1024
                let dueByCount = ephemeralWritesSinceQuotaCheck >= quotaCheckIntervalWrites
                let dueByTime = Date().timeIntervalSince(lastQuotaCheckAt) >= quotaCheckIntervalSeconds
                if shouldForceSmallQuota || dueByCount || dueByTime {
                    enforceTemporaryQuota()
                }
            } else {
                // Promote out of temp copy if promoted to permanent library to avoid duplicate bytes.
                let tempCopy = chapterFileURL(root: tempDirectory, source: source, bookId: bookId, itemId: payload.itemId)
                try? FileManager.default.removeItem(at: tempCopy)
            }
            return true
        }
        return false
    }

    public func loadChapter(source: String, bookId: String, itemId: String) -> ChapterContentPayload? {
        let key = memoryKey(source: source, bookId: bookId, itemId: itemId)
        if var hit = memoryCache[key] {
            hit.accessedAt = Date()
            memoryCache[key] = hit
            return hit.payload
        }

        let roots = [permanentDirectory, tempDirectory, legacyDirectory].compactMap { $0 }
        for root in roots {
            let fileURL = chapterFileURL(root: root, source: source, bookId: bookId, itemId: itemId)
            guard let data = try? Data(contentsOf: fileURL),
                  let decoded = try? decoder.decode(ChapterContentPayload.self, from: data) else {
                continue
            }
            guard ChapterContentValidator.isCacheable(decoded) else {
                // Auto-purge poisoned legacy cache file on read.
                try? FileManager.default.removeItem(at: fileURL)
                continue
            }
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: fileURL.path)
            storeInMemory(decoded, source: source, bookId: bookId)
            return decoded
        }
        return nil
    }

    public func hasChapter(source: String, bookId: String, itemId: String, permanentOnly: Bool = false) -> Bool {
        if !permanentOnly, memoryCache[memoryKey(source: source, bookId: bookId, itemId: itemId)] != nil {
            return true
        }
        let roots = permanentOnly
            ? [permanentDirectory]
            : [permanentDirectory, tempDirectory, legacyDirectory].compactMap { $0 }
        return roots.contains { root in
            FileManager.default.fileExists(atPath: chapterFileURL(root: root, source: source, bookId: bookId, itemId: itemId).path)
        }
    }

    public func invalidateChapter(source: String, bookId: String, itemId: String) {
        memoryCache.removeValue(forKey: memoryKey(source: source, bookId: bookId, itemId: itemId))
        let roots = [permanentDirectory, tempDirectory, legacyDirectory].compactMap { $0 }
        for root in roots {
            let url = chapterFileURL(root: root, source: source, bookId: bookId, itemId: itemId)
            try? FileManager.default.removeItem(at: url)
        }
    }

    public func cachedItemIds(source: String, bookId: String, candidates: [ChapterItem]) -> Set<String> {
        var fileSet: Set<String> = []
        let roots = [permanentDirectory, tempDirectory, legacyDirectory].compactMap { $0 }
        for root in roots {
            let chaptersDir = bookDirectory(root: root, source: source, bookId: bookId)
                .appendingPathComponent("chapters", isDirectory: true)
            if let files = try? FileManager.default.contentsOfDirectory(atPath: chaptersDir.path) {
                fileSet.formUnion(files)
            }
        }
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
        var names: Set<String> = []
        let roots = [permanentDirectory, tempDirectory, legacyDirectory].compactMap { $0 }
        for root in roots {
            let chaptersDir = bookDirectory(root: root, source: source, bookId: bookId)
                .appendingPathComponent("chapters", isDirectory: true)
            let files = (try? FileManager.default.contentsOfDirectory(atPath: chaptersDir.path)) ?? []
            names.formUnion(files.filter { $0.hasSuffix(".json") })
        }
        return names.count
    }

    // MARK: - L1 & L2 Eviction

    private func storeInMemory(_ payload: ChapterContentPayload, source: String, bookId: String) {
        let key = memoryKey(source: source, bookId: bookId, itemId: payload.itemId)
        memoryCache[key] = MemoryEntry(payload: payload, accessedAt: Date())
        if memoryCache.count > maxMemoryEntries {
            let sortedKeys = memoryCache.sorted { $0.value.accessedAt < $1.value.accessedAt }
            let removeCount = memoryCache.count - (maxMemoryEntries * 3 / 4)
            for idx in 0..<max(0, removeCount) {
                memoryCache.removeValue(forKey: sortedKeys[idx].key)
            }
        }
    }

    public func enforceTemporaryQuota() {
        ephemeralWritesSinceQuotaCheck = 0
        lastQuotaCheckAt = Date()
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: tempDirectory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }
        var files: [(url: URL, size: Int64, modified: Date)] = []
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let vals = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]),
                  vals.isRegularFile == true else { continue }
            let size = Int64(vals.fileSize ?? 0)
            total += size
            files.append((fileURL, size, vals.contentModificationDate ?? .distantPast))
        }
        guard total > temporaryQuotaBytes else { return }
        files.sort { $0.modified < $1.modified }
        let target = Int64(Double(temporaryQuotaBytes) * 0.80)
        for item in files where total > target {
            try? fm.removeItem(at: item.url)
            total -= item.size
        }
    }

    // MARK: - Stats & Cleanup

    public func stats(includeCoverCache: Bool = true) async -> OfflineCacheStats {
        let tempScan = scanRoot(tempDirectory)
        let permScan = scanRoot(permanentDirectory)
        let legacyScan: (bookKeys: Set<String>, chapters: Int, bytes: Int64) = legacyDirectory.map { scanRoot($0) } ?? (bookKeys: [], chapters: 0, bytes: 0)
        let coverStats = (includeCoverCache && ownsSharedCoverCache) ? await CoverImageCache.shared.stats() : CoverCacheStats()

        let uniqueBooks = tempScan.bookKeys.union(permScan.bookKeys).union(legacyScan.bookKeys)
        let tempTotal = tempScan.bytes + legacyScan.bytes
        return OfflineCacheStats(
            bookCount: uniqueBooks.count,
            chapterCount: tempScan.chapters + permScan.chapters + legacyScan.chapters,
            totalBytes: tempTotal + permScan.bytes + coverStats.totalBytes,
            temporaryBytes: tempTotal,
            permanentBytes: permScan.bytes,
            coverBytes: coverStats.totalBytes,
            coverImageCount: coverStats.imageCount
        )
    }

    private func scanRoot(_ root: URL) -> (bookKeys: Set<String>, chapters: Int, bytes: Int64) {
        let fm = FileManager.default
        guard let bookDirs = try? fm.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return ([], 0, 0)
        }
        var bookKeys: Set<String> = []
        var chapters = 0
        var bytes: Int64 = 0

        for dir in bookDirs {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else { continue }
            var dirChapters = 0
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
                        dirChapters += 1
                    }
                }
            }
            if dirChapters > 0 {
                bookKeys.insert(dir.lastPathComponent)
                chapters += dirChapters
            }
        }
        return (bookKeys, chapters, bytes)
    }

    public struct CachedChapterSearchHit: Identifiable, Hashable, Sendable {
        public let id: String
        public let chapterIndex: Int
        public let chapterItemId: String
        public let chapterTitle: String
        public let charOffset: Int
        public let snippet: String

        public init(
            chapterIndex: Int,
            chapterItemId: String,
            chapterTitle: String,
            charOffset: Int,
            snippet: String
        ) {
            self.id = "\(chapterItemId)::\(charOffset)"
            self.chapterIndex = chapterIndex
            self.chapterItemId = chapterItemId
            self.chapterTitle = chapterTitle
            self.charOffset = charOffset
            self.snippet = snippet
        }
    }

    /// 在已缓存的章节正文中做离屏全文关键词检索（支持中文/忽略大小写），用于目录页「全文搜索」。
    public func searchCachedChapters(
        source: String,
        bookId: String,
        chapters: [ChapterItem],
        query: String,
        maxResults: Int = 60
    ) -> [CachedChapterSearchHit] {
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty, maxResults > 0 else { return [] }
        var hits: [CachedChapterSearchHit] = []
        hits.reserveCapacity(min(maxResults, 32))

        for (idx, chapter) in chapters.enumerated() where !chapter.isVolume {
            if hits.count >= maxResults { break }
            guard let payload = loadChapter(source: source, bookId: bookId, itemId: chapter.itemId) else {
                continue
            }
            let fullText = payload.paragraphs.map(\.text).joined(separator: "\n")
            let nsFull = fullText as NSString
            var searchLoc = 0
            var perChapterHits = 0
            while searchLoc < nsFull.length && perChapterHits < 3 && hits.count < maxResults {
                let remaining = NSRange(location: searchLoc, length: nsFull.length - searchLoc)
                let found = nsFull.range(of: keyword, options: [.caseInsensitive], range: remaining)
                if found.location == NSNotFound { break }
                let start = max(0, found.location - 20)
                let end = min(nsFull.length, found.location + found.length + 34)
                let snippet = nsFull
                    .substring(with: NSRange(location: start, length: end - start))
                    .replacingOccurrences(of: "\n", with: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                hits.append(
                    CachedChapterSearchHit(
                        chapterIndex: idx,
                        chapterItemId: chapter.itemId,
                        chapterTitle: chapter.title,
                        charOffset: found.location,
                        snippet: snippet
                    )
                )
                perChapterHits += 1
                searchLoc = found.location + max(1, found.length)
            }
        }
        return hits
    }

    public func clearBook(source: String, bookId: String) {
        let prefix = "\(source)::\(bookId)::"
        memoryCache = memoryCache.filter { !$0.key.hasPrefix(prefix) }
        for root in [permanentDirectory, tempDirectory, legacyDirectory].compactMap({ $0 }) {
            try? FileManager.default.removeItem(at: bookDirectory(root: root, source: source, bookId: bookId))
        }
    }

    public func clearTemporaryCache() async {
        memoryCache.removeAll()
        try? FileManager.default.removeItem(at: tempDirectory)
        try? FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        if let legacyDirectory {
            try? FileManager.default.removeItem(at: legacyDirectory)
        }
        await CoverImageCache.shared.clearAll()
    }

    public func clearAll() async {
        memoryCache.removeAll()
        for root in [permanentDirectory, tempDirectory, legacyDirectory].compactMap({ $0 }) {
            try? FileManager.default.removeItem(at: root)
        }
        try? FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: permanentDirectory, withIntermediateDirectories: true)
        Self.markExcludedFromBackup(permanentDirectory)
        await CoverImageCache.shared.clearAll()
    }
}

/// Single-Flight chapter fetch coordinator: deduplicates concurrent requests for the same chapter
/// across foreground reading, auto-prefetching, continuous scrolling, and batch downloads.
public actor ChapterFetchCoordinator {
    public static let shared = ChapterFetchCoordinator()

    private var inFlight: [String: Task<(ChapterContentPayload, String?), Error>] = [:]

    public init() {}

    public func fetchChapter(
        bookSource: String,
        bookId: String,
        chapter: ChapterItem,
        account: AccountState,
        enableReview: Bool,
        includeChapterReview: Bool,
        tier: ChapterCacheTier = .ephemeral,
        forceRefresh: Bool = false,
        cache: OfflineChapterCache = .shared,
        fetcher: (@Sendable () async throws -> (ChapterContentPayload, String?))? = nil
    ) async throws -> (payload: ChapterContentPayload, usedHost: String?, fromCache: Bool) {
        let key = "\(bookSource)::\(bookId)::\(chapter.itemId)"

        if forceRefresh {
            inFlight[key]?.cancel()
            inFlight[key] = nil
            await cache.invalidateChapter(source: bookSource, bookId: bookId, itemId: chapter.itemId)
        } else if let cached = await cache.loadChapter(source: bookSource, bookId: bookId, itemId: chapter.itemId) {
            if tier == .permanent {
                let alreadyPerm = await cache.hasChapter(source: bookSource, bookId: bookId, itemId: chapter.itemId, permanentOnly: true)
                if !alreadyPerm {
                    _ = await cache.saveChapter(cached, source: bookSource, bookId: bookId, tier: .permanent)
                }
            }
            return (cached, nil, true)
        }

        if let existing = inFlight[key] {
            let (payload, host) = try await existing.value
            return (payload, host, false)
        }

        let task = Task<(ChapterContentPayload, String?), Error> {
            if let fetcher {
                return try await fetcher()
            }
            let (fetched, usedHost) = try await DahuilangClient.shared.fetchChapterContent(
                bookId: bookId,
                itemId: chapter.itemId,
                title: chapter.title,
                source: chapter.source,
                tab: chapter.tab,
                enableReview: enableReview,
                includeChapterReview: includeChapterReview,
                fanqieSessionId: account.fanqieSessionId,
                host: account.effectiveHost,
                token: account.qtToken,
                deviceId: account.deviceId
            )
            return (fetched, usedHost)
        }
        inFlight[key] = task
        defer { inFlight[key] = nil }

        let (fetched, usedHost) = try await task.value
        _ = await cache.saveChapter(fetched, source: bookSource, bookId: bookId, tier: tier)
        return (fetched, usedHost, false)
    }
}

/// Persisted batch download checkpoint so interrupted downloads can resume or retry failed chapters.
public struct PersistedDownloadRecord: Codable, Equatable, Sendable {
    public let bookKey: String
    public let bookName: String
    public let source: String
    public let bookId: String
    public var remainingItemIds: [String]
    public var failedItemIds: [String]
    public var totalCount: Int
    public var updatedAt: Date
}

/// 批量离线下载管理器（L3 永久离线、Wi-Fi 保护、单章自动重试、断点持久化记录）
@MainActor
public final class OfflineDownloadManager: ObservableObject {
    public static let shared = OfflineDownloadManager()

    @Published public private(set) var downloads: [String: OfflineDownloadProgress] = [:]
    @Published public private(set) var pendingRecords: [PersistedDownloadRecord] = []
    @Published public var policy: CachePolicySettings {
        didSet {
            persistPolicy()
            let limitBytes = policy.temporaryCacheLimitBytes
            Task { await OfflineChapterCache.shared.updateTemporaryQuota(bytes: limitBytes) }
        }
    }

    private var tasks: [String: Task<Void, Never>] = [:]
    private let policyKey = "glassread.cache.policy.v1"
    private let queueFileURL: URL
    private let maxConcurrentChapters = 3

    public init() {
        if let data = UserDefaults.standard.data(forKey: policyKey),
           let decoded = try? JSONDecoder().decode(CachePolicySettings.self, from: data) {
            self.policy = decoded
        } else {
            self.policy = CachePolicySettings()
        }
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = appSupport.appendingPathComponent("GlassReadOfflineBooks", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.queueFileURL = dir.appendingPathComponent("download_queue.json")
        self.pendingRecords = Array(loadQueueRecords().values).sorted { $0.updatedAt > $1.updatedAt }
        let limitBytes = self.policy.temporaryCacheLimitBytes
        Task { await OfflineChapterCache.shared.updateTemporaryQuota(bytes: limitBytes) }
    }

    public func restorePolicy(_ incoming: CachePolicySettings) {
        self.policy = incoming
    }

    private func persistPolicy() {
        if let data = try? JSONEncoder().encode(policy) {
            UserDefaults.standard.set(data, forKey: policyKey)
        }
    }

    private func refreshPendingRecords() {
        pendingRecords = Array(loadQueueRecords().values)
            .filter { !$0.remainingItemIds.isEmpty || !$0.failedItemIds.isEmpty }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    private func saveQueueRecord(_ record: PersistedDownloadRecord?) {
        var all = loadQueueRecords()
        if let record {
            all[record.bookKey] = record
        }
        if let data = try? JSONEncoder().encode(all) {
            try? data.write(to: queueFileURL, options: .atomic)
        }
        refreshPendingRecords()
    }

    private func removeQueueRecord(bookKey: String) {
        var all = loadQueueRecords()
        all.removeValue(forKey: bookKey)
        if let data = try? JSONEncoder().encode(all) {
            try? data.write(to: queueFileURL, options: .atomic)
        }
        refreshPendingRecords()
    }

    public func discardPendingRecord(bookKey: String) {
        tasks[bookKey]?.cancel()
        tasks[bookKey] = nil
        removeQueueRecord(bookKey: bookKey)
    }

    public func loadQueueRecords() -> [String: PersistedDownloadRecord] {
        guard let data = try? Data(contentsOf: queueFileURL),
              let decoded = try? JSONDecoder().decode([String: PersistedDownloadRecord].self, from: data) else {
            return [:]
        }
        return decoded
    }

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
            prog.statusText = "已取消（已永久离线 \(prog.completed)/\(prog.total) 章）"
            downloads[book.id] = prog
        }
        removeQueueRecord(bookKey: book.id)
    }

    @discardableResult
    public func startDownload(
        book: BookItem,
        chapters: [ChapterItem],
        fromIndex: Int,
        maxCount: Int?,
        account: AccountState,
        showParagraphComments: Bool,
        showChapterReview: Bool,
        onChapterCached: (@MainActor (String) -> Void)? = nil
    ) -> Bool {
        let start = max(0, min(fromIndex, chapters.count))
        let slice: ArraySlice<ChapterItem>
        if let maxCount, maxCount > 0 {
            let end = min(chapters.count, start + maxCount)
            slice = chapters[start..<end]
        } else {
            slice = chapters[start..<chapters.count]
        }
        let targets = slice.filter { !$0.isVolume }
        return startDownloadTargets(
            book: book,
            fullCatalog: chapters,
            targets: targets,
            account: account,
            showParagraphComments: showParagraphComments,
            showChapterReview: showChapterReview,
            onChapterCached: onChapterCached
        )
    }

    /// 恢复中断的离线任务或重试之前失败的章节（从本地目录缓存匹配目标 itemId）。
    @discardableResult
    public func resumePendingRecord(
        _ record: PersistedDownloadRecord,
        retryFailedOnly: Bool = false,
        account: AccountState,
        showParagraphComments: Bool = true,
        showChapterReview: Bool = true
    ) async -> Bool {
        let targetIds = retryFailedOnly
            ? record.failedItemIds
            : (record.remainingItemIds + record.failedItemIds)
        let idSet = Set(targetIds)
        guard !idSet.isEmpty else {
            removeQueueRecord(bookKey: record.bookKey)
            return false
        }
        var catalog = await OfflineChapterCache.shared.loadCatalog(
            source: record.source,
            bookId: record.bookId,
            maxAgeMinutes: nil
        ) ?? []
        if catalog.isEmpty {
            if let (fetched, _) = try? await DahuilangClient.shared.fetchCatalog(
                bookId: record.bookId,
                source: record.source,
                tab: "小说",
                host: account.effectiveHost,
                token: account.qtToken,
                deviceId: account.deviceId
            ) {
                catalog = fetched
            }
        }
        let targets = catalog.filter { !$0.isVolume && idSet.contains($0.itemId) }
        guard !targets.isEmpty else {
            removeQueueRecord(bookKey: record.bookKey)
            return false
        }
        let book = BookItem(
            bookId: record.bookId,
            name: record.bookName,
            author: "",
            source: record.source
        )
        return startDownloadTargets(
            book: book,
            fullCatalog: catalog,
            targets: targets,
            account: account,
            showParagraphComments: showParagraphComments,
            showChapterReview: showChapterReview
        )
    }

    @discardableResult
    private func startDownloadTargets(
        book: BookItem,
        fullCatalog: [ChapterItem],
        targets: [ChapterItem],
        account: AccountState,
        showParagraphComments: Bool,
        showChapterReview: Bool,
        onChapterCached: (@MainActor (String) -> Void)? = nil
    ) -> Bool {
        if policy.wifiOnlyBatchDownload && !NetworkPathGuard.shared.isOnWiFiOrUnmetered {
            downloads[book.id] = OfflineDownloadProgress(
                bookKey: book.id,
                bookName: book.cleanDisplayName,
                completed: 0,
                total: 0,
                failed: 0,
                isRunning: false,
                statusText: "已开启「仅 Wi-Fi 批量下载」，当前为移动网络"
            )
            return false
        }

        let bookKey = book.id
        tasks[bookKey]?.cancel()
        guard !targets.isEmpty else { return false }

        downloads[bookKey] = OfflineDownloadProgress(
            bookKey: bookKey,
            bookName: book.cleanDisplayName,
            completed: 0,
            total: targets.count,
            failed: 0,
            isRunning: true,
            statusText: "准备 3 路并发离线 \(targets.count) 章..."
        )

        var remainingSet = Set(targets.map(\.itemId))
        var failedIds: [String] = []
        saveQueueRecord(
            PersistedDownloadRecord(
                bookKey: bookKey,
                bookName: book.cleanDisplayName,
                source: book.source,
                bookId: book.bookId,
                remainingItemIds: targets.map(\.itemId),
                failedItemIds: [],
                totalCount: targets.count,
                updatedAt: Date()
            )
        )

        let concurrency = maxConcurrentChapters
        ReadLog.info(.reader, "开始永久离线缓存(L3, \(concurrency)x并发)：\(book.cleanDisplayName)", detail: "目标 \(targets.count) 章")

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            if !fullCatalog.isEmpty {
                await OfflineChapterCache.shared.saveCatalog(fullCatalog, source: book.source, bookId: book.bookId, tier: .permanent)
            }

            var completed = 0
            var failed = 0
            var nextIndex = 0
            let totalCount = targets.count

            await withTaskGroup(of: (itemId: String, title: String, succeeded: Bool, skipped: Bool).self) { group in
                func enqueueNext() {
                    guard nextIndex < targets.count, !Task.isCancelled else { return }
                    let chapter = targets[nextIndex]
                    nextIndex += 1
                    let bookSource = book.source
                    let bookId = book.bookId
                    group.addTask {
                        if Task.isCancelled {
                            return (chapter.itemId, chapter.title, false, false)
                        }
                        let alreadyPermanent = await OfflineChapterCache.shared.hasChapter(
                            source: bookSource,
                            bookId: bookId,
                            itemId: chapter.itemId,
                            permanentOnly: true
                        )
                        if alreadyPermanent {
                            return (chapter.itemId, chapter.title, true, true)
                        }
                        for attempt in 0..<2 {
                            if Task.isCancelled { break }
                            do {
                                let result = try await ChapterFetchCoordinator.shared.fetchChapter(
                                    bookSource: bookSource,
                                    bookId: bookId,
                                    chapter: chapter,
                                    account: account,
                                    enableReview: showParagraphComments,
                                    includeChapterReview: showChapterReview,
                                    tier: .permanent,
                                    forceRefresh: attempt > 0
                                )
                                if ChapterContentValidator.isCacheable(result.payload) {
                                    try? await Task.sleep(for: .milliseconds(45))
                                    return (chapter.itemId, chapter.title, true, false)
                                }
                            } catch {
                                if attempt == 0 {
                                    try? await Task.sleep(for: .milliseconds(260))
                                } else {
                                    ReadLog.warn(.reader, "离线缓存单章重试仍失败：\(chapter.title)", detail: error.localizedDescription)
                                }
                            }
                        }
                        return (chapter.itemId, chapter.title, false, false)
                    }
                }

                for _ in 0..<min(concurrency, targets.count) {
                    enqueueNext()
                }

                while let outcome = await group.next() {
                    if Task.isCancelled { break }
                    remainingSet.remove(outcome.itemId)
                    if outcome.succeeded {
                        completed += 1
                        if !outcome.skipped {
                            onChapterCached?(outcome.itemId)
                        }
                    } else {
                        failed += 1
                        failedIds.append(outcome.itemId)
                    }

                    let processed = completed + failed
                    if processed % 10 == 0 || processed == totalCount {
                        let orderedRemaining = targets.map(\.itemId).filter { remainingSet.contains($0) }
                        self.saveQueueRecord(
                            PersistedDownloadRecord(
                                bookKey: bookKey,
                                bookName: book.cleanDisplayName,
                                source: book.source,
                                bookId: book.bookId,
                                remainingItemIds: orderedRemaining,
                                failedItemIds: failedIds,
                                totalCount: totalCount,
                                updatedAt: Date()
                            )
                        )
                    }

                    self.downloads[bookKey] = OfflineDownloadProgress(
                        bookKey: bookKey,
                        bookName: book.cleanDisplayName,
                        completed: completed,
                        total: totalCount,
                        failed: failed,
                        isRunning: true,
                        statusText: "离线中 \(completed)/\(totalCount)\(failed > 0 ? "（失败 \(failed)）" : "")"
                    )

                    enqueueNext()
                }
            }

            if !Task.isCancelled {
                let summary = failed == 0
                    ? "永久离线完成：共 \(completed) 章"
                    : "离线结束：成功 \(completed) 章，失败 \(failed) 章（可在缓存管理重试）"
                self.downloads[bookKey] = OfflineDownloadProgress(
                    bookKey: bookKey,
                    bookName: book.cleanDisplayName,
                    completed: completed,
                    total: totalCount,
                    failed: failed,
                    isRunning: false,
                    statusText: summary
                )
                if failed == 0 {
                    self.removeQueueRecord(bookKey: bookKey)
                } else {
                    self.saveQueueRecord(
                        PersistedDownloadRecord(
                            bookKey: bookKey,
                            bookName: book.cleanDisplayName,
                            source: book.source,
                            bookId: book.bookId,
                            remainingItemIds: [],
                            failedItemIds: failedIds,
                            totalCount: totalCount,
                            updatedAt: Date()
                        )
                    )
                }
                ReadLog.info(.reader, "离线缓存结束：\(book.cleanDisplayName)", detail: summary)
            }
            self.tasks[bookKey] = nil
        }

        tasks[bookKey] = task
        return true
    }
}
