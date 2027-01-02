import Foundation

// MARK: - Legado 3.0 兼容书源模型（对标 gedoor/legado & legado-ios 轻阅读）

public struct LegadoSearchRule: Codable, Hashable, Sendable {
    public var bookList: String?
    public var name: String?
    public var author: String?
    public var bookUrl: String?
    public var coverUrl: String?
    public var intro: String?
    public var kind: String?
    public var lastChapter: String?
    public var wordCount: String?

    public init(
        bookList: String? = nil,
        name: String? = nil,
        author: String? = nil,
        bookUrl: String? = nil,
        coverUrl: String? = nil,
        intro: String? = nil,
        kind: String? = nil,
        lastChapter: String? = nil,
        wordCount: String? = nil
    ) {
        self.bookList = bookList
        self.name = name
        self.author = author
        self.bookUrl = bookUrl
        self.coverUrl = coverUrl
        self.intro = intro
        self.kind = kind
        self.lastChapter = lastChapter
        self.wordCount = wordCount
    }
}

public struct LegadoBookInfoRule: Codable, Hashable, Sendable {
    public var name: String?
    public var author: String?
    public var intro: String?
    public var coverUrl: String?
    public var tocUrl: String?
    public var lastChapter: String?

    public init(
        name: String? = nil,
        author: String? = nil,
        intro: String? = nil,
        coverUrl: String? = nil,
        tocUrl: String? = nil,
        lastChapter: String? = nil
    ) {
        self.name = name
        self.author = author
        self.intro = intro
        self.coverUrl = coverUrl
        self.tocUrl = tocUrl
        self.lastChapter = lastChapter
    }
}

public struct LegadoTocRule: Codable, Hashable, Sendable {
    public var chapterList: String?
    public var chapterName: String?
    public var chapterUrl: String?

    public init(chapterList: String? = nil, chapterName: String? = nil, chapterUrl: String? = nil) {
        self.chapterList = chapterList
        self.chapterName = chapterName
        self.chapterUrl = chapterUrl
    }
}

public struct LegadoContentRule: Codable, Hashable, Sendable {
    public var content: String?
    public var replaceRegex: String?

    public init(content: String? = nil, replaceRegex: String? = nil) {
        self.content = content
        self.replaceRegex = replaceRegex
    }
}

public enum BookSourceHealthStatus: String, Codable, Hashable, Sendable {
    case unknown
    case healthy
    case warning
    case failed
}

public struct LegadoBookSource: Identifiable, Codable, Hashable, Sendable {
    public var bookSourceUrl: String
    public var bookSourceName: String
    public var bookSourceGroup: String?
    public var bookSourceType: Int
    public var bookSourceComment: String?
    public var enabled: Bool
    public var enabledExplore: Bool
    public var customOrder: Int
    public var weight: Int
    public var header: String?
    public var searchUrl: String?
    public var exploreUrl: String?
    public var ruleSearch: LegadoSearchRule?
    public var ruleBookInfo: LegadoBookInfoRule?
    public var ruleToc: LegadoTocRule?
    public var ruleContent: LegadoContentRule?
    public var lastUpdateTime: Int64
    public var respondTime: Int
    public var healthStatus: BookSourceHealthStatus
    public var lastCheckMessage: String?
    public var subscriptionId: String?

    public var id: String { bookSourceUrl }

