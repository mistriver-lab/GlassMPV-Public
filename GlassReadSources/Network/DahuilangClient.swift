import Foundation

public enum DahuilangError: LocalizedError, Sendable {
    case invalidURL
    case networkFailure(String)
    case serverMessage(String)
    case invalidJSON

    public var errorDescription: String? {
        switch self {
        case .invalidURL: return "无效的接口地址"
        case .networkFailure(let detail): return "网络请求失败：\(detail)"
        case .serverMessage(let msg): return msg
        case .invalidJSON: return "响应数据解析失败"
        }
    }
}

public struct DahuilangUserInfo: Sendable {
    public let email: String
    public let nickname: String
    public let vipSummary: String
    public let dayReadCount: Int
    public let allReadCount: Int
}

public actor DahuilangClient {
    public static let shared = DahuilangClient()

    private let session: URLSession
    private let userAgent = "Mozilla/5.0 (Linux; Android 6.0; Nexus 5 Build/MRA58N) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/138.0.0.0 Mobile Safari/537.36"

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = 15
            config.timeoutIntervalForResource = 30
            self.session = URLSession(configuration: config)
        }
    }

    public func healthCheck(host: String) async -> (healthy: Bool, latencyMs: Int) {
        guard let url = URL(string: "\(normalize(host))/health") else {
            return (false, 0)
        }
        let start = Date()
        do {
            let (data, _) = try await session.data(from: url)
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            if let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               (dict["status"] as? String) == "healthy" {
                return (true, ms)
            }
            return (false, ms)
        } catch {
            return (false, Int(Date().timeIntervalSince(start) * 1000))
        }
    }

    public func login(email: String, password: String, host: String) async throws -> (token: String, message: String) {
        let base = normalize(host)
        let body: [String: Any] = ["register_email": email, "password": password]
        let dict = try await requestJSON(urlString: "\(base)/login_api", method: "POST", jsonBody: body, cookie: nil)
        let code = intValue(dict["code"]) ?? -1
        if code == 0, let key = stringValue(dict["key"]), !key.isEmpty {
            return (key, "登录成功")
        }
        throw DahuilangError.serverMessage(stringValue(dict["msg"]) ?? "登录失败，请检查邮箱密码")
    }

    public func fetchUserInfo(host: String, token: String, deviceId: String) async throws -> DahuilangUserInfo {
        let base = normalize(host)
        let cookie = makeQtCookie(token: token, deviceId: deviceId)
        let dict = try await requestJSON(urlString: "\(base)/user_api", method: "POST", jsonBody: nil, cookie: cookie)
        guard dict["id"] != nil else {
            throw DahuilangError.serverMessage(stringValue(dict["msg"]) ?? "未登录或登录已过期")
        }
        let vipLevel = intValue(dict["vip_level"]) ?? 0
        let vipEnd = intValue(dict["vip_end_time"]) ?? 0
        let vipText: String
        if vipEnd > 0 {
            let now = Int(Date().timeIntervalSince1970)
            let label = vipLevel == 1 ? "VIP" : "SVIP"
            if now > vipEnd {
                vipText = "\(label)（已过期）"
            } else if vipEnd >= 1912946812 {
                vipText = "\(label)（永久）"
            } else {
                let date = Date(timeIntervalSince1970: TimeInterval(vipEnd))
                let fmt = DateFormatter()
                fmt.dateFormat = "yyyy-MM-dd"
                vipText = "\(label)（\(fmt.string(from: date))）"
            }
        } else {
            vipText = "未开通 VIP"
        }
        return DahuilangUserInfo(
            email: stringValue(dict["email"]) ?? "",
            nickname: stringValue(dict["nickname"]) ?? "书友",
            vipSummary: vipText,
            dayReadCount: intValue(dict["day_read_count"]) ?? 0,
            allReadCount: intValue(dict["all_read_count"]) ?? 0
        )
    }

    public func search(
        keyword: String,
        source: String,
        tab: String = "小说",
        page: Int = 1,
        host: String,
        token: String,
        deviceId: String
    ) async throws -> (books: [BookItem], usedHost: String) {
        let qTitle = encodeQuery(keyword)
        let qTab = encodeQuery(tab)
        let qSource = encodeQuery(source)
        let path = "/search?title=\(qTitle)&tab=\(qTab)&source=\(qSource)&page=\(page)&disabled_sources=0"
        let cookie = makeQtCookie(token: token, deviceId: deviceId)
        let (dict, usedHost) = try await requestWithFailover(
            primaryHost: host,
            path: path,
            method: "GET",
            jsonBody: nil,
            cookie: cookie
        )
        let list = Self.parseBookArray(dict["data"], defaultSource: source, defaultTab: tab)
        return (list, usedHost)
    }

    public func fetchDiscoverStyles(
        source: String = "番茄",
        sourceType: String = "男频",
        tab: String = "小说",
        filter: FanqieFilterState = FanqieFilterState(),
        host: String
    ) async throws -> (categories: [DiscoverCategory], usedHost: String) {
        let path = "/discovestyle?source=\(encodeQuery(source))&source_type=\(encodeQuery(sourceType))&tab=\(encodeQuery(tab))"
        let (dict, usedHost) = try await requestWithFailover(
            primaryHost: host,
            path: path,
            method: "GET",
            jsonBody: nil,
            cookie: nil
        )
        let excluded: Set<String> = ["点击登录可切换来源", "切换后长按刷新即可"]
        var results: [DiscoverCategory] = []
        if let arr = dict["data"] as? [[String: Any]] {
            for item in arr {
                let title = stringValue(item["title"]) ?? ""
                var url = stringValue(item["url"]) ?? ""
                guard !title.isEmpty, !url.isEmpty, !excluded.contains(title) else { continue }
                if source == "番茄" && tab == "小说" && filter.isActive {
                    let isCategory = url.contains("/get_discover?")
                        && url.contains("source=番茄")
                        && url.contains("&type=")
                        && !url.contains("&bdtype=")
                        && !url.contains("&is_ranking=1")
                    if isCategory && !url.contains("&selected_items=") {
                        url += "&selected_items=\(filter.selectedItemsQueryValue)"
                    }
                }
                results.append(DiscoverCategory(title: title, url: url))
            }
        }
        return (results, usedHost)
    }

    public func fetchDiscoverBooks(
        categoryUrl: String,
        page: Int,
        host: String
    ) async throws -> [BookItem] {
        var resolved = categoryUrl
            .replacingOccurrences(of: "{{page}}", with: "\(page)")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if resolved.hasPrefix("/") {
            resolved = normalize(host) + resolved
        } else if !resolved.hasPrefix("http") {
            resolved = "\(normalize(host))/\(resolved)"
        }
        let dict = try await requestJSON(urlString: resolved, method: "GET", jsonBody: nil, cookie: nil)
        return Self.parseBookArray(dict["data"], defaultSource: "番茄", defaultTab: "小说")
    }

    public func fetchBookDetail(
        bookId: String,
        source: String,
        tab: String = "小说",
        host: String,
        token: String,
        deviceId: String
    ) async throws -> (book: BookItem, usedHost: String) {
        let variable = encodeQuery("{\"custom\":\"\"}")
        let path = "/detail?book_id=\(encodeQuery(bookId))&source=\(encodeQuery(source))&tab=\(encodeQuery(tab))&variable=\(variable)"
        let cookie = makeQtCookie(token: token, deviceId: deviceId)
        let (dict, usedHost) = try await requestWithFailover(
            primaryHost: host,
            path: path,
            method: "POST",
            jsonBody: ["html": ""],
            cookie: cookie
        )
        guard let dataDict = dict["data"] as? [String: Any] else {
            throw DahuilangError.serverMessage(stringValue(dict["msg"]) ?? "获取书籍详情失败")
        }
        return (Self.parseBook(dataDict, defaultSource: source, defaultTab: tab), usedHost)
    }

    public func fetchCatalog(
        bookId: String,
        source: String,
        tab: String = "小说",
        host: String,
        token: String,
        deviceId: String
    ) async throws -> (chapters: [ChapterItem], usedHost: String) {
        let variable = encodeQuery("{\"custom\":\"\"}")
        let path = "/catalog?book_id=\(encodeQuery(bookId))&source=\(encodeQuery(source))&tab=\(encodeQuery(tab))&variable=\(variable)"
        let cookie = makeQtCookie(token: token, deviceId: deviceId)
        let (dict, usedHost) = try await requestWithFailover(
            primaryHost: host,
            path: path,
            method: "POST",
            jsonBody: ["html": ""],
            cookie: cookie
        )
        guard let arr = dict["data"] as? [[String: Any]] else {
            throw DahuilangError.serverMessage(stringValue(dict["msg"]) ?? "目录获取失败")
        }
        let chapters = arr.enumerated().map { idx, item in
            ChapterItem(
                index: idx,
                itemId: stringValue(item["item_id"]) ?? "\(idx)",
                title: stringValue(item["title"]) ?? "第\(idx + 1)章",
                source: stringValue(item["source"]) ?? source,
                tab: stringValue(item["tab"]) ?? tab,
                tocUrl: stringValue(item["toc_url"]) ?? "",
                updateTime: stringValue(item["first_pass_time"]) ?? ""
            )
        }
        return (chapters, usedHost)
    }

    public func fetchChapterContent(
        bookId: String,
        itemId: String,
        title: String,
        source: String,
        tab: String = "小说",
        enableReview: Bool,
        includeChapterReview: Bool,
        fanqieSessionId: String,
        host: String,
        token: String,
        deviceId: String
    ) async throws -> (payload: ChapterContentPayload, usedHost: String) {
        let useReview = enableReview && tab == "小说" && ContentHTMLParser.isReviewSupported(source: source)
        let path = useReview ? "/content?review=1" : "/content"
        let cookie = makeQtCookie(token: token, deviceId: deviceId)
        let body: [String: Any] = [
            "html": "",
            "item_id": itemId,
            "source": source,
            "tab": tab,
            "tone_id": "4",
            "variable": "{\"custom\":\"\"}",
            "version": "4.11.5.1",
            "app": "阅读神评表情",
            "god": enableReview
        ]
        let (dict, usedHost) = try await requestWithFailover(
            primaryHost: host,
            path: path,
            method: "POST",
            jsonBody: body,
            cookie: cookie
        )
        let rawContent = stringValue(dict["content"]) ?? ""
        let rawMsg = stringValue(dict["msg"])
        var parsed = ContentHTMLParser.parse(
            rawHTML: rawContent,
            bookId: bookId,
            itemId: itemId,
            title: title,
            source: source,
            tab: tab,
            baseHost: usedHost,
            fanqieSessionId: fanqieSessionId,
            includeChapterReview: includeChapterReview
        )
        if let rawMsg, !rawMsg.contains("invalid memory address or nil pointer dereference") {
            parsed = ChapterContentPayload(
                bookId: parsed.bookId,
                itemId: parsed.itemId,
                title: parsed.title,
                paragraphs: parsed.paragraphs,
                chapterReviewUrl: parsed.chapterReviewUrl,
                rawMessage: rawMsg
            )
        }
        return (parsed, usedHost)
    }

    public func syncBookToDahuilangShelf(
        book: BookItem,
        chapterItemId: String,
        chapterTitle: String,
        host: String,
        token: String,
        deviceId: String
    ) async {
        guard !token.isEmpty else { return }
        let base = normalize(host)
        let cookie = makeQtCookie(token: token, deviceId: deviceId)
        var body: [String: Any] = [
            "book_id": book.bookId,
            "book_name": book.name,
            "author": book.author,
            "thumb_url": book.coverUrl,
            "source": book.source,
            "tab": book.tab,
            "read_status": 1,
            "last_chapter_item_id": chapterItemId,
            "last_chapter_title": chapterTitle
        ]
        if let check = try? await requestJSON(
            urlString: "\(base)/check_book_in_book_shelf",
            method: "POST",
            jsonBody: body,
            cookie: cookie
        ),
           let data = check["data"] as? [String: Any],
           let existingId = data["id"] {
            body["id"] = existingId
            _ = try? await requestJSON(
                urlString: "\(base)/update_book_shelf",
                method: "POST",
                jsonBody: body,
                cookie: cookie
            )
        } else {
            _ = try? await requestJSON(
                urlString: "\(base)/add_book_to_book_shelf",
                method: "POST",
                jsonBody: body,
                cookie: cookie
            )
        }
    }

    // MARK: - Helpers

    private func requestWithFailover(
        primaryHost: String,
        path: String,
        method: String,
        jsonBody: [String: Any]?,
        cookie: String?
    ) async throws -> (dict: [String: Any], usedHost: String) {
        let primary = normalize(primaryHost)
        var candidates = [primary]
        for h in DahuilangHosts.defaults where normalize(h) != primary {
            candidates.append(normalize(h))
        }
        var lastError: Error = DahuilangError.networkFailure("所有线路均不可用")
        for candidate in candidates.prefix(4) {
            do {
                let dict = try await requestJSON(
                    urlString: "\(candidate)\(path)",
                    method: method,
                    jsonBody: jsonBody,
                    cookie: cookie
                )
                return (dict, candidate)
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    public func fetchRawData(
        urlString: String,
        method: String = "GET",
        jsonBodyData: Data? = nil,
        cookie: String? = nil
    ) async throws -> Data {
        guard let url = URL(string: urlString) else {
            throw DahuilangError.invalidURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        if let cookie, !cookie.isEmpty {
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
        }
        if let jsonBodyData {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = jsonBodyData
        }
        let (data, _) = try await session.data(for: request)
        return data
    }

    private func requestJSON(
        urlString: String,
        method: String,
        jsonBody: [String: Any]?,
        cookie: String?
    ) async throws -> [String: Any] {
        let bodyData = try jsonBody.map { try JSONSerialization.data(withJSONObject: $0) }
        let data = try await fetchRawData(urlString: urlString, method: method, jsonBodyData: bodyData, cookie: cookie)
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw DahuilangError.invalidJSON
        }
        return obj
    }

    public nonisolated static func parseBookArray(_ raw: Any?, defaultSource: String, defaultTab: String) -> [BookItem] {
        guard let arr = raw as? [[String: Any]] else { return [] }
        return arr.map { parseBook($0, defaultSource: defaultSource, defaultTab: defaultTab) }
    }

    public nonisolated static func parseBook(_ dict: [String: Any], defaultSource: String, defaultTab: String) -> BookItem {
        BookItem(
            bookId: staticStringValue(dict["book_id"]) ?? UUID().uuidString,
            name: staticStringValue(dict["book_name"]) ?? "未命名书籍",
            author: staticStringValue(dict["author"]) ?? "佚名",
            coverUrl: staticStringValue(dict["thumb_url"]) ?? "",
            abstract: staticStringValue(dict["abstract"]) ?? "",
            category: staticStringValue(dict["category"]) ?? "",
            score: staticStringValue(dict["score"]) ?? "",
            status: staticStringValue(dict["status"]) ?? "",
            wordCount: staticStringValue(dict["word_number"]) ?? "",
            tags: staticStringValue(dict["tags"]) ?? "",
            source: staticStringValue(dict["source"]) ?? defaultSource,
            tab: staticStringValue(dict["tab"]) ?? defaultTab,
            tocUrl: staticStringValue(dict["toc_url"]) ?? "",
            lastChapterTitle: staticStringValue(dict["last_chapter_title"]) ?? "",
            lastUpdateTime: staticStringValue(dict["last_chapter_update_time"]) ?? staticStringValue(dict["last_update_time"]) ?? "",
            role: staticStringValue(dict["role"]) ?? "",
            copyrightInfo: staticStringValue(dict["copyright_info"]) ?? ""
        )
    }

    private nonisolated static func staticStringValue(_ raw: Any?) -> String? {
        if let s = raw as? String { return s }
        if let n = raw as? NSNumber { return n.stringValue }
        return nil
    }

    private func makeQtCookie(token: String, deviceId: String) -> String? {
        guard !token.isEmpty else { return nil }
        return "qttoken=\(token); deviceId=\(deviceId);"
    }

    private func normalize(_ host: String) -> String {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed
    }

    private func encodeQuery(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? value
    }

    private func stringValue(_ raw: Any?) -> String? {
        if let s = raw as? String { return s }
        if let n = raw as? NSNumber { return n.stringValue }
        return nil
    }

    private func intValue(_ raw: Any?) -> Int? {
        if let i = raw as? Int { return i }
        if let n = raw as? NSNumber { return n.intValue }
        if let s = raw as? String { return Int(s) }
        return nil
    }
}
