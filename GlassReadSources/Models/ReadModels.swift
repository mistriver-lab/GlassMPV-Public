import Foundation

public struct BookItem: Identifiable, Codable, Hashable, Sendable {
    public let bookId: String
    public let name: String
    public let author: String
    public let coverUrl: String
    public let abstract: String
    public let category: String
    public let score: String
    public let status: String
    public let wordCount: String
    public let tags: String
    public let source: String
    public let tab: String
    public let tocUrl: String
    public let lastChapterTitle: String
    public let lastUpdateTime: String
    public let role: String
    public let copyrightInfo: String

    public var id: String { "\(source)::\(bookId)" }

    public init(
        bookId: String,
        name: String,
        author: String = "",
        coverUrl: String = "",
        abstract: String = "",
        category: String = "",
        score: String = "",
        status: String = "",
        wordCount: String = "",
        tags: String = "",
        source: String = "番茄",
        tab: String = "小说",
        tocUrl: String = "",
        lastChapterTitle: String = "",
        lastUpdateTime: String = "",
        role: String = "",
        copyrightInfo: String = ""
    ) {
        self.bookId = bookId
        self.name = name
        self.author = author
        self.coverUrl = coverUrl
        self.abstract = abstract
        self.category = category
        self.score = score
        self.status = status
        self.wordCount = wordCount
        self.tags = tags
        self.source = source
        self.tab = tab
        self.tocUrl = tocUrl
        self.lastChapterTitle = lastChapterTitle
        self.lastUpdateTime = lastUpdateTime
        self.role = role
        self.copyrightInfo = copyrightInfo
    }

