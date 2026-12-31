import Foundation

@MainActor
public final class BookshelfStore: ObservableObject {
    @Published public private(set) var entries: [BookshelfEntry] = []
    @Published public private(set) var groups: [BookshelfGroup] = []
    @Published public var lastSyncMessage: String = ""

    private let entriesKey = "glassread.bookshelf.entries.v1"
    private let groupsKey = "glassread.bookshelf.groups.v1"
    private let icloudProgressKey = "glassread.icloud.progress.v1"
    nonisolated(unsafe) private var icloudObserver: NSObjectProtocol?

    public init() {
        load()
        _ = mergeFromICloudSnapshot()
        icloudObserver = NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
            object: NSUbiquitousKeyValueStore.default,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                let updated = self.mergeFromICloudSnapshot()
                if updated > 0 {
                    self.lastSyncMessage = "已通过 iCloud 自动同步 \(updated) 本阅读进度"
                }
            }
        }
        NSUbiquitousKeyValueStore.default.synchronize()
    }

    deinit {
        if let icloudObserver {
            NotificationCenter.default.removeObserver(icloudObserver)
        }
    }

    public func isInShelf(_ book: BookItem) -> Bool {
        entries.contains(where: { $0.id == book.id })
    }

    public func entry(for book: BookItem) -> BookshelfEntry? {
        entries.first(where: { $0.id == book.id })
    }

    public func addOrUpdateBook(_ book: BookItem, groupName: String = "全部", isFromFanqie: Bool = false) {
        if let idx = entries.firstIndex(where: { $0.id == book.id }) {
            entries[idx].book = book
            if isFromFanqie { entries[idx].isFromFanqie = true }
            if groupName != "全部" { entries[idx].groupName = groupName }
        } else {
            entries.insert(
                BookshelfEntry(
                    book: book,
                    groupName: groupName,
                    addedAt: Date(),
                    lastReadAt: Date(),
                    isFromFanqie: isFromFanqie
                ),
                at: 0
            )
        }
        persist()
    }

    public func removeBook(_ book: BookItem) {
        entries.removeAll(where: { $0.id == book.id })
        persist()
    }

    public func togglePin(_ book: BookItem) {
        guard let idx = entries.firstIndex(where: { $0.id == book.id }) else { return }
        entries[idx].isPinned.toggle()
        persist()
    }

    public func updateProgress(
        book: BookItem,
        chapterIndex: Int,
        chapterItemId: String,
        chapterTitle: String,
        charOffset: Int,
        totalChapters: Int
    ) {
        if let idx = entries.firstIndex(where: { $0.id == book.id }) {
            entries[idx].book = book
            entries[idx].chapterIndex = chapterIndex
            entries[idx].chapterItemId = chapterItemId
            entries[idx].chapterTitle = chapterTitle
            entries[idx].charOffset = charOffset
            entries[idx].totalChapters = max(totalChapters, entries[idx].totalChapters)
            entries[idx].lastReadAt = Date()
        } else {
            entries.insert(
                BookshelfEntry(
                    book: book,
                    addedAt: Date(),
                    lastReadAt: Date(),
                    chapterIndex: chapterIndex,
                    chapterItemId: chapterItemId,
                    chapterTitle: chapterTitle,
                    charOffset: charOffset,
                    totalChapters: totalChapters
                ),
                at: 0
            )
        }
        persist()
    }

    public func mergeFanqieSync(books: [BookItem], groups: [BookshelfGroup]) {
        let records = books.map { SyncedBookRecord(book: $0, progress: nil) }
        _ = mergeCloudRecords(records, groups: groups, markFromFanqie: true)
    }

    /// 合并云端书籍与阅读进度，返回实际更新/恢复了进度的书籍数量。
    @discardableResult
    public func mergeCloudRecords(
        _ records: [SyncedBookRecord],
        groups: [BookshelfGroup] = [],
        markFromFanqie: Bool = false
    ) -> Int {
        if !groups.isEmpty {
            self.groups = groups
        }
        var bookGroupMap: [String: String] = [:]
        for group in self.groups {
            for bid in group.bookIds {
                bookGroupMap[bid] = group.name
            }
        }

        var progressUpdatedCount = 0
        for record in records {
            let book = record.book
            let groupName = bookGroupMap[book.bookId] ?? "全部"
            let matchedIndex = entries.firstIndex(where: { $0.book.bookId == book.bookId && $0.book.source == book.source })
                ?? entries.firstIndex(where: {
                    $0.book.bookId == book.bookId
                        && (Self.normalizedSourceName($0.book.source) == Self.normalizedSourceName(book.source)
                            || $0.book.cleanDisplayName == book.cleanDisplayName)
                })
            if let idx = matchedIndex {
                entries[idx].book = book
                if markFromFanqie || book.source == "番茄" {
                    entries[idx].isFromFanqie = true
                }
                if groupName != "全部" {
                    entries[idx].groupName = groupName
                }
                if let progress = record.progress,
                   applyCloudProgressIfNewer(progress, to: &entries[idx]) {
                    progressUpdatedCount += 1
                }
            } else {
                var newEntry = BookshelfEntry(
                    book: book,
                    groupName: groupName,
                    addedAt: Date(),
                    lastReadAt: record.progress?.updatedAt ?? Date(),
                    isFromFanqie: markFromFanqie || book.source == "番茄"
                )
                if let progress = record.progress, progress.hasMeaningfulProgress {
                    newEntry.chapterIndex = max(0, progress.chapterIndex ?? 0)
                    newEntry.chapterItemId = progress.chapterItemId
                    newEntry.chapterTitle = progress.chapterTitle
                    newEntry.charOffset = max(0, progress.charOffset)
                    newEntry.totalChapters = max(0, progress.totalChapters)
                    progressUpdatedCount += 1
                }
                entries.append(newEntry)
            }
        }
        persist()
        return progressUpdatedCount
    }

    /// 换源后在书架中平滑迁移书籍并保留置顶、分组与当前进度。
    public func switchBookSource(
        from oldBook: BookItem,
        to newBook: BookItem,
        chapterIndex: Int,
        chapterItemId: String,
        chapterTitle: String,
        totalChapters: Int
    ) {
        let oldEntry = entry(for: oldBook)
        let preservedGroup = oldEntry?.groupName ?? "全部"
        let preservedPinned = oldEntry?.isPinned ?? false
        let preservedAddedAt = oldEntry?.addedAt ?? Date()

        if oldBook.id != newBook.id {
            entries.removeAll(where: { $0.id == oldBook.id })
        }
        if let idx = entries.firstIndex(where: { $0.id == newBook.id }) {
            entries[idx].book = newBook
            entries[idx].groupName = preservedGroup
            entries[idx].isPinned = preservedPinned || entries[idx].isPinned
            entries[idx].chapterIndex = chapterIndex
            entries[idx].chapterItemId = chapterItemId
            entries[idx].chapterTitle = chapterTitle
            entries[idx].charOffset = 0
            entries[idx].totalChapters = max(totalChapters, entries[idx].totalChapters)
            entries[idx].lastReadAt = Date()
            entries[idx].isFromFanqie = newBook.source == "番茄"
        } else {
            entries.insert(
                BookshelfEntry(
                    book: newBook,
                    groupName: preservedGroup,
                    addedAt: preservedAddedAt,
                    lastReadAt: Date(),
                    chapterIndex: chapterIndex,
                    chapterItemId: chapterItemId,
                    chapterTitle: chapterTitle,
                    charOffset: 0,
                    totalChapters: totalChapters,
                    isPinned: preservedPinned,
                    isFromFanqie: newBook.source == "番茄"
                ),
                at: 0
            )
        }
        persist()
    }

    @discardableResult
    public func mergeFromICloudSnapshot() -> Int {
        NSUbiquitousKeyValueStore.default.synchronize()
        guard let data = NSUbiquitousKeyValueStore.default.data(forKey: icloudProgressKey),
              let snapshots = try? JSONDecoder().decode([CloudReadingProgress].self, from: data),
              !snapshots.isEmpty else {
            return 0
        }
        var updatedCount = 0
        for snap in snapshots where snap.hasMeaningfulProgress {
            guard let idx = entries.firstIndex(where: {
                $0.book.bookId == snap.bookId && $0.book.source == snap.source
            }) else {
                continue
            }
            if applyCloudProgressIfNewer(snap, to: &entries[idx]) {
                updatedCount += 1
            }
        }
        if updatedCount > 0 {
            persistLocalOnly()
        }
        return updatedCount
    }

    private func applyCloudProgressIfNewer(_ progress: CloudReadingProgress, to entry: inout BookshelfEntry) -> Bool {
        guard progress.hasMeaningfulProgress else { return false }

        let localHasProgress = entry.chapterIndex > 0 || !entry.chapterItemId.isEmpty || entry.charOffset > 0
        let localOnlyAtInitialChapter = entry.chapterIndex == 0 && entry.charOffset == 0
        let inferredRemoteIndex = progress.chapterIndex ?? Self.inferredChapterIndex(fromTitle: progress.chapterTitle)
        let isAuthoritativeFanqie = progress.origin == "fanqie_official"
        let localLooksPollutedByLatestChapter = !entry.book.lastChapterTitle.isEmpty
            && entry.chapterTitle == entry.book.lastChapterTitle
            && entry.charOffset == 0

        let shouldAdopt: Bool
        if !localHasProgress {
            shouldAdopt = true
        } else if isAuthoritativeFanqie && localLooksPollutedByLatestChapter {
            // 纠偏：本地曾被旧版误同步为「全书最新章」，用番茄官方真实进度直接修正（允许回退章节号）。
            shouldAdopt = true
        } else if let remoteDate = progress.updatedAt, remoteDate.timeIntervalSince(entry.lastReadAt) > 5 {
            shouldAdopt = true
        } else if let remoteIdx = inferredRemoteIndex, remoteIdx > entry.chapterIndex {
            shouldAdopt = true
        } else if entry.chapterItemId.isEmpty && !progress.chapterItemId.isEmpty {
            shouldAdopt = true
        } else if localOnlyAtInitialChapter
                    && (!progress.chapterItemId.isEmpty && progress.chapterItemId != entry.chapterItemId)
                    && (!progress.chapterTitle.isEmpty || isAuthoritativeFanqie) {
            shouldAdopt = true
        } else {
            shouldAdopt = false
        }

        guard shouldAdopt else { return false }

        let chapterChanged = (!progress.chapterItemId.isEmpty && progress.chapterItemId != entry.chapterItemId)
            || (inferredRemoteIndex != nil && inferredRemoteIndex != entry.chapterIndex)

        if let remoteIdx = inferredRemoteIndex, remoteIdx >= 0 {
            entry.chapterIndex = remoteIdx
        } else if isAuthoritativeFanqie && localLooksPollutedByLatestChapter && chapterChanged {
            entry.chapterIndex = 0
        }
        if !progress.chapterItemId.isEmpty {
            entry.chapterItemId = progress.chapterItemId
        }
        if !progress.chapterTitle.isEmpty {
            entry.chapterTitle = progress.chapterTitle
        } else if chapterChanged && localLooksPollutedByLatestChapter {
            // 清除旧的「最新章」标题，打开阅读器时由 ChapterLocator 按 chapterItemId 精准定位真实章节。
            entry.chapterTitle = ""
        }
        if progress.charOffset > 0 || chapterChanged {
            entry.charOffset = max(0, progress.charOffset)
        }
        if progress.totalChapters > entry.totalChapters {
            entry.totalChapters = progress.totalChapters
        }
        if let remoteDate = progress.updatedAt, remoteDate > entry.lastReadAt {
            entry.lastReadAt = remoteDate
        }
        return true
    }

    private static func normalizedSourceName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains("番茄") { return "番茄" }
        return trimmed
    }

    /// Best-effort 0-based chapter index extraction from Chinese chapter titles like "第128章 ..." when API omits numeric index.
    public static func inferredChapterIndex(fromTitle title: String) -> Int? {
        guard !title.isEmpty else { return nil }
        let pattern = #"第\s*(\d{1,5})\s*[章回节话]"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: title, range: NSRange(title.startIndex..., in: title)),
              let range = Range(match.range(at: 1), in: title),
              let num = Int(title[range]),
              num > 0 else {
            return nil
        }
        return num - 1
    }

    public var availableGroupNames: [String] {
        var names = ["全部"]
        for g in groups where !names.contains(g.name) {
            names.append(g.name)
        }
        for e in entries where !e.groupName.isEmpty && !names.contains(e.groupName) {
            names.append(e.groupName)
        }
        return names
    }

    public func sortedEntries(for groupName: String) -> [BookshelfEntry] {
        let filtered: [BookshelfEntry]
        if groupName == "全部" {
            filtered = entries
        } else {
            let groupIds = Set(groups.first(where: { $0.name == groupName })?.bookIds ?? [])
            filtered = entries.filter { $0.groupName == groupName || groupIds.contains($0.book.bookId) }
        }
        return filtered.sorted { lhs, rhs in
            if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
            return lhs.lastReadAt > rhs.lastReadAt
        }
    }

    /// 从 WebDAV / 本地 JSON 备份恢复书架与分组（支持覆盖或智能合并较新进度）
    public func restoreFromBackup(
        entries incoming: [BookshelfEntry],
        groups incomingGroups: [BookshelfGroup],
        replaceExisting: Bool
    ) {
        if replaceExisting {
            self.entries = incoming
            self.groups = incomingGroups
            persist()
            return
        }
        for group in incomingGroups {
            if let idx = groups.firstIndex(where: { $0.name == group.name }) {
                let merged = Array(Set(groups[idx].bookIds).union(group.bookIds))
                groups[idx] = BookshelfGroup(name: group.name, bookIds: merged)
            } else {
                groups.append(group)
            }
        }
        for item in incoming {
            if let idx = entries.firstIndex(where: { $0.id == item.id }) {
                if item.lastReadAt > entries[idx].lastReadAt || item.chapterIndex > entries[idx].chapterIndex {
                    entries[idx] = item
                }
            } else {
                entries.append(item)
            }
        }
        persist()
    }

    private func load() {
        if let data = UserDefaults.standard.data(forKey: entriesKey),
           let decoded = try? JSONDecoder().decode([BookshelfEntry].self, from: data) {
            self.entries = decoded
        }
        if let data = UserDefaults.standard.data(forKey: groupsKey),
           let decoded = try? JSONDecoder().decode([BookshelfGroup].self, from: data) {
            self.groups = decoded
        }
    }

    private func persist() {
        persistLocalOnly()
        let snapshots: [CloudReadingProgress] = entries.compactMap { entry in
            let snap = CloudReadingProgress(
                bookId: entry.book.bookId,
                source: entry.book.source,
                chapterIndex: entry.chapterIndex,
                chapterItemId: entry.chapterItemId,
                chapterTitle: entry.chapterTitle,
                charOffset: entry.charOffset,
                totalChapters: entry.totalChapters,
                updatedAt: entry.lastReadAt,
                origin: "icloud"
            )
            return snap.hasMeaningfulProgress ? snap : nil
        }
        if let data = try? JSONEncoder().encode(snapshots) {
            NSUbiquitousKeyValueStore.default.set(data, forKey: icloudProgressKey)
        }
    }

    private func persistLocalOnly() {
        if let data = try? JSONEncoder().encode(entries) {
            UserDefaults.standard.set(data, forKey: entriesKey)
        }
        if let data = try? JSONEncoder().encode(groups) {
            UserDefaults.standard.set(data, forKey: groupsKey)
        }
    }
}
