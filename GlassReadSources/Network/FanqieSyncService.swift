import Foundation

public struct FanqieUserProfile: Sendable {
    public let name: String
    public let isValid: Bool
}

public struct FanqieWriteBackResult: Sendable {
    public let succeeded: Bool
    public let statusSummary: String
}

public struct FanqieOfficialShelfResult: Sendable {
    public let progressMap: [String: CloudReadingProgress]
    public let books: [SyncedBookRecord]
    public let diagnosticHint: String
    public let isAuthExpired: Bool

    public init(
        progressMap: [String: CloudReadingProgress] = [:],
        books: [SyncedBookRecord] = [],
        diagnosticHint: String = "",
        isAuthExpired: Bool = false
    ) {
        self.progressMap = progressMap
        self.books = books
        self.diagnosticHint = diagnosticHint
        self.isAuthExpired = isAuthExpired
    }
}

public actor FanqieSyncService {
    public static let shared = FanqieSyncService()

    private let client: DahuilangClient
    private let session: URLSession

    public init(client: DahuilangClient = .shared) {
        self.client = client
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 12
        self.session = URLSession(configuration: cfg)
    }

    public func verifySession(sessionId: String, host: String) async -> FanqieUserProfile {
        let cleaned = Self.sanitizeSessionId(sessionId)
        guard !cleaned.isEmpty else {
            return FanqieUserProfile(name: "", isValid: false)
        }
        // 1. Direct Fanqie official user info API
        if let url = URL(string: "https://fanqienovel.com/api/user/info/v2") {
            var req = URLRequest(url: url)
            req.setValue("sessionid=\(cleaned)", forHTTPHeaderField: "Cookie")
            req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
            if let (data, _) = try? await session.data(for: req),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let dataObj = json["data"] as? [String: Any],
               let name = dataObj["name"] as? String,
               !name.isEmpty {
                return FanqieUserProfile(name: name, isValid: true)
            }
        }
        // 2. Fallback via Dahuilang /fquser
        let normalized = host.hasSuffix("/") ? String(host.dropLast()) : host
        if let rawData = try? await client.fetchRawData(urlString: "\(normalized)/fquser?ssionid=\(cleaned)"),
           let dict = try? JSONSerialization.jsonObject(with: rawData) as? [String: Any],
           let dataObj = dict["data"] as? [String: Any],
           let name = dataObj["name"] as? String,
           !name.isEmpty,
           !name.contains("未知用户") {
            return FanqieUserProfile(name: name, isValid: true)
        }
        return FanqieUserProfile(name: "", isValid: false)
    }

    public func fetchBookshelf(sessionId: String, page: Int = 1, host: String) async throws -> [BookItem] {
        try await fetchBookshelfWithProgress(sessionId: sessionId, page: page, host: host).map(\.book)
    }

    public func fetchBookshelfWithProgress(sessionId: String, page: Int = 1, host: String) async throws -> [SyncedBookRecord] {
        let cleaned = Self.sanitizeSessionId(sessionId)
        ReadLog.debug(.sync, "拉取番茄书架 page=\(page)", detail: host)
        let (rawData, usedHost) = try await client.fetchRawDataWithFailover(
            primaryHost: host,
            path: "/bookshelf?page=\(page)&ssionid=\(cleaned)"
        )
        guard let dict = try JSONSerialization.jsonObject(with: rawData) as? [String: Any] else {
            ReadLog.error(.sync, "番茄书架响应非有效 JSON", detail: "\(rawData.count) bytes @ \(usedHost)")
            throw DahuilangError.invalidJSON
        }
        let records = DahuilangClient.parseSyncedBookArray(dict["data"], defaultSource: "番茄", defaultTab: "小说", origin: "fanqie_shelf")
        if let firstObj = (dict["data"] as? [[String: Any]])?.first
            ?? ((dict["data"] as? [String: Any])?["book_list"] as? [[String: Any]])?.first
            ?? ((dict["data"] as? [String: Any])?["list"] as? [[String: Any]])?.first {
            ReadLog.debug(.sync, "番茄书架字段样本", detail: firstObj.keys.sorted().joined(separator: ","))
        }
        ReadLog.info(.sync, "番茄书架拉取完成：\(records.count) 本", detail: usedHost)
        return records
    }

    public func fetchGroups(sessionId: String, host: String) async throws -> [BookshelfGroup] {
        let cleaned = Self.sanitizeSessionId(sessionId)
        let (rawData, _) = try await client.fetchRawDataWithFailover(
            primaryHost: host,
            path: "/group_name?ssionid=\(cleaned)"
        )
        guard let dict = try JSONSerialization.jsonObject(with: rawData) as? [String: Any] else {
            throw DahuilangError.invalidJSON
        }
        var groups: [BookshelfGroup] = []
        if let arr = dict["data"] as? [[String: Any]] {
            for entry in arr {
                for (key, value) in entry {
                    if let ids = value as? [String], !ids.isEmpty {
                        groups.append(BookshelfGroup(name: key, bookIds: ids))
                    } else if let nums = value as? [NSNumber], !nums.isEmpty {
                        groups.append(BookshelfGroup(name: key, bookIds: nums.map { $0.stringValue }))
                    }
                }
            }
        }
        return groups
    }

    public func fetchHistory(sessionId: String, page: Int = 1, host: String) async throws -> [BookItem] {
        try await fetchHistoryWithProgress(sessionId: sessionId, page: page, host: host).map(\.book)
    }

    public func fetchHistoryWithProgress(sessionId: String, page: Int = 1, host: String) async throws -> [SyncedBookRecord] {
        let cleaned = Self.sanitizeSessionId(sessionId)
        let (rawData, _) = try await client.fetchRawDataWithFailover(
            primaryHost: host,
            path: "/fqhistory?page=\(page)&ssionid=\(cleaned)"
        )
        guard let dict = try JSONSerialization.jsonObject(with: rawData) as? [String: Any] else {
            throw DahuilangError.invalidJSON
        }
        if let firstObj = (dict["data"] as? [[String: Any]])?.first
            ?? ((dict["data"] as? [String: Any])?["book_list"] as? [[String: Any]])?.first
            ?? ((dict["data"] as? [String: Any])?["list"] as? [[String: Any]])?.first {
            ReadLog.debug(.sync, "番茄历史字段样本", detail: firstObj.keys.sorted().joined(separator: ","))
        }
        return DahuilangClient.parseSyncedBookArray(dict["data"], defaultSource: "番茄", defaultTab: "小说", origin: "fanqie_history")
    }

    public func fetchAllBookshelfPages(
        sessionId: String,
        host: String,
        maxPages: Int = 10
    ) async throws -> [SyncedBookRecord] {
        var all: [SyncedBookRecord] = []
        var seenNumericIds: Set<String> = []
        let limit = max(1, maxPages)
        for page in 1...limit {
            let pageRecords: [SyncedBookRecord]
            do {
                pageRecords = try await fetchBookshelfWithProgress(sessionId: sessionId, page: page, host: host)
            } catch {
                if page == 1 { throw error }
                break
            }
            if pageRecords.isEmpty { break }
            var addedThisPage = 0
            for rec in pageRecords {
                let normId = Self.resolveFanqieNumericId(rec.book.bookId)
                let key = normId.isEmpty ? rec.book.bookId : normId
                if seenNumericIds.insert(key).inserted {
                    all.append(rec)
                    addedThisPage += 1
                }
            }
            if addedThisPage == 0 || pageRecords.count < 10 {
                break
            }
        }
        return all
    }

    public func fetchAllHistoryPages(
        sessionId: String,
        host: String,
        maxPages: Int = 5
    ) async throws -> [SyncedBookRecord] {
        var all: [SyncedBookRecord] = []
        var seenNumericIds: Set<String> = []
        let limit = max(1, maxPages)
        for page in 1...limit {
            let pageRecords: [SyncedBookRecord]
            do {
                pageRecords = try await fetchHistoryWithProgress(sessionId: sessionId, page: page, host: host)
            } catch {
                if page == 1 { throw error }
                break
            }
            if pageRecords.isEmpty { break }
            var addedThisPage = 0
            for rec in pageRecords {
                let normId = Self.resolveFanqieNumericId(rec.book.bookId)
                let key = normId.isEmpty ? rec.book.bookId : normId
                if seenNumericIds.insert(key).inserted {
                    all.append(rec)
                    addedThisPage += 1
                }
            }
            if addedThisPage == 0 || pageRecords.count < 10 {
                break
            }
        }
        return all
    }

    /// 直连番茄官方书架信息接口 (`/reading/bookapi/bookshelf/info/v:version/`) 及多端点回退，
    /// 拉取每本书真实的阅读章节 `item_id`、阅读进度与时间戳，按纯数字 `book_id` 返回映射表。
    public func fetchOfficialBookshelfProgress(
        sessionId: String,
        fullCookie: String = ""
    ) async -> [String: CloudReadingProgress] {
        let res = await fetchOfficialBookshelfWithDiagnostics(sessionId: sessionId, fullCookie: fullCookie)
        return res.progressMap
    }

    /// 带完整诊断信息与兜底书目列表的番茄官方书架拉取（支持多端点回退，不再静默失败）。
    public func fetchOfficialBookshelfWithDiagnostics(
        sessionId: String,
        fullCookie: String = ""
    ) async -> FanqieOfficialShelfResult {
        let cookieHeader = Self.resolvedCookieHeader(sessionId: sessionId, fullCookie: fullCookie)
        guard !cookieHeader.isEmpty else {
            return FanqieOfficialShelfResult(diagnosticHint: "未配置番茄登录态")
        }

        let endpoints: [String] = [
            "https://fanqienovel.com/reading/bookapi/bookshelf/info/v:version/?aid=1967&iid=0&version_code=57700&update_version_code=57700",
            "https://fanqienovel.com/api/bookshelf/book_shelf_info/v1/",
            "https://fanqienovel.com/api/user/bookshelf/v1/"
        ]

        var lastDiagnostic = ""
        var sawAuthExpired = false

        for endpoint in endpoints {
            guard let url = URL(string: endpoint) else { continue }
            var req = URLRequest(url: url)
            req.httpMethod = "GET"
            for (key, value) in Self.buildWebWriteHeaders(cookie: cookieHeader, referer: "https://fanqienovel.com/bookshelf?enter_from=menu") {
                req.setValue(value, forHTTPHeaderField: key)
            }
            do {
                let (data, response) = try await session.data(for: req)
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                if code == 401 || code == 403 {
                    sawAuthExpired = true
                    lastDiagnostic = "番茄官网拒绝访问 (HTTP \(code))，请到「我的」网页重登"
                    ReadLog.warn(.sync, lastDiagnostic, detail: endpoint)
                    continue
                }
                guard code == 200 else {
                    lastDiagnostic = "番茄官方接口 HTTP \(code)"
                    ReadLog.debug(.sync, lastDiagnostic, detail: endpoint)
                    continue
                }
                if let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    let apiCode = (root["code"] as? Int) ?? (root["code"] as? NSNumber)?.intValue
                    let apiMsg = (root["message"] as? String) ?? (root["msg"] as? String) ?? ""
                    if let apiCode, apiCode != 0 {
                        if apiMsg.contains("登录") || apiMsg.lowercased().contains("login") || apiCode == 10002 {
                            sawAuthExpired = true
                            lastDiagnostic = "番茄登录态已失效：\(apiMsg.isEmpty ? "code=\(apiCode)" : apiMsg)"
                        } else {
                            lastDiagnostic = "番茄官方返回异常：\(apiMsg.isEmpty ? "code=\(apiCode)" : apiMsg)"
                        }
                        ReadLog.warn(.sync, lastDiagnostic, detail: endpoint)
                        continue
                    }
                }
                let parsedProgress = Self.parseOfficialBookshelfProgress(data: data)
                let parsedBooks = Self.parseOfficialBookshelfRecords(data: data)
                if !parsedProgress.isEmpty || !parsedBooks.isEmpty {
                    ReadLog.info(.sync, "番茄官方书架拉取成功：进度 \(parsedProgress.count) 本 / 书目 \(parsedBooks.count) 本", detail: endpoint)
                    return FanqieOfficialShelfResult(
                        progressMap: parsedProgress,
                        books: parsedBooks,
                        diagnosticHint: "官方进度 \(parsedProgress.count) 本",
                        isAuthExpired: false
                    )
                }
            } catch {
                if Self.isCancellationError(error) {
                    return FanqieOfficialShelfResult(diagnosticHint: "同步已取消")
                }
                lastDiagnostic = "番茄官方连接异常：\(error.localizedDescription)"
                ReadLog.debug(.sync, lastDiagnostic, detail: endpoint)
            }
        }
        return FanqieOfficialShelfResult(
            progressMap: [:],
            books: [],
            diagnosticHint: lastDiagnostic.isEmpty ? "番茄官方未返回进度（可尝试网页重登刷新 Cookie）" : lastDiagnostic,
            isAuthExpired: sawAuthExpired
        )
    }

    public nonisolated static func parseOfficialBookshelfRecords(data: Data) -> [SyncedBookRecord] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return []
        }
        let dataObj = (root["data"] as? [String: Any]) ?? root
        let list: [[String: Any]] =
            (dataObj["book_shelf_info"] as? [[String: Any]])
            ?? (dataObj["book_list"] as? [[String: Any]])
            ?? (dataObj["list"] as? [[String: Any]])
            ?? (dataObj["books"] as? [[String: Any]])
            ?? (root["book_shelf_info"] as? [[String: Any]])
            ?? []
        var records: [SyncedBookRecord] = []
        for item in list {
            let rawBookId: String
            if let s = item["book_id"] as? String {
                rawBookId = s
            } else if let n = item["book_id"] as? NSNumber {
                rawBookId = n.stringValue
            } else {
                continue
            }
            let numericBookId = resolveFanqieNumericId(rawBookId)
            guard !numericBookId.isEmpty else { continue }
            let name = (item["book_name"] as? String) ?? (item["title"] as? String) ?? ""
            guard !name.isEmpty else { continue }
            var normalizedDict = item
            normalizedDict["book_id"] = numericBookId
            normalizedDict["book_name"] = name
            let book = DahuilangClient.parseBook(normalizedDict, defaultSource: "番茄", defaultTab: "小说")
            let progress = DahuilangClient.parseCloudProgress(item, book: book, origin: "fanqie_official")
            records.append(SyncedBookRecord(book: book, progress: progress))
        }
        return records
    }

    public nonisolated static func parseOfficialBookshelfProgress(data: Data) -> [String: CloudReadingProgress] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        let dataObj = (root["data"] as? [String: Any]) ?? root
        let list: [[String: Any]] =
            (dataObj["book_shelf_info"] as? [[String: Any]])
            ?? (dataObj["list"] as? [[String: Any]])
            ?? (dataObj["books"] as? [[String: Any]])
            ?? (root["book_shelf_info"] as? [[String: Any]])
            ?? []
        if let firstKeys = list.first?.keys.sorted() {
            ReadLog.debug(.sync, "番茄官方书架字段样本(\(list.count)本)", detail: firstKeys.joined(separator: ","))
        }
        var result: [String: CloudReadingProgress] = [:]
        for item in list {
            let rawBookId: String
            if let s = item["book_id"] as? String {
                rawBookId = s
            } else if let n = item["book_id"] as? NSNumber {
                rawBookId = n.stringValue
            } else {
                continue
            }
            let numericBookId = resolveFanqieNumericId(rawBookId)
            guard !numericBookId.isEmpty else { continue }
            let placeholderBook = BookItem(bookId: numericBookId, name: "", author: "", source: "番茄")
            if let progress = DahuilangClient.parseCloudProgress(item, book: placeholderBook, origin: "fanqie_official") {
                result[numericBookId] = progress
            }
        }
        return result
    }

    public func fetchRecommendations(sessionId: String, page: Int = 1, host: String) async throws -> [BookItem] {
        let cleaned = Self.sanitizeSessionId(sessionId)
        let normalized = host.hasSuffix("/") ? String(host.dropLast()) : host
        let rawData = try await client.fetchRawData(urlString: "\(normalized)/fqrecommend?page=\(page)&ssionid=\(cleaned)")
        guard let dict = try JSONSerialization.jsonObject(with: rawData) as? [String: Any] else {
            throw DahuilangError.invalidJSON
        }
        return DahuilangClient.parseBookArray(dict["data"], defaultSource: "番茄", defaultTab: "小说")
    }

    /// 回传阅读进度到番茄官方 Web 端 (`/api/reader/book/update_progress`)；
    /// 携带 query + JSON body 双参数并自动进行 1 次退避重试，遇风控或登录过期时返回明确原因。
    public func attemptWriteBackProgress(
        bookId: String,
        itemId: String,
        chapterIndex: Int = 0,
        sessionId: String,
        fullCookie: String = ""
    ) async -> FanqieWriteBackResult {
        let cookieHeader = Self.resolvedCookieHeader(sessionId: sessionId, fullCookie: fullCookie)
        let resolvedBookId = Self.resolveFanqieNumericId(bookId)
        let resolvedItemId = Self.resolveFanqieNumericId(itemId)
        guard !cookieHeader.isEmpty, !resolvedBookId.isEmpty, !resolvedItemId.isEmpty else {
            return FanqieWriteBackResult(succeeded: false, statusSummary: "未登录番茄或缺少章节 ID")
        }
        var components = URLComponents(string: "https://fanqienovel.com/api/reader/book/update_progress")
        let safeIndex = max(0, chapterIndex)
        let nowSec = Int(Date().timeIntervalSince1970)
        components?.queryItems = [
            URLQueryItem(name: "book_id", value: resolvedBookId),
            URLQueryItem(name: "item_id", value: resolvedItemId),
            URLQueryItem(name: "read_progress", value: String(safeIndex)),
            URLQueryItem(name: "index", value: String(safeIndex)),
            URLQueryItem(name: "read_timestamp", value: String(nowSec)),
            URLQueryItem(name: "genre_type", value: "1")
        ]
        guard let url = components?.url else {
            return FanqieWriteBackResult(succeeded: false, statusSummary: "无效的番茄进度回写地址")
        }
        let bodyPayload: [String: Any] = [
            "book_id": resolvedBookId,
            "item_id": resolvedItemId,
            "read_progress": safeIndex,
            "index": safeIndex,
            "read_timestamp": nowSec,
            "genre_type": 1
        ]
        let bodyData = (try? JSONSerialization.data(withJSONObject: bodyPayload)) ?? Data("{}".utf8)

        var lastResult = FanqieWriteBackResult(succeeded: false, statusSummary: "番茄进度回传失败")
        for attempt in 0..<2 {
            if Task.isCancelled {
                return FanqieWriteBackResult(succeeded: false, statusSummary: "番茄进度回传已取消")
            }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            for (key, value) in Self.buildWebWriteHeaders(cookie: cookieHeader, referer: "https://fanqienovel.com/reader/\(resolvedItemId)") {
                req.setValue(value, forHTTPHeaderField: key)
            }
            req.httpBody = bodyData
            do {
                let (data, response) = try await session.data(for: req)
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                let rawText = String(data: data, encoding: .utf8) ?? ""
                let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
                if Self.isFanqieSuccessResponse(httpStatus: code, json: json) {
                    ReadLog.info(.sync, "番茄阅读进度回传成功 book=\(resolvedBookId) ch=\(safeIndex + 1)", detail: String(rawText.prefix(180)))
                    return FanqieWriteBackResult(succeeded: true, statusSummary: "番茄进度已回传")
                }
                let message = (json["message"] as? String) ?? (json["msg"] as? String) ?? ""
                if code == 401 || code == 403 || message.contains("登录") || message.contains("login") {
                    let summary = "番茄登录态已过期，请到「我的」重登"
                    ReadLog.warn(.sync, summary, detail: "book=\(resolvedBookId) HTTP=\(code)")
                    return FanqieWriteBackResult(succeeded: false, statusSummary: summary)
                }
                let summary = message.isEmpty ? "番茄进度回传未通过 (HTTP \(code))" : "番茄进度回传失败：\(message)"
                ReadLog.warn(.sync, summary, detail: "attempt=\(attempt + 1) book=\(resolvedBookId) item=\(resolvedItemId) raw=\(String(rawText.prefix(200)))")
                lastResult = FanqieWriteBackResult(succeeded: false, statusSummary: summary)
            } catch {
                if Self.isCancellationError(error) {
                    ReadLog.debug(.sync, "番茄进度回传已取消（被新翻页覆盖）", detail: "book=\(resolvedBookId)")
                    return FanqieWriteBackResult(succeeded: false, statusSummary: "番茄进度回传已取消")
                }
                let summary = "番茄进度回传网络异常：\(error.localizedDescription)"
                ReadLog.warn(.sync, summary, detail: "attempt=\(attempt + 1) book=\(resolvedBookId)")
                lastResult = FanqieWriteBackResult(succeeded: false, statusSummary: summary)
            }
            if attempt == 0 {
                do {
                    try await Task.sleep(for: .milliseconds(600))
                } catch {
                    return FanqieWriteBackResult(succeeded: false, statusSummary: "番茄进度回传已取消")
                }
            }
        }
        return lastResult
    }

    public nonisolated static func isFanqieSuccessResponse(httpStatus: Int, json: [String: Any]) -> Bool {
        guard httpStatus == 200 else { return false }
        if let intCode = json["code"] as? Int {
            return intCode == 0
        }
        if let numCode = json["code"] as? NSNumber {
            return numCode.intValue == 0
        }
        if let strCode = json["code"] as? String {
            return strCode == "0"
        }
        return false
    }

    /// 同步将书籍加入番茄官方书架 (`/reading/bookapi/bookshelf/add/v:version/`)。
    public func addToBookshelf(
        bookId: String,
        sessionId: String,
        fullCookie: String = ""
    ) async -> FanqieWriteBackResult {
        let cookieHeader = Self.resolvedCookieHeader(sessionId: sessionId, fullCookie: fullCookie)
        let resolvedBookId = Self.resolveFanqieNumericId(bookId)
        guard !cookieHeader.isEmpty, !resolvedBookId.isEmpty else {
            return FanqieWriteBackResult(succeeded: false, statusSummary: "未登录番茄或缺少书籍 ID")
        }
        guard let url = URL(string: "https://fanqienovel.com/reading/bookapi/bookshelf/add/v:version/?aid=1967&iid=0&version_code=57700&update_version_code=57700") else {
            return FanqieWriteBackResult(succeeded: false, statusSummary: "无效的番茄加书架地址")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        for (key, value) in Self.buildWebWriteHeaders(cookie: cookieHeader, referer: "https://fanqienovel.com/page/\(resolvedBookId)") {
            req.setValue(value, forHTTPHeaderField: key)
        }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let payload: [String: Any] = [
            "identify_data": [
                [
                    "book_id": resolvedBookId,
                    "book_type": 0,
                    "asterisked": false,
                    "modify_time": nowMs
                ]
            ],
            "add_book_source": 0
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        do {
            let (data, response) = try await session.data(for: req)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            let rawText = String(data: data, encoding: .utf8) ?? ""
            if code == 200,
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               (json["code"] as? Int) == 0 {
                ReadLog.info(.sync, "番茄加入书架成功 book=\(resolvedBookId)", detail: String(rawText.prefix(180)))
                return FanqieWriteBackResult(succeeded: true, statusSummary: "已同步加入番茄书架")
            }
            let message = ((try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["message"] as? String) ?? ""
            let summary = message.isEmpty ? "番茄加入书架未通过 (HTTP \(code))" : "番茄加入书架失败：\(message)"
            ReadLog.warn(.sync, summary, detail: "book=\(resolvedBookId) raw=\(String(rawText.prefix(200)))")
            return FanqieWriteBackResult(succeeded: false, statusSummary: summary)
        } catch {
            if Self.isCancellationError(error) {
                return FanqieWriteBackResult(succeeded: false, statusSummary: "番茄加入书架已取消")
            }
            let summary = "番茄加入书架网络异常：\(error.localizedDescription)"
            ReadLog.warn(.sync, summary, detail: "book=\(resolvedBookId)")
            return FanqieWriteBackResult(succeeded: false, statusSummary: summary)
        }
    }

    /// 批量将书籍移出番茄官方书架 (`/reading/bookapi/bookshelf/delete/v:version/`)。
    public func removeBooksFromBookshelf(
        bookIds: [String],
        sessionId: String,
        fullCookie: String = ""
    ) async -> FanqieWriteBackResult {
        let cookieHeader = Self.resolvedCookieHeader(sessionId: sessionId, fullCookie: fullCookie)
        let resolvedIds = Array(Set(bookIds.map { Self.resolveFanqieNumericId($0) }.filter { !$0.isEmpty }))
        guard !cookieHeader.isEmpty, !resolvedIds.isEmpty else {
            return FanqieWriteBackResult(succeeded: false, statusSummary: "未登录番茄或缺少书籍 ID")
        }
        guard let url = URL(string: "https://fanqienovel.com/reading/bookapi/bookshelf/delete/v:version/?aid=1967&iid=0&version_code=57700&update_version_code=57700") else {
            return FanqieWriteBackResult(succeeded: false, statusSummary: "无效的番茄移出书架地址")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        for (key, value) in Self.buildWebWriteHeaders(cookie: cookieHeader, referer: "https://fanqienovel.com/bookshelf?enter_from=menu") {
            req.setValue(value, forHTTPHeaderField: key)
        }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let identifyData: [[String: Any]] = resolvedIds.map { bid in
            [
                "book_id": bid,
                "book_type": 0,
                "remove_type": 1,
                "modify_time": nowMs
            ]
        }
        let payload: [String: Any] = ["identify_data": identifyData]
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        do {
            let (data, response) = try await session.data(for: req)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            let rawText = String(data: data, encoding: .utf8) ?? ""
            let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
            if Self.isFanqieSuccessResponse(httpStatus: code, json: json) {
                ReadLog.info(.sync, "番茄批量移出书架成功：\(resolvedIds.count) 本", detail: String(rawText.prefix(180)))
                return FanqieWriteBackResult(succeeded: true, statusSummary: "已同步移出 \(resolvedIds.count) 本番茄书架书籍")
            }
            let message = (json["message"] as? String) ?? (json["msg"] as? String) ?? ""
            let summary = message.isEmpty ? "番茄批量移出未通过 (HTTP \(code))" : "番茄批量移出失败：\(message)"
            ReadLog.warn(.sync, summary, detail: "count=\(resolvedIds.count) raw=\(String(rawText.prefix(200)))")
            return FanqieWriteBackResult(succeeded: false, statusSummary: summary)
        } catch {
            if Self.isCancellationError(error) {
                return FanqieWriteBackResult(succeeded: false, statusSummary: "番茄批量移出已取消")
            }
            let summary = "番茄批量移出网络异常：\(error.localizedDescription)"
            ReadLog.warn(.sync, summary)
            return FanqieWriteBackResult(succeeded: false, statusSummary: summary)
        }
    }

    /// 同步将书籍移出番茄官方书架 (`/reading/bookapi/bookshelf/delete/v:version/`)。
    public func removeFromBookshelf(
        bookId: String,
        sessionId: String,
        fullCookie: String = ""
    ) async -> FanqieWriteBackResult {
        await removeBooksFromBookshelf(bookIds: [bookId], sessionId: sessionId, fullCookie: fullCookie)
    }

    public nonisolated static func normalizeCookieHeader(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if trimmed.contains("=") {
            return trimmed
        }
        return "sessionid=\(trimmed)"
    }

    public nonisolated static func resolvedCookieHeader(sessionId: String, fullCookie: String) -> String {
        let full = fullCookie.trimmingCharacters(in: .whitespacesAndNewlines)
        if !full.isEmpty {
            return normalizeCookieHeader(full)
        }
        let cleaned = sanitizeSessionId(sessionId)
        return cleaned.isEmpty ? "" : "sessionid=\(cleaned)"
    }

    public nonisolated static func extractCsrfToken(from cookie: String) -> String {
        for part in cookie.split(separator: ";") {
            let kv = part.split(separator: "=", maxSplits: 1)
            if kv.count == 2 {
                let name = kv[0].trimmingCharacters(in: .whitespacesAndNewlines)
                if name == "passport_csrf_token" {
                    return kv[1].trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        }
        return ""
    }

    public nonisolated static func buildWebWriteHeaders(
        cookie: String,
        referer: String = "https://fanqienovel.com/bookshelf?enter_from=menu"
    ) -> [String: String] {
        var headers: [String: String] = [
            "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36",
            "Accept": "application/json, text/plain, */*",
            "Accept-Language": "zh-CN,zh;q=0.9,en;q=0.8",
            "Referer": referer,
            "Origin": "https://fanqienovel.com",
            "Content-Type": "application/json",
            "Cookie": cookie
        ]
        let csrf = extractCsrfToken(from: cookie)
        if !csrf.isEmpty {
            headers["x-secsdk-csrf-token"] = csrf
        }
        return headers
    }

    public nonisolated static func sanitizeSessionId(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for key in ["sessionid=", "sessionid_ss="] {
            if let range = trimmed.range(of: key) {
                let after = String(trimmed[range.upperBound...])
                if let val = after.components(separatedBy: ";").first?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !val.isEmpty {
                    return val
                }
            }
        }
        return trimmed
    }

    /// 将大灰狼服务端返回的 URL-safe Base64 编码 book_id/item_id（如 `NzY1Njk5ODIzMzM4MTU1NTIyNQ`）
    /// 无损还原为番茄官方接口要求的纯数字 ID（如 `7656998233381555225`）；已是数字或非数字载荷则原样返回。
    public nonisolated static func resolveFanqieNumericId(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if trimmed.allSatisfy({ $0.isASCII && $0.isNumber }) {
            return trimmed
        }
        var b64 = trimmed
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = b64.count % 4
        if remainder != 0 {
            b64 += String(repeating: "=", count: 4 - remainder)
        }
        if let decoded = Data(base64Encoded: b64),
           let str = String(data: decoded, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
           str.count >= 6,
           str.allSatisfy({ $0.isASCII && $0.isNumber }) {
            return str
        }
        return trimmed
    }

    public nonisolated static func isCancellationError(_ error: Error) -> Bool {
        if Task.isCancelled || error is CancellationError {
            return true
        }
        if let urlErr = error as? URLError, urlErr.code == .cancelled {
            return true
        }
        let nsErr = error as NSError
        return nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled
    }

    public nonisolated static func fanqieDeepLinkURLs(bookId: String, itemId: String? = nil) -> [URL] {
        let resolvedBookId = resolveFanqieNumericId(bookId)
        let resolvedItemId = itemId.map { resolveFanqieNumericId($0) }
        var urls: [URL] = []
        if let resolvedItemId, !resolvedItemId.isEmpty,
           let appReader = URL(string: "dragon1967://reader?book_id=\(resolvedBookId)&item_id=\(resolvedItemId)") {
            urls.append(appReader)
        }
        if !resolvedBookId.isEmpty,
           let appBook = URL(string: "dragon1967://book?book_id=\(resolvedBookId)") {
            urls.append(appBook)
        }
        if let resolvedItemId, !resolvedItemId.isEmpty,
           let webReader = URL(string: "https://fanqienovel.com/reader/\(resolvedItemId)") {
            urls.append(webReader)
        }
        if !resolvedBookId.isEmpty,
           let webBook = URL(string: "https://fanqienovel.com/page/\(resolvedBookId)") {
            urls.append(webBook)
        }
        return urls
    }
}
