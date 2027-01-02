import Foundation

public enum BookshelfSortOrder: String, CaseIterable, Identifiable, Codable, Sendable {
    case recentRead = "recentRead"
    case addedAt = "addedAt"
    case title = "title"
    case progress = "progress"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .recentRead: return "最近阅读"
        case .addedAt: return "加入时间"
        case .title: return "按书名"
        case .progress: return "按阅读进度"
        }
    }

    public var symbolName: String {
        switch self {
        case .recentRead: return "clock"
        case .addedAt: return "calendar.badge.plus"
        case .title: return "textformat"
        case .progress: return "chart.bar.fill"
        }
    }
}

@MainActor
public final class BookshelfStore: ObservableObject {
    @Published public private(set) var entries: [BookshelfEntry] = []
    @Published public private(set) var groups: [BookshelfGroup] = []
    @Published public var lastSyncMessage: String = ""
    @Published public var lastSyncDate: Date? = nil
    @Published public private(set) var todayReadingSeconds: Int = 0

    private let entriesKey = "glassread.bookshelf.entries.v1"
    private let groupsKey = "glassread.bookshelf.groups.v1"
    private let icloudProgressKey = "glassread.icloud.progress.v1"
    private let readingStatsKey = "glassread.reading.todayStats.v1"
    private var pendingPersistTask: Task<Void, Never>?
    private var hasPendingPersist: Bool = false
    private let persistDebounceNanoseconds: UInt64 = 1_500_000_000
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
        let removedBookIds = Set(entries.filter { $0.id == book.id }.map { $0.book.bookId })
        entries.removeAll(where: { $0.id == book.id })
        if !removedBookIds.isEmpty {
            groups = groups.map { group in
                BookshelfGroup(
                    name: group.name,
                    bookIds: group.bookIds.filter { !removedBookIds.contains($0) }
                )
            }
        }
        persist()
    }

    public func removeBooks(ids: Set<String>) {
        guard !ids.isEmpty else { return }
        let removedBookIds = Set(entries.filter { ids.contains($0.id) }.map { $0.book.bookId })
        entries.removeAll(where: { ids.contains($0.id) })
        if !removedBookIds.isEmpty {
            groups = groups.map { group in
                BookshelfGroup(
                    name: group.name,
                    bookIds: group.bookIds.filter { !removedBookIds.contains($0) }
                )
            }
        }
        persist()
    }

    public func togglePin(_ book: BookItem) {
        guard let idx = entries.firstIndex(where: { $0.id == book.id }) else { return }
        entries[idx].isPinned.toggle()
        persist()
    }

    public func setPinned(_ pinned: Bool, for ids: Set<String>) {
        guard !ids.isEmpty else { return }
        var changed = false
        for idx in entries.indices where ids.contains(entries[idx].id) {
            if entries[idx].isPinned != pinned {
                entries[idx].isPinned = pinned
                changed = true
            }
        }
        if changed {
            persist()
        }
    }

    public func moveBooks(ids: Set<String>, toGroup groupName: String) {
        let trimmed = groupName.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = trimmed.isEmpty ? "全部" : trimmed
        guard !ids.isEmpty else { return }
        var movedBookIds: Set<String> = []
        for idx in entries.indices where ids.contains(entries[idx].id) {
            entries[idx].groupName = target
            movedBookIds.insert(entries[idx].book.bookId)
        }
        if target != "全部" {
            if let gIdx = groups.firstIndex(where: { $0.name == target }) {
                let merged = Array(Set(groups[gIdx].bookIds).union(movedBookIds))
                groups[gIdx] = BookshelfGroup(name: target, bookIds: merged)
            } else {
                groups.append(BookshelfGroup(name: target, bookIds: Array(movedBookIds)))
            }
        }
        // Remove moved books from other groups so they don't show up under stale groups
        groups = groups.map { group in
            if group.name == target { return group }
            return BookshelfGroup(
                name: group.name,
                bookIds: group.bookIds.filter { !movedBookIds.contains($0) }
            )
        }
        persist()
    }

    public func createCustomGroup(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "全部" else { return }
        if !groups.contains(where: { $0.name == trimmed }) {
            groups.append(BookshelfGroup(name: trimmed, bookIds: []))
            persist()
        }
    }

    public func deleteCustomGroup(_ name: String) {
        guard name != "全部" else { return }
        groups.removeAll(where: { $0.name == name })
        for idx in entries.indices where entries[idx].groupName == name {
            entries[idx].groupName = "全部"
        }
        persist()
    }

    public func updateProgress(
        book: BookItem,
        chapterIndex: Int,
        chapterItemId: String,
        chapterTitle: String,
        charOffset: Int,
        totalChapters: Int,
        persistImmediately: Bool = false
    ) {
        if let idx = entries.firstIndex(where: { $0.id == book.id }) {
            entries[idx].book = book
            entries[idx].chapterIndex = chapterIndex
            entries[idx].chapterItemId = chapterItemId
            entries[idx].chapterTitle = chapterTitle
            entries[idx].charOffset = charOffset
            entries[idx].totalChapters = max(totalChapters, entries[idx].totalChapters)
            entries[idx].lastReadAt = Date()
            if entries[idx].unreadUpdateCount > 0 {
                entries[idx].unreadUpdateCount = 0
            }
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
        if persistImmediately {
            persist()
        } else {
            scheduleDebouncedPersist()
        }
    }

    /// 记录目录章数变动并自动计算连载未读新章红点。
    public func updateCatalogMeta(for book: BookItem, totalChapters: Int, latestTitle: String = "") {
        guard totalChapters > 0,
              let idx = entries.firstIndex(where: { $0.id == book.id }) else { return }
        let oldTotal = entries[idx].totalChapters
        if oldTotal > 0 && totalChapters > oldTotal {
            let delta = totalChapters - oldTotal
            entries[idx].unreadUpdateCount = min(999, entries[idx].unreadUpdateCount + delta)
        }
        entries[idx].totalChapters = max(oldTotal, totalChapters)
        let cleaned = latestTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleaned.isEmpty {
            entries[idx].lastKnownChapterTitle = cleaned
        }
        scheduleDebouncedPersist()
    }

    public func clearUnreadUpdates(for book: BookItem) {
        guard let idx = entries.firstIndex(where: { $0.id == book.id }),
              entries[idx].unreadUpdateCount > 0 else { return }
        entries[idx].unreadUpdateCount = 0
        scheduleDebouncedPersist()
    }

    /// 累加单本书与今日总阅读时长（秒）。
    public func recordReadingDuration(for book: BookItem, seconds: Int) {
        guard seconds > 0 else { return }
        refreshTodayReadingBucketIfNeeded()
        todayReadingSeconds += seconds
        persistTodayReadingStats()
        if let idx = entries.firstIndex(where: { $0.id == book.id }) {
            entries[idx].readingSeconds += seconds
            scheduleDebouncedPersist()
        }
    }

    public var formattedTodayReadingTime: String {
        Self.formatReadingDuration(todayReadingSeconds)
    }

    public nonisolated static func formatReadingDuration(_ seconds: Int) -> String {
        let clamped = max(0, seconds)
        if clamped < 60 {
            return clamped == 0 ? "0分钟" : "不足1分钟"
        }
        let minutes = clamped / 60
        if minutes < 60 {
            return "\(minutes)分钟"
        }
        let hours = minutes / 60
        let remMinutes = minutes % 60
        return remMinutes == 0 ? "\(hours)小时" : "\(hours)小时\(remMinutes)分"
    }

    /// 严格按最近阅读时间取「最近在读」Hero 卡书籍，不受书名排序或置顶影响。
    public func mostRecentlyReadEntry() -> BookshelfEntry? {
        entries.max { lhs, rhs in
            if lhs.lastReadAt != rhs.lastReadAt {
                return lhs.lastReadAt < rhs.lastReadAt
            }
            return lhs.addedAt < rhs.addedAt
        }
    }

    /// 单次 O(N) 统计各分组书籍数，避免书架顶部胶囊逐项重排。
    public func groupCounts() -> [String: Int] {
        var counts: [String: Int] = ["全部": entries.count]
        var groupSets: [String: Set<String>] = [:]
        for group in groups {
            var ids = Set(group.bookIds)
            for bid in group.bookIds {
                let norm = FanqieSyncService.resolveFanqieNumericId(bid)
                if !norm.isEmpty { ids.insert(norm) }
            }
            groupSets[group.name] = ids
            counts[group.name] = 0
        }
        for entry in entries {
            let norm = FanqieSyncService.resolveFanqieNumericId(entry.book.bookId)
            var matchedAnyNamedGroup = false
            for (name, idSet) in groupSets {
                if entry.groupName == name
                    || idSet.contains(entry.book.bookId)
                    || (!norm.isEmpty && idSet.contains(norm)) {
                    counts[name, default: 0] += 1
                    matchedAnyNamedGroup = true
                }
            }
            if !matchedAnyNamedGroup && entry.groupName != "全部" && !entry.groupName.isEmpty {
                counts[entry.groupName, default: 0] += 1
            }
        }
        return counts
    }

    /// 立即冲刷防抖队列中的进度到磁盘与 iCloud（退后台/关闭阅读器时调用）。
    public func flushPendingPersistence() {
        pendingPersistTask?.cancel()
        pendingPersistTask = nil
        guard hasPendingPersist else { return }
        hasPendingPersist = false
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
        markFromFanqie: Bool = false,
        forceAdoptRemote: Bool = false
    ) -> Int {
        if !groups.isEmpty {
            // 保留用户本地自定义分组，同时合并云端分组
            var mergedGroups = self.groups
            for incoming in groups {
                if let idx = mergedGroups.firstIndex(where: { $0.name == incoming.name }) {
                    let combined = Array(Set(mergedGroups[idx].bookIds).union(incoming.bookIds))
                    mergedGroups[idx] = BookshelfGroup(name: incoming.name, bookIds: combined)
                } else {
                    mergedGroups.append(incoming)
                }
            }
            self.groups = mergedGroups
        }
        var bookGroupMap: [String: String] = [:]
        for group in self.groups {
            for bid in group.bookIds {
                bookGroupMap[bid] = group.name
                let normBid = FanqieSyncService.resolveFanqieNumericId(bid)
                if !normBid.isEmpty {
                    bookGroupMap[normBid] = group.name
                }
            }
        }

        var progressUpdatedCount = 0
        let syncBaseDate = Date()

        for (recordIndex, record) in records.enumerated() {
            let isFanqieRecord = markFromFanqie || Self.normalizedSourceName(record.book.source) == "番茄"
            let canonicalBookId = isFanqieRecord
                ? FanqieSyncService.encodeDahuilangFanqieBookId(record.book.bookId)
                : record.book.bookId
            let book = canonicalBookId == record.book.bookId
                ? record.book
                : BookItem(
                    bookId: canonicalBookId,
                    name: record.book.name,
                    author: record.book.author,
                    coverUrl: record.book.coverUrl,
                    abstract: record.book.abstract,
                    category: record.book.category,
                    score: record.book.score,
                    status: record.book.status,
                    wordCount: record.book.wordCount,
                    tags: record.book.tags,
                    source: record.book.source,
                    tab: record.book.tab,
                    tocUrl: record.book.tocUrl,
                    lastChapterTitle: record.book.lastChapterTitle,
                    lastUpdateTime: record.book.lastUpdateTime,
                    role: record.book.role,
                    copyrightInfo: record.book.copyrightInfo
                )

            let normBookId = FanqieSyncService.resolveFanqieNumericId(book.bookId)
            let officialGroup = record.officialGroupName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let groupName = (!officialGroup.isEmpty && officialGroup != "全部")
                ? officialGroup
                : (bookGroupMap[book.bookId] ?? bookGroupMap[normBookId] ?? "全部")

            // 递减兜底时间：保证无时间戳记录严格保持云端原有正向顺序，绝不再出现 Date() 递增导致的整页倒序！
            // 对于无时间戳的非番茄兜底源（如大灰狼云端旧书），使用较早基准时间，防止把真实番茄最近阅读顶出书架首位。
            let fallbackAnchor = isFanqieRecord
                ? syncBaseDate
                : syncBaseDate.addingTimeInterval(-86400 * 30)
            let fallbackOrderDate = fallbackAnchor.addingTimeInterval(-Double(recordIndex) * 0.001)
            let remoteActivityDate = [record.progress?.updatedAt, record.lastOperateAt, record.addedAt]
                .compactMap { $0 }
                .max()

            let matchedIndex = entries.firstIndex(where: { $0.book.bookId == book.bookId && $0.book.source == book.source })
                ?? entries.firstIndex(where: { existing in
                    let existingNorm = FanqieSyncService.resolveFanqieNumericId(existing.book.bookId)
                    let sameId = existing.book.bookId == book.bookId
                        || (!normBookId.isEmpty && existingNorm == normBookId)
                    guard sameId else { return false }
                    return Self.normalizedSourceName(existing.book.source) == Self.normalizedSourceName(book.source)
                        || existing.book.cleanDisplayName == book.cleanDisplayName
                })
            if let idx = matchedIndex {
                // 保留更完整的封面/简介元数据，且番茄书统一采用大灰狼兼容编码 bookId
                let mergedBookId = book.bookId.isEmpty ? entries[idx].book.bookId : book.bookId
                let mergedBook = BookItem(
                    bookId: mergedBookId,
                    name: book.name.isEmpty ? entries[idx].book.name : book.name,
                    author: book.author.isEmpty ? entries[idx].book.author : book.author,
                    coverUrl: book.coverUrl.isEmpty ? entries[idx].book.coverUrl : book.coverUrl,
                    abstract: book.abstract.isEmpty ? entries[idx].book.abstract : book.abstract,
                    category: book.category.isEmpty ? entries[idx].book.category : book.category,
                    score: book.score.isEmpty ? entries[idx].book.score : book.score,
                    status: book.status.isEmpty ? entries[idx].book.status : book.status,
                    wordCount: book.wordCount.isEmpty ? entries[idx].book.wordCount : book.wordCount,
                    tags: book.tags.isEmpty ? entries[idx].book.tags : book.tags,
                    source: book.source.isEmpty ? entries[idx].book.source : book.source,
                    tab: book.tab.isEmpty ? entries[idx].book.tab : book.tab,
                    tocUrl: book.tocUrl.isEmpty ? entries[idx].book.tocUrl : book.tocUrl,
                    lastChapterTitle: book.lastChapterTitle.isEmpty ? entries[idx].book.lastChapterTitle : book.lastChapterTitle,
                    lastUpdateTime: book.lastUpdateTime.isEmpty ? entries[idx].book.lastUpdateTime : book.lastUpdateTime,
                    role: book.role.isEmpty ? entries[idx].book.role : book.role,
                    copyrightInfo: book.copyrightInfo.isEmpty ? entries[idx].book.copyrightInfo : book.copyrightInfo
                )
                entries[idx].book = mergedBook
                if isFanqieRecord {
                    entries[idx].isFromFanqie = true
                }
                if let pinned = record.isPinned, pinned {
                    entries[idx].isPinned = true
                }
                if groupName != "全部" && entries[idx].groupName == "全部" {
                    entries[idx].groupName = groupName
                }
                if let added = record.addedAt {
                    entries[idx].addedAt = added
                }
                // 自动纠偏旧版错乱时间戳：若本地尚未真实阅读，或云端活动时间更新，或强制覆盖，则对齐官方真实操作时间
                let localHasRealRead = entries[idx].chapterIndex > 0
                    || !entries[idx].chapterItemId.isEmpty
                    || entries[idx].charOffset > 0
                if let remoteOp = remoteActivityDate {
                    if forceAdoptRemote || !localHasRealRead || remoteOp > entries[idx].lastReadAt {
                        entries[idx].lastReadAt = remoteOp
                    }
                }
                if let progress = record.progress,
                   applyCloudProgressIfNewer(progress, to: &entries[idx], forceAdoptRemote: forceAdoptRemote) {
                    progressUpdatedCount += 1
                }
            } else {
                var newEntry = BookshelfEntry(
                    book: book,
                    groupName: groupName,
                    addedAt: record.addedAt ?? fallbackOrderDate,
                    lastReadAt: remoteActivityDate ?? fallbackOrderDate,
                    isPinned: record.isPinned ?? false,
                    isFromFanqie: isFanqieRecord
                )
                if let progress = record.progress, progress.hasMeaningfulProgress {
                    newEntry.chapterIndex = max(0, progress.chapterIndex ?? Self.inferredChapterIndex(fromTitle: progress.chapterTitle) ?? 0)
                    newEntry.chapterItemId = progress.chapterItemId
                    newEntry.chapterTitle = progress.chapterTitle
                    newEntry.charOffset = max(0, progress.charOffset)
                    newEntry.totalChapters = max(0, progress.totalChapters)
                    progressUpdatedCount += 1
                }
                entries.append(newEntry)
            }
        }
        _ = deduplicateEntriesInternal()
        persist()
        return progressUpdatedCount
    }

    /// 当番茄官方书架返回了完整书单时，清理此前因旧版同步混入的非书架历史幽灵条目：
    /// 仅移除标记为番茄云端、不在官方书架 ID 集合内、且本地无任何阅读进度与置顶状态的条目，绝不误删用户正在读的书。
    @discardableResult
    public func pruneRemovedFanqieShelfEntries(validNumericBookIds: Set<String>) -> Int {
        guard !validNumericBookIds.isEmpty else { return 0 }
        let beforeCount = entries.count
        entries.removeAll { entry in
            guard entry.isFromFanqie || Self.normalizedSourceName(entry.book.source) == "番茄" else {
                return false
            }
            let normId = FanqieSyncService.resolveFanqieNumericId(entry.book.bookId)
            guard !normId.isEmpty else { return false }
            if validNumericBookIds.contains(normId) { return false }
            let localHasProgress = entry.chapterIndex > 0 || !entry.chapterItemId.isEmpty || entry.charOffset > 0
            if localHasProgress || entry.isPinned {
                return false
            }
            return true
        }
        let removed = beforeCount - entries.count
        if removed > 0 {
            persist()
        }
        return removed
    }

    /// 归并书架中因历史编码差异（纯数字 vs Base64）产生的同一本书重复条目，保留进度更深与时间更新的一份。
    @discardableResult
    public func deduplicateEntries() -> Int {
        let removed = deduplicateEntriesInternal()
        if removed > 0 {
            persist()
        }
        return removed
    }

    @discardableResult
    private func deduplicateEntriesInternal() -> Int {
        guard entries.count > 1 else { return 0 }
        var kept: [BookshelfEntry] = []
        var indexByKey: [String: Int] = [:]
        var removed = 0

        for entry in entries {
            let normSource = Self.normalizedSourceName(entry.book.source)
            let normId = FanqieSyncService.resolveFanqieNumericId(entry.book.bookId)
            let key = "\(normSource)::\(normId.isEmpty ? entry.book.bookId : normId)"
            if let existingIdx = indexByKey[key] {
                removed += 1
                var primary = kept[existingIdx]
                let candidate = entry
                let candBetterProgress = candidate.chapterIndex > primary.chapterIndex
                    || (candidate.chapterIndex == primary.chapterIndex && !candidate.chapterItemId.isEmpty && primary.chapterItemId.isEmpty)
                    || (candidate.chapterIndex == primary.chapterIndex && candidate.charOffset > primary.charOffset)
                if candBetterProgress {
                    primary.chapterIndex = candidate.chapterIndex
                    if !candidate.chapterItemId.isEmpty { primary.chapterItemId = candidate.chapterItemId }
                    if !candidate.chapterTitle.isEmpty { primary.chapterTitle = candidate.chapterTitle }
                    primary.charOffset = candidate.charOffset
                }
                primary.totalChapters = max(primary.totalChapters, candidate.totalChapters)
                primary.isPinned = primary.isPinned || candidate.isPinned
                primary.isFromFanqie = primary.isFromFanqie || candidate.isFromFanqie
                if primary.groupName == "全部" && candidate.groupName != "全部" {
                    primary.groupName = candidate.groupName
                }
                if candidate.lastReadAt > primary.lastReadAt {
                    primary.lastReadAt = candidate.lastReadAt
                }
                if primary.book.coverUrl.isEmpty && !candidate.book.coverUrl.isEmpty {
                    primary.book = candidate.book
                }
                kept[existingIdx] = primary
            } else {
                indexByKey[key] = kept.count
                kept.append(entry)
            }
        }
        if removed > 0 {
            entries = kept
        }
        return removed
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

    private func applyCloudProgressIfNewer(
        _ progress: CloudReadingProgress,
        to entry: inout BookshelfEntry,
        forceAdoptRemote: Bool = false
    ) -> Bool {
        guard progress.hasMeaningfulProgress else { return false }

        let localHasProgress = entry.chapterIndex > 0 || !entry.chapterItemId.isEmpty || entry.charOffset > 0
        let localOnlyAtInitialChapter = entry.chapterIndex == 0 && entry.charOffset == 0
        let inferredRemoteIndex = progress.chapterIndex ?? Self.inferredChapterIndex(fromTitle: progress.chapterTitle)
        let isAuthoritativeFanqie = progress.origin == "fanqie_official"
        let localLooksPollutedByLatestChapter = !entry.book.lastChapterTitle.isEmpty
            && entry.chapterTitle == entry.book.lastChapterTitle
            && entry.charOffset == 0

        let normLocalItemId = FanqieSyncService.resolveFanqieNumericId(entry.chapterItemId)
        let normRemoteItemId = FanqieSyncService.resolveFanqieNumericId(progress.chapterItemId)
        let itemIdDiffers = !normRemoteItemId.isEmpty && normRemoteItemId != normLocalItemId

        let shouldAdopt: Bool
        if forceAdoptRemote {
            shouldAdopt = true
        } else if !localHasProgress {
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
                    && itemIdDiffers
                    && (!progress.chapterTitle.isEmpty || isAuthoritativeFanqie) {
            shouldAdopt = true
        } else {
            shouldAdopt = false
        }

        guard shouldAdopt else { return false }

        let chapterChanged = itemIdDiffers
            || (inferredRemoteIndex != nil && inferredRemoteIndex != entry.chapterIndex)

        if let remoteIdx = inferredRemoteIndex, remoteIdx >= 0 {
            entry.chapterIndex = remoteIdx
        } else if (isAuthoritativeFanqie && localLooksPollutedByLatestChapter && chapterChanged) || (forceAdoptRemote && chapterChanged) {
            entry.chapterIndex = 0
        }
        if !progress.chapterItemId.isEmpty {
            entry.chapterItemId = progress.chapterItemId
        }
        if !progress.chapterTitle.isEmpty {
            entry.chapterTitle = progress.chapterTitle
        } else if chapterChanged && (localLooksPollutedByLatestChapter || forceAdoptRemote) {
            // 清除旧的「最新章」标题，打开阅读器时由 ChapterLocator 按 chapterItemId 精准定位真实章节。
            entry.chapterTitle = ""
        }
        if progress.charOffset > 0 || chapterChanged {
            entry.charOffset = max(0, progress.charOffset)
        }
        if progress.totalChapters > entry.totalChapters {
            entry.totalChapters = progress.totalChapters
        }
        if let remoteDate = progress.updatedAt, (forceAdoptRemote || remoteDate > entry.lastReadAt) {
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

    public func sortedEntries(
        for groupName: String,
        sortOrder: BookshelfSortOrder = .recentRead,
        searchQuery: String = ""
    ) -> [BookshelfEntry] {
        var filtered: [BookshelfEntry]
        if groupName == "全部" {
            filtered = entries
        } else {
            let rawGroupIds = groups.first(where: { $0.name == groupName })?.bookIds ?? []
            var groupIdSet = Set(rawGroupIds)
            for bid in rawGroupIds {
                let norm = FanqieSyncService.resolveFanqieNumericId(bid)
                if !norm.isEmpty { groupIdSet.insert(norm) }
            }
            filtered = entries.filter { entry in
                if entry.groupName == groupName { return true }
                if groupIdSet.contains(entry.book.bookId) { return true }
                let norm = FanqieSyncService.resolveFanqieNumericId(entry.book.bookId)
                return !norm.isEmpty && groupIdSet.contains(norm)
            }
        }
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !q.isEmpty {
            filtered = filtered.filter {
                $0.book.cleanDisplayName.lowercased().contains(q)
                    || $0.book.author.lowercased().contains(q)
                    || $0.groupName.lowercased().contains(q)
            }
        }
        return filtered.sorted { lhs, rhs in
            if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
            switch sortOrder {
            case .recentRead:
                return lhs.lastReadAt > rhs.lastReadAt
            case .addedAt:
                return lhs.addedAt > rhs.addedAt
            case .title:
                return lhs.book.cleanDisplayName.localizedCompare(rhs.book.cleanDisplayName) == .orderedAscending
            case .progress:
                if lhs.progressFraction != rhs.progressFraction {
                    return lhs.progressFraction > rhs.progressFraction
                }
                return lhs.chapterIndex > rhs.chapterIndex
            }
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
                var merged = entries[idx]
                let incomingIsNewer = item.lastReadAt > merged.lastReadAt
                    || (item.chapterIndex > merged.chapterIndex && item.lastReadAt >= merged.lastReadAt.addingTimeInterval(-60))
                    || (item.chapterIndex == merged.chapterIndex && item.charOffset > merged.charOffset)
                if incomingIsNewer {
                    merged.chapterIndex = item.chapterIndex
                    merged.chapterItemId = item.chapterItemId
                    merged.chapterTitle = item.chapterTitle
                    merged.charOffset = item.charOffset
                    merged.lastReadAt = max(merged.lastReadAt, item.lastReadAt)
                }
                merged.totalChapters = max(merged.totalChapters, item.totalChapters)
                merged.readingSeconds = max(merged.readingSeconds, item.readingSeconds)
                merged.isPinned = merged.isPinned || item.isPinned
                merged.isFromFanqie = merged.isFromFanqie || item.isFromFanqie
                if merged.groupName == "全部" && item.groupName != "全部" {
                    merged.groupName = item.groupName
                }
                if merged.book.coverUrl.isEmpty && !item.book.coverUrl.isEmpty {
                    merged.book = item.book
                }
                entries[idx] = merged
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
        loadTodayReadingStats()
    }

    private struct DailyReadingStats: Codable {
        let dayKey: String
        let seconds: Int
    }

    private static func currentDayKey() -> String {
        let comps = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        return "\(comps.year ?? 2026)-\(comps.month ?? 1)-\(comps.day ?? 1)"
    }

    private func loadTodayReadingStats() {
        guard let data = UserDefaults.standard.data(forKey: readingStatsKey),
              let decoded = try? JSONDecoder().decode(DailyReadingStats.self, from: data),
              decoded.dayKey == Self.currentDayKey() else {
            todayReadingSeconds = 0
            return
        }
        todayReadingSeconds = max(0, decoded.seconds)
    }

    private func refreshTodayReadingBucketIfNeeded() {
        if let data = UserDefaults.standard.data(forKey: readingStatsKey),
           let decoded = try? JSONDecoder().decode(DailyReadingStats.self, from: data),
           decoded.dayKey != Self.currentDayKey() {
            todayReadingSeconds = 0
        }
    }

    private func persistTodayReadingStats() {
        let payload = DailyReadingStats(dayKey: Self.currentDayKey(), seconds: todayReadingSeconds)
        if let data = try? JSONEncoder().encode(payload) {
            UserDefaults.standard.set(data, forKey: readingStatsKey)
        }
    }

    private func scheduleDebouncedPersist() {
        hasPendingPersist = true
        pendingPersistTask?.cancel()
        let delay = persistDebounceNanoseconds
        pendingPersistTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard let self, !Task.isCancelled else { return }
            self.hasPendingPersist = false
            self.persistAsyncSnapshot()
        }
    }

    /// 异步后台编码写盘，彻底避免翻页时主线程全量 JSONEncoder 卡顿。
    private func persistAsyncSnapshot() {
        let entriesSnapshot = self.entries
        let groupsSnapshot = self.groups
        let entriesKey = self.entriesKey
        let groupsKey = self.groupsKey
        let icloudKey = self.icloudProgressKey
        let snapshots = Self.buildICloudSnapshots(from: entriesSnapshot)
        Task.detached(priority: .utility) {
            let encoder = JSONEncoder()
            if let data = try? encoder.encode(entriesSnapshot) {
                UserDefaults.standard.set(data, forKey: entriesKey)
            }
            if let data = try? encoder.encode(groupsSnapshot) {
                UserDefaults.standard.set(data, forKey: groupsKey)
            }
            if let data = try? encoder.encode(snapshots), data.count < 900_000 {
                NSUbiquitousKeyValueStore.default.set(data, forKey: icloudKey)
            }
        }
    }

    private nonisolated static func buildICloudSnapshots(from entries: [BookshelfEntry]) -> [CloudReadingProgress] {
        entries.compactMap { entry in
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
    }

    private func persist() {
        pendingPersistTask?.cancel()
        pendingPersistTask = nil
        hasPendingPersist = false
        persistLocalOnly()
        let snapshots = Self.buildICloudSnapshots(from: entries)
        if let data = try? JSONEncoder().encode(snapshots), data.count < 900_000 {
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
