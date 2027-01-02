import Foundation

public struct BookSourceDebugReport: Sendable {
    public let sourceName: String
    public let sourceUrl: String
    public let keyword: String
    public let requestUrl: String
    public let statusCode: Int
    public let elapsedMs: Int
    public let matchedCount: Int
    public let sampleTitles: [String]
    public let logs: [String]
    public let status: BookSourceHealthStatus
    public let summary: String
}

/// 轻量原生 Legado 3.0 规则执行、网络导入与调试引擎（无第三方依赖）
public actor LegadoRuleEngine {
    public static let shared = LegadoRuleEngine()

    private let session: URLSession
    private let defaultUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    public init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 12
        cfg.timeoutIntervalForResource = 20
        self.session = URLSession(configuration: cfg)
    }

    public func searchEnabledSources(
        _ sources: [LegadoBookSource],
        keyword: String,
        page: Int = 1
    ) async -> [BookItem] {
        guard !sources.isEmpty else { return [] }
        return await withTaskGroup(of: [BookItem].self, returning: [BookItem].self) { group in
            for src in sources {
                group.addTask { [self] in
                    await self.search(source: src, keyword: keyword, page: page)
                }
            }
            var combined: [BookItem] = []
            for await items in group {
                combined.append(contentsOf: items)
            }
            return combined
        }
    }

    // MARK: - 网络导入书源 JSON

    public func fetchBookSources(from urlString: String) async throws -> (sources: [LegadoBookSource], warnings: [String]) {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            throw DahuilangError.invalidURL
        }
        ReadLog.info(.source, "开始从网络拉取书源", detail: trimmed)
        var req = URLRequest(url: url)
        req.setValue(defaultUA, forHTTPHeaderField: "User-Agent")
        let start = Date()
        let (data, response) = try await session.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        let ms = Int(Date().timeIntervalSince(start) * 1000)
        guard (200...299).contains(code) else {
            ReadLog.error(.source, "网络导入书源失败：HTTP \(code)（\(ms)ms）", detail: trimmed)
            throw DahuilangError.networkFailure("HTTP \(code)")
        }
        let parsed = try LegadoBookSourceParser.parse(data: data)
        ReadLog.info(.source, "网络书源解析成功：\(parsed.sources.count) 条（\(ms)ms）", detail: trimmed)
        return parsed
    }

    // MARK: - 书源调试与校验（对标 Legado 调试源）

    public func debugSource(_ source: LegadoBookSource, keyword: String = "系统") async -> BookSourceDebugReport {
        var logs: [String] = []
        let start = Date()
        logs.append("开始调试书源：\(source.bookSourceName) (\(source.bookSourceUrl))")
        logs.append("测试关键词：\(keyword)")

        guard let request = buildSearchRequest(for: source, keyword: keyword, page: 1) else {
            let msg = "searchUrl 缺失或无法构建有效请求地址"
            logs.append("❌ \(msg)")
            ReadLog.warn(.source, "调试书源失败：\(source.bookSourceName)", detail: msg)
            return BookSourceDebugReport(
                sourceName: source.bookSourceName,
                sourceUrl: source.bookSourceUrl,
                keyword: keyword,
                requestUrl: source.searchUrl ?? source.bookSourceUrl,
                statusCode: 0,
                elapsedMs: 0,
                matchedCount: 0,
                sampleTitles: [],
                logs: logs,
                status: .failed,
                summary: msg
            )
        }

        let reqUrlStr = request.url?.absoluteString ?? source.bookSourceUrl
        logs.append("请求：\(request.httpMethod ?? "GET") \(reqUrlStr)")

        do {
            let (data, response) = try await session.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            let elapsedMs = Int(Date().timeIntervalSince(start) * 1000)
            logs.append("响应：HTTP \(code) · \(data.count) bytes · \(elapsedMs)ms")

            guard (200...399).contains(code) else {
                let summary = "HTTP \(code)（\(elapsedMs)ms）"
                logs.append("❌ 源站返回异常状态码")
                ReadLog.warn(.source, "书源验活异常：\(source.bookSourceName)", detail: summary)
                return BookSourceDebugReport(
                    sourceName: source.bookSourceName,
                    sourceUrl: source.bookSourceUrl,
                    keyword: keyword,
                    requestUrl: reqUrlStr,
                    statusCode: code,
                    elapsedMs: elapsedMs,
                    matchedCount: 0,
                    sampleTitles: [],
                    logs: logs,
                    status: .failed,
                    summary: summary
                )
            }

            let books = parseSearchResults(data: data, source: source, logs: &logs)
            let titles = Array(books.prefix(5).map(\.name))
            let status: BookSourceHealthStatus
            let summary: String
            if !books.isEmpty {
                status = .healthy
                summary = "可用 · 匹配 \(books.count) 本 · \(elapsedMs)ms"
                logs.append("✅ 解析成功，前 \(titles.count) 本：\(titles.joined(separator: " / "))")
            } else if data.count > 120 {
                status = .warning
                summary = "源站可达（HTTP \(code) · \(elapsedMs)ms），但未匹配到规则结果"
                logs.append("⚠️ 源站响应正常，但规则未提取到书籍（可能含 JS/复杂 CSS 规则或无此书）")
            } else {
                status = .failed
                summary = "响应内容过短（\(data.count)B · \(elapsedMs)ms）"
                logs.append("❌ 响应内容过短，疑似反爬或接口失效")
            }

            ReadLog.info(.source, "书源调试完成：\(source.bookSourceName)", detail: summary)
            return BookSourceDebugReport(
                sourceName: source.bookSourceName,
                sourceUrl: source.bookSourceUrl,
                keyword: keyword,
                requestUrl: reqUrlStr,
                statusCode: code,
                elapsedMs: elapsedMs,
                matchedCount: books.count,
                sampleTitles: titles,
                logs: logs,
                status: status,
                summary: summary
            )
        } catch {
            let elapsedMs = Int(Date().timeIntervalSince(start) * 1000)
            let summary = "网络错误：\(error.localizedDescription)"
            logs.append("❌ \(summary)")
            ReadLog.error(.source, "书源调试网络异常：\(source.bookSourceName)", detail: summary)
            return BookSourceDebugReport(
                sourceName: source.bookSourceName,
                sourceUrl: source.bookSourceUrl,
                keyword: keyword,
                requestUrl: reqUrlStr,
                statusCode: 0,
                elapsedMs: elapsedMs,
                matchedCount: 0,
                sampleTitles: [],
                logs: logs,
                status: .failed,
                summary: summary
            )
        }
    }

    public func search(source: LegadoBookSource, keyword: String, page: Int = 1) async -> [BookItem] {
        guard let request = buildSearchRequest(for: source, keyword: keyword, page: page) else {
            return []
        }
        do {
            let (data, response) = try await session.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200...399).contains(code) else { return [] }
            var logs: [String] = []
            return parseSearchResults(data: data, source: source, logs: &logs)
        } catch {
            ReadLog.warn(.source, "自定义书源搜索失败：\(source.bookSourceName)", detail: error.localizedDescription)
            return []
        }
    }

    // MARK: - URL 构建（兼容 Legado {{key}}, {{page}} 及 ,{"method":"POST",...} 语法）

    public nonisolated func buildSearchRequest(for source: LegadoBookSource, keyword: String, page: Int = 1) -> URLRequest? {
        let baseUrl = source.bookSourceUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawSearch = (source.searchUrl ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let encodedKey = keyword.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? keyword

        let template: String
        if rawSearch.isEmpty {
            template = baseUrl
        } else {
            template = rawSearch
        }

        // 拆分 Legado 规则尾部的 ,{jsonOption}
        var urlPart = template
        var optionJSON: [String: Any]? = nil
        if let range = template.range(of: ",{") {
            urlPart = String(template[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let optStr = String(template[template.index(after: range.lowerBound)...])
                .replacingOccurrences(of: "{{key}}", with: keyword)
                .replacingOccurrences(of: "{{page}}", with: "\(page)")
            if let data = optStr.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                optionJSON = obj
            }
        }

        var resolved = urlPart
            .replacingOccurrences(of: "{{key}}", with: encodedKey)
            .replacingOccurrences(of: "{{page}}", with: "\(page)")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if !resolved.hasPrefix("http://") && !resolved.hasPrefix("https://") {
            let cleanBase = baseUrl.hasSuffix("/") ? String(baseUrl.dropLast()) : baseUrl
            if resolved.hasPrefix("/") {
                resolved = cleanBase + resolved
            } else {
                resolved = cleanBase + "/" + resolved
            }
        }

        guard let url = URL(string: resolved) else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = (optionJSON?["method"] as? String)?.uppercased() ?? "GET"
        req.setValue(defaultUA, forHTTPHeaderField: "User-Agent")

        if let headerStr = source.header,
           let data = headerStr.data(using: .utf8),
           let hdr = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for (k, v) in hdr {
                req.setValue("\(v)", forHTTPHeaderField: k)
            }
        }
        if let headers = optionJSON?["headers"] as? [String: Any] {
            for (k, v) in headers {
                req.setValue("\(v)", forHTTPHeaderField: k)
            }
        }
        if let bodyStr = optionJSON?["body"] as? String, req.httpMethod == "POST" {
            req.httpBody = bodyStr.data(using: .utf8)
            if req.value(forHTTPHeaderField: "Content-Type") == nil {
                req.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
            }
        }
        return req
    }

    // MARK: - JSON / HTML 轻量结果提取

    private nonisolated func parseSearchResults(data: Data, source: LegadoBookSource, logs: inout [String]) -> [BookItem] {
        // 1. 优先尝试 JSON 路径解析（兼容 $.data.list 等 Legado JSONPath）
        if let jsonObj = try? JSONSerialization.jsonObject(with: data, options: []) {
            logs.append("响应格式识别为 JSON")
            let listRule = source.ruleSearch?.bookList ?? ""
            let listNodes = extractJSONArray(from: jsonObj, rule: listRule)
            logs.append("JSON 列表规则「\(listRule.isEmpty ? "自动探测" : listRule)」命中 \(listNodes.count) 项")

            var items: [BookItem] = []
            for (idx, node) in listNodes.prefix(30).enumerated() {
                let name = extractJSONString(from: node, rule: source.ruleSearch?.name)
                    ?? fallbackString(node, keys: ["book_name", "bookName", "name", "title"])
                    ?? ""
                guard !name.isEmpty else { continue }
                let author = extractJSONString(from: node, rule: source.ruleSearch?.author)
                    ?? fallbackString(node, keys: ["author", "author_name", "authorName"])
                    ?? "佚名"
                let bookUrl = extractJSONString(from: node, rule: source.ruleSearch?.bookUrl)
                    ?? fallbackString(node, keys: ["book_id", "bookId", "id", "url", "bookUrl"])
                    ?? "\(idx)"
                let cover = extractJSONString(from: node, rule: source.ruleSearch?.coverUrl)
                    ?? fallbackString(node, keys: ["thumb_url", "cover", "coverUrl", "img"])
                    ?? ""
                let intro = extractJSONString(from: node, rule: source.ruleSearch?.intro)
                    ?? fallbackString(node, keys: ["abstract", "intro", "description", "desc"])
                    ?? ""
                let lastCh = extractJSONString(from: node, rule: source.ruleSearch?.lastChapter)
                    ?? fallbackString(node, keys: ["last_chapter_title", "lastChapter", "latestChapter"])
                    ?? ""
                items.append(
                    BookItem(
                        bookId: bookUrl,
                        name: name,
                        author: author,
                        coverUrl: resolveURL(cover, base: source.bookSourceUrl),
                        abstract: intro,
                        source: source.bookSourceName,
                        tab: "书源",
                        tocUrl: resolveURL(bookUrl, base: source.bookSourceUrl),
                        lastChapterTitle: lastCh
                    )
                )
            }
            return items
        }

        // 2. HTML 轻量锚点探测（提取常见小说链接标题用于验活预览）
        if let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .ascii) {
            logs.append("响应格式识别为 HTML（\(html.count) 字符）")
            if let regex = try? NSRegularExpression(pattern: #"<a[^>]+href=["']([^"']+)["'][^>]*>([^<]{2,40})</a>"#, options: [.caseInsensitive]) {
                let ns = html as NSString
                let matches = regex.matches(in: html, range: NSRange(location: 0, length: ns.length))
                var items: [BookItem] = []
                var seen: Set<String> = []
                for m in matches {
                    guard m.numberOfRanges >= 3 else { continue }
                    let href = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
                    let text = ns.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard text.count >= 2,
                          !text.contains("首页"),
                          !text.contains("登录"),
                          !text.contains("注册"),
                          !href.hasPrefix("javascript:"),
                          !seen.contains(text) else { continue }
                    seen.insert(text)
                    items.append(
                        BookItem(
                            bookId: resolveURL(href, base: source.bookSourceUrl),
                            name: text,
                            author: source.bookSourceName,
                            source: source.bookSourceName,
                            tab: "书源",
                            tocUrl: resolveURL(href, base: source.bookSourceUrl)
                        )
                    )
                    if items.count >= 15 { break }
                }
                return items
            }
        }
        return []
    }

    private nonisolated func extractJSONArray(from root: Any, rule: String) -> [[String: Any]] {
        let cleaned = rule
            .replacingOccurrences(of: "@json:", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleaned.isEmpty {
            let path = cleaned.hasPrefix("$.") ? String(cleaned.dropFirst(2)) : cleaned.trimmingCharacters(in: CharacterSet(charactersIn: "$."))
            var current: Any? = root
            for segment in path.split(separator: ".") {
                let key = String(segment).replacingOccurrences(of: "[*]", with: "")
                if let dict = current as? [String: Any] {
                    current = dict[key]
                } else {
                    current = nil
                    break
                }
            }
            if let arr = current as? [[String: Any]] {
                return arr
            }
        }
        if let arr = root as? [[String: Any]] { return arr }
        if let dict = root as? [String: Any] {
            for key in ["data", "list", "books", "book_list", "items", "result"] {
                if let arr = dict[key] as? [[String: Any]] { return arr }
                if let nested = dict[key] as? [String: Any] {
                    for subKey in ["list", "books", "book_list", "items", "data"] {
                        if let arr = nested[subKey] as? [[String: Any]] { return arr }
                    }
                }
            }
        }
        return []
    }

    private nonisolated func extractJSONString(from node: [String: Any], rule: String?) -> String? {
        guard let rule else { return nil }
        let cleaned = rule
            .replacingOccurrences(of: "@json:", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        let path = cleaned.hasPrefix("$.") ? String(cleaned.dropFirst(2)) : cleaned.trimmingCharacters(in: CharacterSet(charactersIn: "$."))
        var current: Any? = node
        for segment in path.split(separator: ".") {
            if let dict = current as? [String: Any] {
                current = dict[String(segment)]
            } else {
                current = nil
                break
            }
        }
        if let s = current as? String, !s.isEmpty { return s }
        if let n = current as? NSNumber { return n.stringValue }
        return nil
    }

    private nonisolated func fallbackString(_ node: [String: Any], keys: [String]) -> String? {
        for k in keys {
            if let s = node[k] as? String, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return s
            }
            if let n = node[k] as? NSNumber {
                return n.stringValue
            }
        }
        return nil
    }

    private nonisolated func resolveURL(_ raw: String, base: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") {
            return trimmed
        }
        if trimmed.hasPrefix("//") {
            return "https:" + trimmed
        }
        let cleanBase = base.hasSuffix("/") ? String(base.dropLast()) : base
        if trimmed.hasPrefix("/") {
            return cleanBase + trimmed
        }
        return cleanBase + "/" + trimmed
    }
}
