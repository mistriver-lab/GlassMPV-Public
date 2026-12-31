import Foundation

public struct FanqieUserProfile: Sendable {
    public let name: String
    public let isValid: Bool
}

public struct FanqieWriteBackResult: Sendable {
    public let succeeded: Bool
    public let statusSummary: String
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
        return DahuilangClient.parseSyncedBookArray(dict["data"], defaultSource: "番茄", defaultTab: "小说", origin: "fanqie_history")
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
        guard !cookieHeader.isEmpty, !bookId.isEmpty, !itemId.isEmpty else {
            return FanqieWriteBackResult(succeeded: false, statusSummary: "未登录番茄或缺少章节 ID")
        }
        var components = URLComponents(string: "https://fanqienovel.com/api/reader/book/update_progress")
        let safeIndex = max(0, chapterIndex)
        let nowSec = Int(Date().timeIntervalSince1970)
        components?.queryItems = [
            URLQueryItem(name: "book_id", value: bookId),
            URLQueryItem(name: "item_id", value: itemId),
            URLQueryItem(name: "read_progress", value: String(safeIndex)),
            URLQueryItem(name: "index", value: String(safeIndex)),
            URLQueryItem(name: "read_timestamp", value: String(nowSec)),
            URLQueryItem(name: "genre_type", value: "1")
        ]
        guard let url = components?.url else {
            return FanqieWriteBackResult(succeeded: false, statusSummary: "无效的番茄进度回写地址")
        }
        let bodyPayload: [String: Any] = [
            "book_id": bookId,
            "item_id": itemId,
            "read_progress": safeIndex,
            "index": safeIndex,
            "read_timestamp": nowSec,
            "genre_type": 1
        ]
        let bodyData = (try? JSONSerialization.data(withJSONObject: bodyPayload)) ?? Data("{}".utf8)

