import Foundation

// MARK: - 订阅体系（对标 Legado 规则订阅 RuleSub + RSS 资讯订阅 RssSource）

public enum SubscriptionKind: String, CaseIterable, Codable, Identifiable, Sendable {
    case bookSourceRepo = "书源订阅"
    case rssFeed = "RSS 资讯"

    public var id: String { rawValue }
}

public struct SourceSubscription: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public var name: String
    public var url: String
    public var kind: SubscriptionKind
    public var autoUpdate: Bool
    public var lastUpdatedAt: Date?
    public var lastItemCount: Int
    public var lastStatusMessage: String

    public init(
        id: String = UUID().uuidString,
        name: String,
        url: String,
        kind: SubscriptionKind = .bookSourceRepo,
        autoUpdate: Bool = true,
        lastUpdatedAt: Date? = nil,
        lastItemCount: Int = 0,
        lastStatusMessage: String = "尚未同步"
    ) {
        self.id = id
        self.name = name
        self.url = url
        self.kind = kind
        self.autoUpdate = autoUpdate
        self.lastUpdatedAt = lastUpdatedAt
        self.lastItemCount = lastItemCount
        self.lastStatusMessage = lastStatusMessage
    }
}

public struct RssArticleItem: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let subscriptionId: String
    public let subscriptionName: String
    public let title: String
    public let link: String
    public let summary: String
    public let pubDate: String

    public init(
        id: String? = nil,
        subscriptionId: String,
        subscriptionName: String,
        title: String,
        link: String,
        summary: String = "",
        pubDate: String = ""
    ) {
        self.id = id ?? "\(subscriptionId)::\(link.isEmpty ? title : link)"
        self.subscriptionId = subscriptionId
        self.subscriptionName = subscriptionName
        self.title = title
        self.link = link
        self.summary = summary
        self.pubDate = pubDate
    }
}

/// 轻量 RSS 2.0 / Atom XML 解析器（无第三方依赖，纯 Foundation XMLParser）
public final class SimpleRssXMLParser: NSObject, XMLParserDelegate {
    private let subscriptionId: String
    private let subscriptionName: String
    private var articles: [RssArticleItem] = []

    private var insideEntry = false
    private var currentElement = ""
    private var currentTitle = ""
    private var currentLink = ""
    private var currentSummary = ""
    private var currentDate = ""

    public init(subscriptionId: String, subscriptionName: String) {
        self.subscriptionId = subscriptionId
        self.subscriptionName = subscriptionName
    }

    public static func parse(data: Data, subscriptionId: String, subscriptionName: String) -> [RssArticleItem] {
        let delegate = SimpleRssXMLParser(subscriptionId: subscriptionId, subscriptionName: subscriptionName)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.articles
    }