    public var displayGroup: String {
        let raw = (bookSourceGroup ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? "未分组" : raw
    }

    public var groupTags: [String] {
        let raw = (bookSourceGroup ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return ["未分组"] }
        let parts = raw
            .split(whereSeparator: { $0 == "," || $0 == "，" || $0 == ";" || $0 == "；" })
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return parts.isEmpty ? ["未分组"] : parts
    }

    public init(
        bookSourceUrl: String,
        bookSourceName: String,
        bookSourceGroup: String? = nil,
        bookSourceType: Int = 0,
        bookSourceComment: String? = nil,
        enabled: Bool = true,
        enabledExplore: Bool = true,
        customOrder: Int = 0,
        weight: Int = 0,
        header: String? = nil,
        searchUrl: String? = nil,
        exploreUrl: String? = nil,
        ruleSearch: LegadoSearchRule? = nil,
        ruleBookInfo: LegadoBookInfoRule? = nil,
        ruleToc: LegadoTocRule? = nil,
        ruleContent: LegadoContentRule? = nil,
        lastUpdateTime: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        respondTime: Int = 0,
        healthStatus: BookSourceHealthStatus = .unknown,
        lastCheckMessage: String? = nil,
        subscriptionId: String? = nil
    ) {
        self.bookSourceUrl = bookSourceUrl
        self.bookSourceName = bookSourceName
        self.bookSourceGroup = bookSourceGroup
        self.bookSourceType = bookSourceType
        self.bookSourceComment = bookSourceComment
        self.enabled = enabled
        self.enabledExplore = enabledExplore
        self.customOrder = customOrder
        self.weight = weight
        self.header = header
        self.searchUrl = searchUrl
        self.exploreUrl = exploreUrl
        self.ruleSearch = ruleSearch
        self.ruleBookInfo = ruleBookInfo
        self.ruleToc = ruleToc
        self.ruleContent = ruleContent
        self.lastUpdateTime = lastUpdateTime
        self.respondTime = respondTime
        self.healthStatus = healthStatus
        self.lastCheckMessage = lastCheckMessage
        self.subscriptionId = subscriptionId
    }
}

public struct BookSourceImportPreview: Sendable {
    public let sources: [LegadoBookSource]
    public let newCount: Int
    public let updateCount: Int
    public let skippedCount: Int
    public let warnings: [String]
}

// MARK: - 容错 Legado JSON 解析器（兼容单对象、数组、缺省字段与非标准类型）

public enum LegadoBookSourceParser {
    public enum ParseError: LocalizedError, Sendable {
        case emptyInput
        case invalidJSON(String)
        case noValidSources

        public var errorDescription: String? {
            switch self {
            case .emptyInput:
                return "书源内容为空"
            case .invalidJSON(let detail):
                return "JSON 格式解析失败：\(detail)"
            case .noValidSources:
                return "未识别到有效的 Legado 书源（需包含 bookSourceUrl 与 bookSourceName）"
            }
        }
    }

    public static func parse(data: Data, subscriptionId: String? = nil) throws -> (sources: [LegadoBookSource], warnings: [String]) {
        guard !data.isEmpty else { throw ParseError.emptyInput }
        let rawObj: Any
        do {
            rawObj = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        } catch {
            throw ParseError.invalidJSON(error.localizedDescription)
        }

        var dicts: [[String: Any]] = []
        if let arr = rawObj as? [[String: Any]] {
            dicts = arr
        } else if let single = rawObj as? [String: Any] {
            if let nested = single["bookSources"] as? [[String: Any]] {
                dicts = nested
            } else if let nested = single["sources"] as? [[String: Any]] {
                dicts = nested
            } else if let nested = single["data"] as? [[String: Any]] {
                dicts = nested
            } else {
                dicts = [single]
            }
        } else {
            throw ParseError.invalidJSON("根节点必须是 JSON 数组或对象")
        }

        var parsed: [LegadoBookSource] = []
        var seenUrls: Set<String> = []
        var warnings: [String] = []

        for (idx, dict) in dicts.enumerated() {
            let rawUrl = (str(dict["bookSourceUrl"]) ?? str(dict["url"]) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let rawName = (str(dict["bookSourceName"]) ?? str(dict["name"]) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)

            guard !rawUrl.isEmpty, !rawName.isEmpty else {
                warnings.append("第 \(idx + 1) 条缺少 bookSourceUrl 或 bookSourceName，已跳过")
                continue
            }

            let normalizedUrl = rawUrl.hasSuffix("/") ? String(rawUrl.dropLast()) : rawUrl
            if seenUrls.contains(normalizedUrl) {
                continue
            }
            seenUrls.insert(normalizedUrl)

            let source = LegadoBookSource(
                bookSourceUrl: normalizedUrl,
                bookSourceName: rawName,
                bookSourceGroup: str(dict["bookSourceGroup"]),
                bookSourceType: intVal(dict["bookSourceType"]) ?? 0,
                bookSourceComment: str(dict["bookSourceComment"]),
                enabled: boolVal(dict["enabled"]) ?? true,
                enabledExplore: boolVal(dict["enabledExplore"]) ?? true,
                customOrder: intVal(dict["customOrder"]) ?? idx,
                weight: intVal(dict["weight"]) ?? 0,
                header: str(dict["header"]),
                searchUrl: str(dict["searchUrl"]),
                exploreUrl: str(dict["exploreUrl"]),
                ruleSearch: parseSearchRule(dict["ruleSearch"] as? [String: Any]),
                ruleBookInfo: parseBookInfoRule(dict["ruleBookInfo"] as? [String: Any]),
                ruleToc: parseTocRule(dict["ruleToc"] as? [String: Any]),
                ruleContent: parseContentRule(dict["ruleContent"] as? [String: Any]),
                lastUpdateTime: int64Val(dict["lastUpdateTime"]) ?? Int64(Date().timeIntervalSince1970 * 1000),
                respondTime: intVal(dict["respondTime"]) ?? 0,
                healthStatus: .unknown,
                lastCheckMessage: nil,
                subscriptionId: subscriptionId
            )
            parsed.append(source)
        }

        guard !parsed.isEmpty else {
            throw ParseError.noValidSources
        }
        return (parsed, warnings)
    }

    public static func parse(text: String, subscriptionId: String? = nil) throws -> (sources: [LegadoBookSource], warnings: [String]) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = trimmed.data(using: .utf8), !data.isEmpty else {
            throw ParseError.emptyInput
        }
        return try parse(data: data, subscriptionId: subscriptionId)
    }

