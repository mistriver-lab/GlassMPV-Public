import Foundation

@MainActor
public final class BookshelfStore: ObservableObject {
    @Published public private(set) var entries: [BookshelfEntry] = []
    @Published public private(set) var groups: [BookshelfGroup] = []
    @Published public var lastSyncMessage: String = ""

    private let entriesKey = "glassread.bookshelf.entries.v1"
    private let groupsKey = "glassread.bookshelf.groups.v1"

    public init() {
        load()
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
        self.groups = groups
        var bookGroupMap: [String: String] = [:]
        for group in groups {
            for bid in group.bookIds {
                bookGroupMap[bid] = group.name
            }
        }
        for book in books {
            let groupName = bookGroupMap[book.bookId] ?? "全部"
            if let idx = entries.firstIndex(where: { $0.book.bookId == book.bookId && $0.book.source == book.source }) {
                entries[idx].book = book
                entries[idx].isFromFanqie = true
                if groupName != "全部" {
                    entries[idx].groupName = groupName
                }
            } else {
                entries.append(
                    BookshelfEntry(
                        book: book,
                        groupName: groupName,
                        addedAt: Date(),
                        lastReadAt: Date(),
                        isFromFanqie: true
                    )
                )
            }
        }
        persist()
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
        if let data = try? JSONEncoder().encode(entries) {
            UserDefaults.standard.set(data, forKey: entriesKey)
        }
        if let data = try? JSONEncoder().encode(groups) {
            UserDefaults.standard.set(data, forKey: groupsKey)
        }
    }
}
