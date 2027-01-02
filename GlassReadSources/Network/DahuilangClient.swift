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

    public struct HostBenchmarkResult: Sendable {
        public let host: String
        public let healthy: Bool
        public let latencyMs: Int

        public init(host: String, healthy: Bool, latencyMs: Int) {
            self.host = host
            self.healthy = healthy
            self.latencyMs = latencyMs
        }
    }

    public func benchmarkHosts(_ hosts: [String] = DahuilangHosts.defaults) async -> [HostBenchmarkResult] {
        var uniqueHosts: [String] = []
        for h in hosts {
            let norm = normalize(h)
            if !norm.isEmpty && !uniqueHosts.contains(norm) {
                uniqueHosts.append(norm)
            }
        }
        return await withTaskGroup(of: HostBenchmarkResult.self, returning: [HostBenchmarkResult].self) { group in
            for host in uniqueHosts {
                group.addTask {
                    let res = await self.healthCheck(host: host)
                    return HostBenchmarkResult(host: host, healthy: res.healthy, latencyMs: res.latencyMs)
                }
            }
            var results: [HostBenchmarkResult] = []
            for await item in group {
                results.append(item)
            }
            return results.sorted { lhs, rhs in
                if lhs.healthy != rhs.healthy { return lhs.healthy }
                return lhs.latencyMs < rhs.latencyMs
            }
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
        let qTitle = Self.encodeQueryValue(keyword)
        let qTab = Self.encodeQueryValue(tab)
        let qSource = Self.encodeQueryValue(source)
        let path = "/search?title=\(qTitle)&tab=\(qTab)&source=\(qSource)&page=\(page)&disabled_sources=0"
        let cookie = makeQtCookie(token: token, deviceId: deviceId)
        let (dict, usedHost) = try await requestWithFailover(
            primaryHost: host,
            path: path,
            method: "GET",
            jsonBody: nil,
            cookie: cookie
        )
        let list = Self.parseBookArray(dict["data"] ?? dict["list"] ?? dict["books"], defaultSource: source == "全部" ? "番茄" : source, defaultTab: tab)
        if list.isEmpty,
           let code = intValue(dict["code"]),
           code != 0 && code != 200,
           let msg = stringValue(dict["msg"]),
           !msg.isEmpty {
            throw DahuilangError.serverMessage(msg)
        }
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
        var currentSection = ""
        if let arr = dict["data"] as? [[String: Any]] {
            for item in arr {
                let rawTitle = (stringValue(item["title"]) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                var url = (stringValue(item["url"]) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !rawTitle.isEmpty, !excluded.contains(rawTitle) else { continue }
                if url.isEmpty {
                    let cleanedSection = Self.cleanDiscoverSectionTitle(rawTitle)
                    if !cleanedSection.isEmpty {
                        currentSection = cleanedSection
                    }
                    continue
                }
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
                results.append(DiscoverCategory(title: rawTitle, url: url, section: currentSection))
            }
        }
        return (results, usedHost)
    }

    public nonisolated static func cleanDiscoverSectionTitle(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty
            || trimmed == "--"
            || trimmed.hasPrefix("点击登录")
            || trimmed.hasPrefix("切换后")
            || trimmed.hasPrefix("当前为") {
            return ""
        }
        let decorative = CharacterSet(charactersIn: "°・*.☆★◆◇•-—_ ")
        return trimmed.trimmingCharacters(in: decorative)
    }

    public nonisolated static func resolvedDiscoverPath(categoryUrl: String, page: Int) -> String {
        let replaced = categoryUrl
            .replacingOccurrences(of: "{{page}}", with: "\(page)")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let rawPathAndQuery: String
        if let range = replaced.range(of: "://") {
            let afterScheme = replaced[range.upperBound...]
            if let slashIdx = afterScheme.firstIndex(of: "/") {
                rawPathAndQuery = String(afterScheme[slashIdx...])
            } else {
                rawPathAndQuery = "/"
            }
        } else if replaced.hasPrefix("/") {
            rawPathAndQuery = replaced
        } else {
            rawPathAndQuery = "/\(replaced)"
        }

        // Safely percent-encode non-ASCII query values (e.g. source=七猫 / categoryid=今日必读)
        guard let qIndex = rawPathAndQuery.firstIndex(of: "?") else {
            return rawPathAndQuery.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? rawPathAndQuery
        }
        let pathPart = String(rawPathAndQuery[..<qIndex])
        let queryPart = String(rawPathAndQuery[rawPathAndQuery.index(after: qIndex)...])
        let encodedPath = pathPart.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? pathPart
        let encodedPairs = queryPart.split(separator: "&", omittingEmptySubsequences: false).map { pair -> String in
            let pairStr = String(pair)
            guard let eqIdx = pairStr.firstIndex(of: "=") else {
                return encodeQueryValue(pairStr)
            }
            let key = String(pairStr[..<eqIdx])
            let val = String(pairStr[pairStr.index(after: eqIdx)...])
            // Avoid double-encoding already percent-encoded values while ensuring raw CJK is encoded.
            let decodedVal = val.removingPercentEncoding ?? val
            return "\(key)=\(encodeQueryValue(decodedVal))"
        }
        return "\(encodedPath)?\(encodedPairs.joined(separator: "&"))"
    }

    public nonisolated static func isTransientUpstreamErrorMessage(_ raw: String) -> Bool {
        let lower = raw.lowercased()
        return lower.contains("eof")
            || lower.contains("timeout")
            || lower.contains("timed out")
            || lower.contains("deadline exceeded")
            || lower.contains("connection reset")
            || lower.contains("broken pipe")
            || lower.contains("connection refused")
            || lower.contains("no such host")
    }

    public nonisolated static func friendlyUpstreamErrorMessage(raw: String, source: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return "\(source)书城上游接口暂不可用，请稍后重试或切换其他可用书城。"
        }
        let lower = trimmed.lowercased()
        if lower.contains("eof") || lower.contains("connection reset") || lower.contains("broken pipe") {
            return "\(source)书城上游接口连接中断（上游服务 EOF），当前暂不可拉取分类，可一键切换其他可用书城或使用全源搜索。"
        }
        if lower.contains("timeout") || lower.contains("timed out") || lower.contains("deadline exceeded") {
            return "\(source)书城上游响应超时，请稍后重试或切换其他可用书城。"
        }
        if lower.contains("no such host") || lower.contains("connection refused") {
            return "\(source)书城上游服务暂时不可达，可切换其他可用书城继续浏览。"
        }
        return trimmed
    }

    public func fetchDiscoverBooks(
        categoryUrl: String,
        page: Int,
        source: String = "番茄",
        tab: String = "小说",
        host: String
    ) async throws -> [BookItem] {
        let path = Self.resolvedDiscoverPath(categoryUrl: categoryUrl, page: page)
        let primary = normalize(host)
        var candidates = [primary]
        for h in DahuilangHosts.defaults where normalize(h) != primary {
            candidates.append(normalize(h))
        }

        var lastError: Error?
        var sawEmptySuccess = false
        for (attemptIdx, candidate) in candidates.prefix(3).enumerated() {
            do {
                let dict = try await requestJSON(
                    urlString: "\(candidate)\(path)",
                    method: "GET",
                    jsonBody: nil,
                    cookie: nil
                )
                let books = Self.parseBookArray(
                    dict["data"] ?? dict["list"] ?? dict["books"],
                    defaultSource: source,
                    defaultTab: tab
                )
                if !books.isEmpty {
                    return books
                }
                if let code = intValue(dict["code"]),
                   code != 0 && code != 200,
                   let msg = stringValue(dict["msg"]),
                   !msg.isEmpty {
                    let friendly = Self.friendlyUpstreamErrorMessage(raw: msg, source: source)
                    lastError = DahuilangError.serverMessage(friendly)
                    if Self.isTransientUpstreamErrorMessage(msg), attemptIdx < 2 {
                        continue
                    }
                    throw DahuilangError.serverMessage(friendly)
                }
                sawEmptySuccess = true
                // Probe one backup node when the first node returns an empty discover list.
                if attemptIdx == 0 {
                    continue
                }
                return []
            } catch {
                if error is CancellationError || (error as? URLError)?.code == .cancelled {
                    throw error
                }
                lastError = error
                if attemptIdx >= 2 {
                    break
                }
            }
        }
        if sawEmptySuccess {
            return []
        }
        if let lastError {
            throw lastError
        }
        return []
    }

    public func fetchBookDetail(
        bookId: String,
        source: String,
        tab: String = "小说",
        host: String,
        token: String,
        deviceId: String
    ) async throws -> (book: BookItem, usedHost: String) {
        let effectiveBookId = source.contains("番茄")
            ? FanqieSyncService.encodeDahuilangFanqieBookId(bookId)
            : bookId
        let variable = encodeQuery("{\"custom\":\"\"}")
        let path = "/detail?book_id=\(encodeQuery(effectiveBookId))&source=\(encodeQuery(source))&tab=\(encodeQuery(tab))&variable=\(variable)"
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
        let effectiveBookId = source.contains("番茄")
            ? FanqieSyncService.encodeDahuilangFanqieBookId(bookId)
            : bookId
        let variable = encodeQuery("{\"custom\":\"\"}")
        let path = "/catalog?book_id=\(encodeQuery(effectiveBookId))&source=\(encodeQuery(source))&tab=\(encodeQuery(tab))&variable=\(variable)"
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

    @discardableResult
    public func syncBookToDahuilangShelf(
        book: BookItem,
        chapterIndex: Int = 0,
        chapterItemId: String,
        chapterTitle: String,
        charOffset: Int = 0,
        totalChapters: Int = 0,
        host: String,
        token: String,
        deviceId: String
    ) async -> (succeeded: Bool, summary: String) {
        guard !token.isEmpty else {
            return (false, "未登录大灰狼账号")
        }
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
            "chapter_index": chapterIndex,
            "read_chapter_index": chapterIndex,
            "char_offset": charOffset,
            "total_chapters": totalChapters,
            "read_item_id": chapterItemId,
            "read_chapter_title": chapterTitle,
            "last_read_time": Int(Date().timeIntervalSince1970)
        ]
        do {
            let (check, activeHost) = (try? await requestWithFailover(
                primaryHost: base,
                path: "/check_book_in_book_shelf",
                method: "POST",
                jsonBody: body,
                cookie: cookie
            )) ?? ([:], base)
            if let data = check["data"] as? [String: Any],
               let existingId = data["id"] {
                body["id"] = existingId
                let (resp, _) = try await requestWithFailover(
                    primaryHost: activeHost,
                    path: "/update_book_shelf",
                    method: "POST",
                    jsonBody: body,
                    cookie: cookie
                )
                if Self.isDahuilangSuccessResponse(resp) {
                    return (true, "已同步至大灰狼云端")
                }
                return (false, stringValue(resp["msg"]) ?? "大灰狼云端更新返回异常")
            } else {
                let (resp, _) = try await requestWithFailover(
                    primaryHost: activeHost,
                    path: "/add_book_to_book_shelf",
                    method: "POST",
                    jsonBody: body,
                    cookie: cookie
                )
                if Self.isDahuilangSuccessResponse(resp) {
                    return (true, "已加入大灰狼云端书架")
                }
                return (false, stringValue(resp["msg"]) ?? "大灰狼云端写入返回异常")
            }
        } catch {
            return (false, "大灰狼云端同步失败：\(error.localizedDescription)")
        }
    }

    public nonisolated static func isDahuilangSuccessResponse(_ resp: [String: Any]) -> Bool {
        if let code = firstIntValue(resp, keys: ["code", "status"]) {
            if code == 0 || code == 200 {
                return true
            }
        }
        if let data = resp["data"], !(data is NSNull) {
            return true
        }
        if let msg = staticStringValue(resp["msg"]), msg.contains("成功") {
            return true
        }
        return false
    }

    public func fetchDahuilangShelf(
        host: String,
        token: String,
        deviceId: String
    ) async throws -> [SyncedBookRecord] {
        guard !token.isEmpty else { return [] }
        let base = normalize(host)
        let cookie = makeQtCookie(token: token, deviceId: deviceId)
        let candidateEndpoints: [(path: String, method: String)] = [
            ("/get_book_shelf", "GET"),
            ("/get_book_shelf", "POST"),
            ("/book_shelf_list", "GET"),
            ("/book_shelf_list", "POST"),
            ("/user_book_shelf", "GET")
        ]
        var lastError: Error = DahuilangError.serverMessage("未拉取到大灰狼云端书架")
        for endpoint in candidateEndpoints {
            do {
                let (dict, _) = try await requestWithFailover(
                    primaryHost: base,
                    path: endpoint.path,
                    method: endpoint.method,
                    jsonBody: endpoint.method == "POST" ? [:] : nil,
                    cookie: cookie
                )
                let code = intValue(dict["code"])
                let hasData = dict["data"] != nil
                let rawArray = Self.extractDictArray(dict["data"] ?? dict["list"] ?? dict["books"])
                if let sampleKeys = rawArray.first?.keys.sorted() {
                    ReadLog.debug(.sync, "大灰狼书架字段样本(\(rawArray.count)本)", detail: sampleKeys.joined(separator: ","))
                }
                let records = Self.parseSyncedBookArray(
                    dict["data"] ?? dict["list"] ?? dict["books"],
                    defaultSource: "番茄",
                    defaultTab: "小说",
                    origin: "dahuilang"
                )
                if !records.isEmpty || ((code == 0 || code == 200) && hasData) {
                    return records
                }
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    public func fetchRawDataWithFailover(
        primaryHost: String,
        path: String,
        method: String = "GET",
        jsonBodyData: Data? = nil,
        cookie: String? = nil
    ) async throws -> (data: Data, usedHost: String) {
        let primary = normalize(primaryHost)
        var candidates = [primary]
        for h in DahuilangHosts.defaults where normalize(h) != primary {
            candidates.append(normalize(h))
        }
        var lastError: Error = DahuilangError.networkFailure("所有线路均不可用")
        for candidate in candidates.prefix(4) {
            do {
                let data = try await fetchRawData(
                    urlString: "\(candidate)\(path)",
                    method: method,
                    jsonBodyData: jsonBodyData,
                    cookie: cookie
                )
                if !data.isEmpty {
                    return (data, candidate)
                }
            } catch {
                if error is CancellationError || (error as? URLError)?.code == .cancelled {
                    throw error
                }
                lastError = error
            }
        }
        throw lastError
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
                if candidate != primary {
                    ReadLog.info(.network, "线路自动故障转移成功 -> \(candidate)", detail: path)
                }
                return (dict, candidate)
            } catch {
                if error is CancellationError || (error as? URLError)?.code == .cancelled {
                    throw error
                }
                ReadLog.warn(.network, "线路请求失败：\(candidate) (\(error.localizedDescription))", detail: path)
                lastError = error
            }
        }
        ReadLog.error(.network, "全部候选线路请求失败：\(lastError.localizedDescription)", detail: path)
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
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status >= 400 {
            ReadLog.warn(.network, "HTTP \(status) \(method) \(url.path)", detail: urlString)
        }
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
        extractDictArray(raw).map { parseBook($0, defaultSource: defaultSource, defaultTab: defaultTab) }
    }

    public nonisolated static func parseSyncedBookArray(
        _ raw: Any?,
        defaultSource: String,
        defaultTab: String,
        origin: String
    ) -> [SyncedBookRecord] {
        extractDictArray(raw).map { dict in
            let book = parseBook(dict, defaultSource: defaultSource, defaultTab: defaultTab)
            let progress = parseCloudProgress(dict, book: book, origin: origin)
            return SyncedBookRecord(book: book, progress: progress)
        }
    }

    public nonisolated static func parseCloudProgress(
        _ dict: [String: Any],
        book: BookItem,
        origin: String
    ) -> CloudReadingProgress? {
        // 兼容嵌套进度对象（如 read_info / reading_progress / progress）
        var mergedDict = dict
        for nestedKey in ["read_info", "reading_progress", "progress", "book_progress"] {
            if let nested = dict[nestedKey] as? [String: Any] {
                for (k, v) in nested where mergedDict[k] == nil {
                    mergedDict[k] = v
                }
            }
        }

        // 注意：严禁使用 `last_chapter_item_id` / `last_chapter_title` / `last_chapter_index`！
        // 这些字段在番茄及大灰狼书架/历史接口中代表「全书最新连载章节」，而非用户当前阅读进度。
        var itemIdKeys = [
            "read_item_id",
            "last_read_item_id",
            "cur_item_id",
            "reading_item_id",
            "dur_chapter_id",
            "read_chapter_id",
            "current_item_id"
        ]
        if origin == "fanqie_official" {
            itemIdKeys.append(contentsOf: ["item_id", "chapter_id"])
        }
        let itemId = firstNonEmptyString(mergedDict, keys: itemIdKeys) ?? ""

        let titleKeys = [
            "read_chapter_title",
            "last_read_chapter_title",
            "cur_chapter_title",
            "reading_chapter_title",
            "dur_chapter_title",
            "read_title"
        ]
        var chapterTitle = firstNonEmptyString(mergedDict, keys: titleKeys) ?? ""

        let chapterIndex = firstIntValue(mergedDict, keys: [
            "read_chapter_index",
            "chapter_index",
            "dur_chapter_index",
            "cur_chapter_index",
            "read_index",
            "read_progress"
        ])

        let charOffset = firstIntValue(mergedDict, keys: [
            "char_offset",
            "dur_chapter_pos",
            "read_offset",
            "offset"
        ]) ?? 0

        let totalChapters = firstIntValue(mergedDict, keys: [
            "total_chapters",
            "chapter_count",
            "serial_count"
        ]) ?? 0

        let updatedAt = parseTimestamp(mergedDict, keys: [
            "last_read_time",
            "read_time",
            "read_timestamp",
            "modify_time",
            "update_time",
            "updated_at"
        ])

        // 兜底防误判：如果标题恰好等于书籍最新连载章节，且没有任何显式阅读 ID/索引佐证，则丢弃该标题。
        if !chapterTitle.isEmpty,
           !book.lastChapterTitle.isEmpty,
           chapterTitle == book.lastChapterTitle,
           itemId.isEmpty,
           chapterIndex == nil,
           charOffset == 0 {
            chapterTitle = ""
        }

        let progress = CloudReadingProgress(
            bookId: book.bookId,
            source: book.source,
            chapterIndex: chapterIndex,
            chapterItemId: itemId,
            chapterTitle: chapterTitle,
            charOffset: max(0, charOffset),
            totalChapters: max(0, totalChapters),
            updatedAt: updatedAt,
            origin: origin
        )
        return progress.hasMeaningfulProgress ? progress : nil
    }

    private nonisolated static func extractDictArray(_ raw: Any?) -> [[String: Any]] {
        if let arr = raw as? [[String: Any]] {
            return arr
        }
        if let dict = raw as? [String: Any] {
            for key in ["book_list", "list", "books", "data", "items", "records"] {
                if let arr = dict[key] as? [[String: Any]] {
                    return arr
                }
            }
        }
        return []
    }

    private nonisolated static func firstNonEmptyString(_ dict: [String: Any], keys: [String]) -> String? {
        for key in keys {
            if let val = staticStringValue(dict[key])?.trimmingCharacters(in: .whitespacesAndNewlines),
               !val.isEmpty,
               val != "0" {
                return val
            }
        }
        return nil
    }

    private nonisolated static func firstIntValue(_ dict: [String: Any], keys: [String]) -> Int? {
        for key in keys {
            if let i = dict[key] as? Int { return i }
            if let n = dict[key] as? NSNumber { return n.intValue }
            if let s = dict[key] as? String, let i = Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) {
                return i
            }
        }
        return nil
    }

    private nonisolated static func parseTimestamp(_ dict: [String: Any], keys: [String]) -> Date? {
        for key in keys {
            guard let raw = dict[key] else { continue }
            let numeric: Double?
            if let d = raw as? Double {
                numeric = d
            } else if let i = raw as? Int {
                numeric = Double(i)
            } else if let n = raw as? NSNumber {
                numeric = n.doubleValue
            } else if let s = raw as? String, let d = Double(s.trimmingCharacters(in: .whitespacesAndNewlines)) {
                numeric = d
            } else {
                numeric = nil
            }
            if let ts = numeric, ts > 1_000_000_000 {
                let seconds = ts > 10_000_000_000 ? ts / 1000.0 : ts
                return Date(timeIntervalSince1970: seconds)
            }
        }
        return nil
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
        Self.encodeQueryValue(value)
    }

    public nonisolated static func encodeQueryValue(_ value: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=+?#/")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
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