    public var cleanDisplayName: String {
        if let range = name.range(of: "（别名：") {
            return String(name[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var tagList: [String] {
        var result: [String] = []
        for raw in [category, status, wordCount] {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, !result.contains(trimmed) {
                result.append(trimmed)
            }
        }
        for part in tags.split(whereSeparator: { $0 == "," || $0 == "、" || $0 == " " || $0 == "/" }) {
            let trimmed = String(part).trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, !result.contains(trimmed) {
                result.append(trimmed)
            }
        }
        return Array(result.prefix(4))
    }
}

public struct ChapterItem: Identifiable, Codable, Hashable, Sendable {
    public let index: Int
    public let itemId: String
    public let title: String
    public let source: String
    public let tab: String
    public let tocUrl: String
    public let updateTime: String

    public var id: String { "\(index)::\(itemId)" }
    public var isVolume: Bool { source == "卷" }

    public init(
        index: Int,
        itemId: String,
        title: String,
        source: String = "番茄",
        tab: String = "小说",
        tocUrl: String = "",
        updateTime: String = ""
    ) {
        self.index = index
        self.itemId = itemId
        self.title = title
        self.source = source
        self.tab = tab
        self.tocUrl = tocUrl
        self.updateTime = updateTime
    }
}

public struct BookshelfEntry: Identifiable, Codable, Hashable, Sendable {
    public var book: BookItem
    public var groupName: String
    public var addedAt: Date
    public var lastReadAt: Date
    public var chapterIndex: Int
    public var chapterItemId: String
    public var chapterTitle: String
    public var charOffset: Int
    public var totalChapters: Int
    public var isPinned: Bool
    public var isFromFanqie: Bool
    public var unreadUpdateCount: Int
    public var readingSeconds: Int
    public var lastKnownChapterTitle: String

    public var id: String { book.id }

    public var progressFraction: Double {
        guard totalChapters > 0 else { return 0 }
        return min(1.0, max(0.0, Double(chapterIndex + 1) / Double(totalChapters)))
    }

    public init(
        book: BookItem,
        groupName: String = "全部",
        addedAt: Date = Date(),
        lastReadAt: Date = Date(),
        chapterIndex: Int = 0,
        chapterItemId: String = "",
        chapterTitle: String = "",
        charOffset: Int = 0,
        totalChapters: Int = 0,
        isPinned: Bool = false,
        isFromFanqie: Bool = false,
        unreadUpdateCount: Int = 0,
        readingSeconds: Int = 0,
        lastKnownChapterTitle: String = ""
    ) {
        self.book = book
        self.groupName = groupName
        self.addedAt = addedAt
        self.lastReadAt = lastReadAt
        self.chapterIndex = chapterIndex
        self.chapterItemId = chapterItemId
        self.chapterTitle = chapterTitle
        self.charOffset = charOffset
        self.totalChapters = totalChapters
        self.isPinned = isPinned
        self.isFromFanqie = isFromFanqie
        self.unreadUpdateCount = max(0, unreadUpdateCount)
        self.readingSeconds = max(0, readingSeconds)
        self.lastKnownChapterTitle = lastKnownChapterTitle
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.book = try c.decode(BookItem.self, forKey: .book)
        self.groupName = try c.decodeIfPresent(String.self, forKey: .groupName) ?? "全部"
        self.addedAt = try c.decodeIfPresent(Date.self, forKey: .addedAt) ?? Date()
        self.lastReadAt = try c.decodeIfPresent(Date.self, forKey: .lastReadAt) ?? Date()
        self.chapterIndex = try c.decodeIfPresent(Int.self, forKey: .chapterIndex) ?? 0
        self.chapterItemId = try c.decodeIfPresent(String.self, forKey: .chapterItemId) ?? ""
        self.chapterTitle = try c.decodeIfPresent(String.self, forKey: .chapterTitle) ?? ""
        self.charOffset = try c.decodeIfPresent(Int.self, forKey: .charOffset) ?? 0
        self.totalChapters = try c.decodeIfPresent(Int.self, forKey: .totalChapters) ?? 0
        self.isPinned = try c.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        self.isFromFanqie = try c.decodeIfPresent(Bool.self, forKey: .isFromFanqie) ?? false
        self.unreadUpdateCount = max(0, try c.decodeIfPresent(Int.self, forKey: .unreadUpdateCount) ?? 0)
        self.readingSeconds = max(0, try c.decodeIfPresent(Int.self, forKey: .readingSeconds) ?? 0)
        self.lastKnownChapterTitle = try c.decodeIfPresent(String.self, forKey: .lastKnownChapterTitle) ?? ""
    }
}

public struct BookshelfGroup: Identifiable, Codable, Hashable, Sendable {
    public let name: String
    public let bookIds: [String]
    public var id: String { name }

    public init(name: String, bookIds: [String]) {
        self.name = name
        self.bookIds = bookIds
    }
}

public struct CloudReadingProgress: Codable, Hashable, Sendable {
    public let bookId: String
    public let source: String
    public let chapterIndex: Int?
    public let chapterItemId: String
    public let chapterTitle: String
    public let charOffset: Int
    public let totalChapters: Int
    public let updatedAt: Date?
    public let origin: String

    public var hasMeaningfulProgress: Bool {
        !chapterItemId.isEmpty
            || !chapterTitle.isEmpty
            || (chapterIndex ?? 0) > 0
            || charOffset > 0
    }

    public init(
        bookId: String,
        source: String,
        chapterIndex: Int? = nil,
        chapterItemId: String = "",
        chapterTitle: String = "",
        charOffset: Int = 0,
        totalChapters: Int = 0,
        updatedAt: Date? = nil,
        origin: String = "cloud"
    ) {
        self.bookId = bookId
        self.source = source
        self.chapterIndex = chapterIndex
        self.chapterItemId = chapterItemId
        self.chapterTitle = chapterTitle
        self.charOffset = charOffset
        self.totalChapters = totalChapters
        self.updatedAt = updatedAt
        self.origin = origin
    }
}

public struct SyncedBookRecord: Sendable {
    public let book: BookItem
    public let progress: CloudReadingProgress?
    public let addedAt: Date?
    public let lastOperateAt: Date?
    public let isPinned: Bool?
    public let officialGroupName: String?

    public init(
        book: BookItem,
        progress: CloudReadingProgress? = nil,
        addedAt: Date? = nil,
        lastOperateAt: Date? = nil,
        isPinned: Bool? = nil,
        officialGroupName: String? = nil
    ) {
        self.book = book
        self.progress = progress
        self.addedAt = addedAt
        self.lastOperateAt = lastOperateAt
        self.isPinned = isPinned
        self.officialGroupName = officialGroupName
    }
}

public enum ChapterLocator {
    /// 按 chapterItemId -> 规范化章节标题 -> chapterIndex 逐级精准定位章节，并自动跳过卷标。
    public static func resolveInitialChapterIndex(
        chapters: [ChapterItem],
        savedItemId: String,
        savedTitle: String,
        savedIndex: Int
    ) -> Int {
        guard !chapters.isEmpty else { return 0 }
        let trimmedItemId = savedItemId.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedItemId.isEmpty,
           let matched = chapters.firstIndex(where: { !$0.isVolume && $0.itemId == trimmedItemId }) {
            return matched
        }
        let normalizedTarget = normalizeTitle(savedTitle)
        if !normalizedTarget.isEmpty {
            if let exact = chapters.firstIndex(where: { !$0.isVolume && normalizeTitle($0.title) == normalizedTarget }) {
                return exact
            }
            if normalizedTarget.count >= 3,
               let fuzzy = chapters.firstIndex(where: { chapter in
                   guard !chapter.isVolume else { return false }
                   let cand = normalizeTitle(chapter.title)
                   return !cand.isEmpty && (cand.contains(normalizedTarget) || normalizedTarget.contains(cand))
               }) {
                return fuzzy
            }
        }
        if let targetNum = extractChapterNumber(savedTitle),
           let numMatch = chapters.firstIndex(where: { !$0.isVolume && extractChapterNumber($0.title) == targetNum }) {
            return numMatch
        }
        var idx = min(max(0, savedIndex), chapters.count - 1)
        if chapters[idx].isVolume {
            var forward = idx + 1
            while chapters.indices.contains(forward) && chapters[forward].isVolume {
                forward += 1
            }
            if chapters.indices.contains(forward) {
                idx = forward
            }
        }
        return idx
    }

    public static func extractChapterNumber(_ raw: String) -> Int? {
        let pattern = #"(?:第\s*)(\d{1,5})\s*(?:[章回节话幕卷])|^(\d{1,5})[\.\、\s:：\-]"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return nil }
        let ns = raw.trimmingCharacters(in: .whitespacesAndNewlines) as NSString
        guard let match = regex.firstMatch(in: ns as String, range: NSRange(location: 0, length: ns.length)) else {
            return nil
        }
        for group in 1...2 {
            let r = match.range(at: group)
            if r.location != NSNotFound, let val = Int(ns.substring(with: r)) {
                return val
            }
        }
        return nil
    }

    public static func normalizeTitle(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let stripped = trimmed
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\u{3000}", with: "")
            .replacingOccurrences(of: "：", with: ":")
            .replacingOccurrences(of: "，", with: ",")
            .replacingOccurrences(of: "。", with: ".")
        return stripped.lowercased()
    }
}

public struct DiscoverCategory: Identifiable, Codable, Hashable, Sendable {
    public let title: String
    public let url: String
    public let section: String
    public var id: String { "\(section)::\(title)::\(url)" }

    public init(title: String, url: String, section: String = "") {
        self.title = title
        self.url = url
        self.section = section
    }
}

public struct FanqieFilterState: Equatable, Sendable {
    public var wordFilter: String = "不限"
    public var statusFilter: String = "不限"
    public var sortFilter: String = "不限"

    public static let wordOptions = [
        "不限", "10万字以内", "30万字以内", "50万字以内",
        "30万字以上", "50万字以上", "100万字以上", "200万字以上"
    ]
    public static let statusOptions = [
        "不限", "完结", "连载", "半年内完结", "3日内更新", "7日内更新", "1月内更新"
    ]
    public static let sortOptions = [
        "不限", "热门", "新书", "评分", "字数"
    ]

    private static let wordMap: [String: String] = [
        "不限": "word_num_default",
        "10万字以内": "word_num_lte10",
        "30万字以内": "word_num_lte30",
        "50万字以内": "word_num_lte50",
        "30万字以上": "word_num_gte30",
        "50万字以上": "word_num_gte50",
        "100万字以上": "word_num_gte100",
        "200万字以上": "word_num_gte200",
        "300万字以上": "word_num_gte300",
        "500万字以上": "word_num_gte500"
    ]

    private static let statusMap: [String: String] = [
        "不限": "creation_status_default",
        "完结": "creation_status_end",
        "连载": "creation_status_loading",
        "半年内完结": "creation_status_half_year_end",
        "3日内更新": "creation_status_3day_update",
        "7日内更新": "creation_status_7day_update",
        "1月内更新": "creation_status_1month_update"
    ]

    private static let sortMap: [String: String] = [
        "不限": "sort_default",
        "热门": "sort_hot",
        "新书": "sort_new_book",
        "评分": "sort_score",
        "字数": "sort_word_number",
        "有声": "sort_audio_book"
    ]

    public var isActive: Bool {
        wordFilter != "不限" || statusFilter != "不限" || sortFilter != "不限"
    }

    public var selectedItemsQueryValue: String {
        [
            Self.wordMap[wordFilter] ?? "word_num_default",
            Self.statusMap[statusFilter] ?? "creation_status_default",
            Self.sortMap[sortFilter] ?? "sort_default"
        ].joined(separator: ",")
    }

    public init(wordFilter: String = "不限", statusFilter: String = "不限", sortFilter: String = "不限") {
        self.wordFilter = wordFilter
        self.statusFilter = statusFilter
        self.sortFilter = sortFilter
    }
}

public struct ParagraphBlock: Identifiable, Codable, Equatable, Sendable {
    public let id: Int
    public let text: String
    public let commentCount: Int
    public let commentUrl: String?
    public let godNoteText: String?
    public let godNoteUrl: String?

    public init(
        id: Int,
        text: String,
        commentCount: Int = 0,
        commentUrl: String? = nil,
        godNoteText: String? = nil,
        godNoteUrl: String? = nil
    ) {
        self.id = id
        self.text = text
        self.commentCount = commentCount
        self.commentUrl = commentUrl
        self.godNoteText = godNoteText
        self.godNoteUrl = godNoteUrl
    }
}

public struct ChapterContentPayload: Codable, Equatable, Sendable {
    public let bookId: String
    public let itemId: String
    public let title: String
    public let paragraphs: [ParagraphBlock]
    public let chapterReviewUrl: String?
    public let rawMessage: String?

    public init(
        bookId: String,
        itemId: String,
        title: String,
        paragraphs: [ParagraphBlock],
        chapterReviewUrl: String? = nil,
        rawMessage: String? = nil
    ) {
        self.bookId = bookId
        self.itemId = itemId
        self.title = title
        self.paragraphs = paragraphs
        self.chapterReviewUrl = chapterReviewUrl
        self.rawMessage = rawMessage
    }
}