    public func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let lower = elementName.lowercased()
        currentElement = lower
        if lower == "item" || lower == "entry" {
            insideEntry = true
            currentTitle = ""
            currentLink = ""
            currentSummary = ""
            currentDate = ""
        } else if insideEntry && lower == "link", let href = attributeDict["href"], !href.isEmpty {
            currentLink = href
        }
    }

    public func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard insideEntry else { return }
        switch currentElement {
        case "title":
            currentTitle += string
        case "link":
            currentLink += string
        case "description", "summary", "content", "content:encoded":
            currentSummary += string
        case "pubdate", "updated", "published", "dc:date":
            currentDate += string
        default:
            break
        }
    }

    public func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let lower = elementName.lowercased()
        if lower == "item" || lower == "entry" {
            insideEntry = false
            let title = cleanHTML(currentTitle)
            let link = currentLink.trimmingCharacters(in: .whitespacesAndNewlines)
            let summary = cleanHTML(currentSummary)
            let date = currentDate.trimmingCharacters(in: .whitespacesAndNewlines)
            if !title.isEmpty {
                articles.append(
                    RssArticleItem(
                        subscriptionId: subscriptionId,
                        subscriptionName: subscriptionName,
                        title: title,
                        link: link,
                        summary: String(summary.prefix(240)),
                        pubDate: date
                    )
                )
            }
        }
        currentElement = ""
    }

    private func cleanHTML(_ raw: String) -> String {
        let stripped = raw.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        return stripped
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

@MainActor
public final class SubscriptionStore: ObservableObject {
    @Published public private(set) var subscriptions: [SourceSubscription] = []
    @Published public private(set) var rssArticles: [RssArticleItem] = []

    private let subsKey = "glassread.subscriptions.v1"
    private let articlesKey = "glassread.rss.articles.v1"

    public init() {
        load()
    }

    public func addSubscription(name: String, url: String, kind: SubscriptionKind) {
        let trimmedUrl = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedUrl.isEmpty else { return }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = trimmedName.isEmpty ? (URL(string: trimmedUrl)?.host ?? "未命名订阅") : trimmedName

        if let idx = subscriptions.firstIndex(where: { $0.url == trimmedUrl }) {
            subscriptions[idx].name = finalName
            subscriptions[idx].kind = kind
        } else {
            subscriptions.insert(
                SourceSubscription(name: finalName, url: trimmedUrl, kind: kind),
                at: 0
            )
        }
        persist()
        ReadLog.info(.subscription, "新增/更新订阅：\(finalName) (\(kind.rawValue))", detail: trimmedUrl)
    }

    public func removeSubscription(id: String) {
        subscriptions.removeAll(where: { $0.id == id })
        rssArticles.removeAll(where: { $0.subscriptionId == id })
        persist()
    }

    /// 同步单个订阅（书源订阅自动解析并合并至 BookSourceStore；RSS 订阅解析文章列表）
    public func syncSubscription(_ sub: SourceSubscription, bookSourceStore: BookSourceStore) async -> String {
        guard let url = URL(string: sub.url) else {
            let msg = "无效的订阅链接"
            updateStatus(id: sub.id, count: sub.lastItemCount, message: msg)
            ReadLog.error(.subscription, "订阅同步失败：\(sub.name)", detail: msg)
            return msg
        }

        let start = Date()
        do {
            var req = URLRequest(url: url)
            req.timeoutInterval = 20
            req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
            let (data, response) = try await URLSession.shared.data(for: req)
            let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
            let elapsedMs = Int(Date().timeIntervalSince(start) * 1000)

            guard (200...299).contains(statusCode) else {
                let msg = "HTTP \(statusCode)（\(elapsedMs)ms）"
                updateStatus(id: sub.id, count: sub.lastItemCount, message: "同步失败：\(msg)")
                ReadLog.error(.subscription, "订阅请求异常：\(sub.name)", detail: "\(msg) \(sub.url)")
                return "同步失败：\(msg)"
            }

            switch sub.kind {
            case .bookSourceRepo:
                let (parsed, warnings) = try LegadoBookSourceParser.parse(data: data, subscriptionId: sub.id)
                let (added, updated) = bookSourceStore.importSources(parsed, keepEnabledState: true)
                let warnNote = warnings.isEmpty ? "" : "，跳过 \(warnings.count) 条"
                let msg = "已同步 \(parsed.count) 条书源（新增 \(added) / 更新 \(updated)\(warnNote) · \(elapsedMs)ms）"
                updateStatus(id: sub.id, count: parsed.count, message: msg)
                ReadLog.info(.subscription, "书源订阅同步成功：\(sub.name)", detail: msg)
                return msg

            case .rssFeed:
                // 兼容 Legado RssSource JSON 或标准 RSS/Atom XML
                let articles = SimpleRssXMLParser.parse(data: data, subscriptionId: sub.id, subscriptionName: sub.name)
                if !articles.isEmpty {
                    rssArticles.removeAll(where: { $0.subscriptionId == sub.id })
                    rssArticles.insert(contentsOf: articles, at: 0)
                    if rssArticles.count > 300 {
                        rssArticles = Array(rssArticles.prefix(300))
                    }
                    let msg = "已拉取 \(articles.count) 篇资讯（\(elapsedMs)ms）"
                    updateStatus(id: sub.id, count: articles.count, message: msg)
                    ReadLog.info(.subscription, "RSS 订阅拉取成功：\(sub.name)", detail: msg)
                    return msg
                } else {
                    let msg = "未解析到 RSS/Atom 条目（请确认链接为标准 RSS/Atom XML）"
                    updateStatus(id: sub.id, count: 0, message: msg)
                    ReadLog.warn(.subscription, "RSS 订阅无条目：\(sub.name)", detail: sub.url)
                    return msg
                }
            }
        } catch {
            let msg = "拉取失败：\(error.localizedDescription)"
            updateStatus(id: sub.id, count: sub.lastItemCount, message: msg)
            ReadLog.error(.subscription, "订阅异常：\(sub.name)", detail: error.localizedDescription)
            return msg
        }
    }

    public func syncAll(bookSourceStore: BookSourceStore) async -> String {
        guard !subscriptions.isEmpty else { return "暂无订阅项" }
        var ok = 0
        for sub in subscriptions {
            let res = await syncSubscription(sub, bookSourceStore: bookSourceStore)
            if !res.contains("失败") && !res.contains("无效") {
                ok += 1
            }
        }
        return "已完成 \(ok)/\(subscriptions.count) 个订阅更新"
    }

    public func restoreFromBackup(_ incoming: [SourceSubscription], replaceExisting: Bool) {
        if replaceExisting {
            subscriptions = incoming
            persist()
            return
        }
        for item in incoming {
            if let idx = subscriptions.firstIndex(where: { $0.url == item.url }) {
                subscriptions[idx] = item
            } else {
                subscriptions.append(item)
            }
        }
        persist()
    }

    private func updateStatus(id: String, count: Int, message: String) {
        guard let idx = subscriptions.firstIndex(where: { $0.id == id }) else { return }
        subscriptions[idx].lastUpdatedAt = Date()
        subscriptions[idx].lastItemCount = count
        subscriptions[idx].lastStatusMessage = message
        persist()
    }

    private func load() {
        if let data = UserDefaults.standard.data(forKey: subsKey),
           let decoded = try? JSONDecoder().decode([SourceSubscription].self, from: data) {
            self.subscriptions = decoded
        }
        if let data = UserDefaults.standard.data(forKey: articlesKey),
           let decoded = try? JSONDecoder().decode([RssArticleItem].self, from: data) {
            self.rssArticles = decoded
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(subscriptions) {
            UserDefaults.standard.set(data, forKey: subsKey)
        }
        if let data = try? JSONEncoder().encode(rssArticles) {
            UserDefaults.standard.set(data, forKey: articlesKey)
        }
    }
}