    private static func parseSearchRule(_ dict: [String: Any]?) -> LegadoSearchRule? {
        guard let dict else { return nil }
        return LegadoSearchRule(
            bookList: str(dict["bookList"]),
            name: str(dict["name"]),
            author: str(dict["author"]),
            bookUrl: str(dict["bookUrl"]),
            coverUrl: str(dict["coverUrl"]),
            intro: str(dict["intro"]),
            kind: str(dict["kind"]),
            lastChapter: str(dict["lastChapter"]),
            wordCount: str(dict["wordCount"])
        )
    }

    private static func parseBookInfoRule(_ dict: [String: Any]?) -> LegadoBookInfoRule? {
        guard let dict else { return nil }
        return LegadoBookInfoRule(
            name: str(dict["name"]),
            author: str(dict["author"]),
            intro: str(dict["intro"]),
            coverUrl: str(dict["coverUrl"]),
            tocUrl: str(dict["tocUrl"]),
            lastChapter: str(dict["lastChapter"])
        )
    }

    private static func parseTocRule(_ dict: [String: Any]?) -> LegadoTocRule? {
        guard let dict else { return nil }
        return LegadoTocRule(
            chapterList: str(dict["chapterList"]),
            chapterName: str(dict["chapterName"]),
            chapterUrl: str(dict["chapterUrl"])
        )
    }

    private static func parseContentRule(_ dict: [String: Any]?) -> LegadoContentRule? {
        guard let dict else { return nil }
        return LegadoContentRule(
            content: str(dict["content"]),
            replaceRegex: str(dict["replaceRegex"])
        )
    }

    private static func str(_ raw: Any?) -> String? {
        if let s = raw as? String { return s }
        if let n = raw as? NSNumber { return n.stringValue }
        return nil
    }