        var lastResult = FanqieWriteBackResult(succeeded: false, statusSummary: "番茄进度回传失败")
        for attempt in 0..<2 {
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            for (key, value) in Self.buildWebWriteHeaders(cookie: cookieHeader, referer: "https://fanqienovel.com/reader/\(itemId)") {
                req.setValue(value, forHTTPHeaderField: key)
            }
            req.httpBody = bodyData
            do {
                let (data, response) = try await session.data(for: req)
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                let rawText = String(data: data, encoding: .utf8) ?? ""
                let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
                if Self.isFanqieSuccessResponse(httpStatus: code, json: json) {
                    ReadLog.info(.sync, "番茄阅读进度回传成功 book=\(bookId) ch=\(safeIndex + 1)", detail: String(rawText.prefix(180)))
                    return FanqieWriteBackResult(succeeded: true, statusSummary: "番茄进度已回传")
                }
                let message = (json["message"] as? String) ?? (json["msg"] as? String) ?? ""
                if code == 401 || code == 403 || message.contains("登录") || message.contains("login") {
                    let summary = "番茄登录态已过期，请到「我的」重登"
                    ReadLog.warn(.sync, summary, detail: "book=\(bookId) HTTP=\(code)")
                    return FanqieWriteBackResult(succeeded: false, statusSummary: summary)
                }
                let summary = message.isEmpty ? "番茄进度回传未通过 (HTTP \(code))" : "番茄进度回传失败：\(message)"
                ReadLog.warn(.sync, summary, detail: "attempt=\(attempt + 1) book=\(bookId) item=\(itemId) raw=\(String(rawText.prefix(200)))")
                lastResult = FanqieWriteBackResult(succeeded: false, statusSummary: summary)
            } catch {
                let summary = "番茄进度回传网络异常：\(error.localizedDescription)"
                ReadLog.warn(.sync, summary, detail: "attempt=\(attempt + 1) book=\(bookId)")
                lastResult = FanqieWriteBackResult(succeeded: false, statusSummary: summary)
            }
            if attempt == 0 {
                try? await Task.sleep(for: .milliseconds(600))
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
        guard !cookieHeader.isEmpty, !bookId.isEmpty else {
            return FanqieWriteBackResult(succeeded: false, statusSummary: "未登录番茄或缺少书籍 ID")
        }
        guard let url = URL(string: "https://fanqienovel.com/reading/bookapi/bookshelf/add/v:version/?aid=1967&iid=0&version_code=57700&update_version_code=57700") else {
            return FanqieWriteBackResult(succeeded: false, statusSummary: "无效的番茄加书架地址")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        for (key, value) in Self.buildWebWriteHeaders(cookie: cookieHeader, referer: "https://fanqienovel.com/page/\(bookId)") {
            req.setValue(value, forHTTPHeaderField: key)
        }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let payload: [String: Any] = [
            "identify_data": [
                [
                    "book_id": bookId,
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
                ReadLog.info(.sync, "番茄加入书架成功 book=\(bookId)", detail: String(rawText.prefix(180)))
                return FanqieWriteBackResult(succeeded: true, statusSummary: "已同步加入番茄书架")
            }
            let message = ((try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["message"] as? String) ?? ""
            let summary = message.isEmpty ? "番茄加入书架未通过 (HTTP \(code))" : "番茄加入书架失败：\(message)"
            ReadLog.warn(.sync, summary, detail: "book=\(bookId) raw=\(String(rawText.prefix(200)))")
            return FanqieWriteBackResult(succeeded: false, statusSummary: summary)
        } catch {
            let summary = "番茄加入书架网络异常：\(error.localizedDescription)"
            ReadLog.warn(.sync, summary, detail: "book=\(bookId)")
            return FanqieWriteBackResult(succeeded: false, statusSummary: summary)
        }
    }

    /// 同步将书籍移出番茄官方书架 (`/reading/bookapi/bookshelf/delete/v:version/`)。
    public func removeFromBookshelf(
        bookId: String,
        sessionId: String,
        fullCookie: String = ""
    ) async -> FanqieWriteBackResult {
        let cookieHeader = Self.resolvedCookieHeader(sessionId: sessionId, fullCookie: fullCookie)
        guard !cookieHeader.isEmpty, !bookId.isEmpty else {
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
        let payload: [String: Any] = [
            "identify_data": [
                [
                    "book_id": bookId,
                    "book_type": 0,
                    "remove_type": 1,
                    "modify_time": nowMs
                ]
            ]
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        do {
            let (data, response) = try await session.data(for: req)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            let rawText = String(data: data, encoding: .utf8) ?? ""
            if code == 200,
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               (json["code"] as? Int) == 0 {
                ReadLog.info(.sync, "番茄移出书架成功 book=\(bookId)", detail: String(rawText.prefix(180)))
                return FanqieWriteBackResult(succeeded: true, statusSummary: "已同步移出番茄书架")
            }
            let message = ((try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["message"] as? String) ?? ""
            let summary = message.isEmpty ? "番茄移出书架未通过 (HTTP \(code))" : "番茄移出书架失败：\(message)"
            ReadLog.warn(.sync, summary, detail: "book=\(bookId) raw=\(String(rawText.prefix(200)))")
            return FanqieWriteBackResult(succeeded: false, statusSummary: summary)
        } catch {
            let summary = "番茄移出书架网络异常：\(error.localizedDescription)"
            ReadLog.warn(.sync, summary, detail: "book=\(bookId)")
            return FanqieWriteBackResult(succeeded: false, statusSummary: summary)
        }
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

    public nonisolated static func fanqieDeepLinkURLs(bookId: String, itemId: String? = nil) -> [URL] {
        var urls: [URL] = []
        if let itemId, !itemId.isEmpty,
           let appReader = URL(string: "dragon1967://reader?book_id=\(bookId)&item_id=\(itemId)") {
            urls.append(appReader)
        }
        if let appBook = URL(string: "dragon1967://book?book_id=\(bookId)") {
            urls.append(appBook)
        }
        if let itemId, !itemId.isEmpty,
           let webReader = URL(string: "https://fanqienovel.com/reader/\(itemId)") {
            urls.append(webReader)
        }
        if let webBook = URL(string: "https://fanqienovel.com/page/\(bookId)") {
            urls.append(webBook)
        }
        return urls
    }
}