    private static func intVal(_ raw: Any?) -> Int? {
        if let i = raw as? Int { return i }
        if let n = raw as? NSNumber { return n.intValue }
        if let s = raw as? String { return Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    private static func int64Val(_ raw: Any?) -> Int64? {
        if let i = raw as? Int64 { return i }
        if let i = raw as? Int { return Int64(i) }
        if let n = raw as? NSNumber { return n.int64Value }
        if let s = raw as? String { return Int64(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    private static func boolVal(_ raw: Any?) -> Bool? {
        if let b = raw as? Bool { return b }
        if let n = raw as? NSNumber { return n.boolValue }
        if let s = raw as? String {
            switch s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "true", "1", "yes": return true
            case "false", "0", "no": return false
            default: return nil
            }
        }
        return nil
    }
}

// MARK: - 书源持久化存储（按 bookSourceUrl 去重、分组管理、健康态追踪）

@MainActor
public final class BookSourceStore: ObservableObject {
    @Published public private(set) var sources: [LegadoBookSource] = []

    private let storageKey = "glassread.legado.booksources.v1"

    public init() {
        load()
    }

    public var enabledSources: [LegadoBookSource] {
        sources.filter(\.enabled)
    }

    public nonisolated static func loadEnabledSourcesFromDefaults() -> [LegadoBookSource] {
        guard let data = UserDefaults.standard.data(forKey: "glassread.legado.booksources.v1"),
              let decoded = try? JSONDecoder().decode([LegadoBookSource].self, from: data) else {
            return []
        }
        return decoded.filter(\.enabled)
    }

    public var availableGroups: [String] {
        var result: [String] = ["全部", "已启用", "已禁用", "失效源"]
        var custom: Set<String> = []
        for s in sources {
            for tag in s.groupTags {
                custom.insert(tag)
            }
        }
        result.append(contentsOf: custom.sorted())
        return result
    }

    public func previewImport(_ incoming: [LegadoBookSource], warnings: [String] = []) -> BookSourceImportPreview {
        let existingUrls = Set(sources.map(\.bookSourceUrl))
        var newCount = 0
        var updateCount = 0
        for item in incoming {
            if existingUrls.contains(item.bookSourceUrl) {
                updateCount += 1
            } else {
                newCount += 1
            }
        }
        return BookSourceImportPreview(
            sources: incoming,
            newCount: newCount,
            updateCount: updateCount,
            skippedCount: warnings.count,
            warnings: warnings
        )
    }

    @discardableResult
    public func importSources(_ incoming: [LegadoBookSource], keepEnabledState: Bool = true) -> (added: Int, updated: Int) {
        var added = 0
        var updated = 0
        for var item in incoming {
            if let idx = sources.firstIndex(where: { $0.bookSourceUrl == item.bookSourceUrl }) {
                if keepEnabledState {
                    item.enabled = sources[idx].enabled
                }
                item.healthStatus = sources[idx].healthStatus
                item.respondTime = sources[idx].respondTime
                sources[idx] = item
                updated += 1
            } else {
                sources.append(item)
                added += 1
            }
        }
        persist()
        ReadLog.info(.source, "导入书源完成：新增 \(added) 条，更新 \(updated) 条，当前共 \(sources.count) 条")
        return (added, updated)
    }

    public func toggleEnabled(url: String) {
        guard let idx = sources.firstIndex(where: { $0.bookSourceUrl == url }) else { return }
        sources[idx].enabled.toggle()
        persist()
    }

    public func setEnabled(_ enabled: Bool, for urls: Set<String>) {
        for idx in sources.indices where urls.contains(sources[idx].bookSourceUrl) {
            sources[idx].enabled = enabled
        }
        persist()
    }

    public func deleteSources(urls: Set<String>) {
        sources.removeAll(where: { urls.contains($0.bookSourceUrl) })
        persist()
        ReadLog.info(.source, "删除书源 \(urls.count) 条，剩余 \(sources.count) 条")
    }

    public func disableFailedSources() -> Int {
        var count = 0
        for idx in sources.indices where sources[idx].healthStatus == .failed && sources[idx].enabled {
            sources[idx].enabled = false
            count += 1
        }
        if count > 0 { persist() }
        return count
    }

    public func removeFailedSources() -> Int {
        let before = sources.count
        sources.removeAll(where: { $0.healthStatus == .failed })
        let removed = before - sources.count
        if removed > 0 { persist() }
        return removed
    }

    public func updateHealth(url: String, status: BookSourceHealthStatus, respondTimeMs: Int, message: String) {
        guard let idx = sources.firstIndex(where: { $0.bookSourceUrl == url }) else { return }
        sources[idx].healthStatus = status
        sources[idx].respondTime = respondTimeMs
        sources[idx].lastCheckMessage = message
        persist()
    }

    public func exportJSON(for urls: Set<String>? = nil) -> String? {
        let target = urls == nil ? sources : sources.filter { urls!.contains($0.bookSourceUrl) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(target) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public func restoreFromBackup(_ incoming: [LegadoBookSource], replaceExisting: Bool) {
        if replaceExisting {
            sources = incoming
            persist()
            return
        }
        for item in incoming {
            if let idx = sources.firstIndex(where: { $0.bookSourceUrl == item.bookSourceUrl }) {
                sources[idx] = item
            } else {
                sources.append(item)
            }
        }
        persist()
    }

    public func filteredSources(group: String, keyword: String) -> [LegadoBookSource] {
        let q = keyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return sources.filter { s in
            switch group {
            case "全部": break
            case "已启用": if !s.enabled { return false }
            case "已禁用": if s.enabled { return false }
            case "失效源": if s.healthStatus != .failed { return false }
            default:
                if !s.groupTags.contains(group) { return false }
            }
            if !q.isEmpty {
                let hay = "\(s.bookSourceName) \(s.bookSourceUrl) \(s.bookSourceGroup ?? "")".lowercased()
                if !hay.contains(q) { return false }
            }
            return true
        }
    }

    private func load() {
        if let data = UserDefaults.standard.data(forKey: storageKey),
           let decoded = try? JSONDecoder().decode([LegadoBookSource].self, from: data) {
            self.sources = decoded
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(sources) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }
}
