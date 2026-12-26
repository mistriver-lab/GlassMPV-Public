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
        let normalized = host.hasSuffix("/") ? String(host.dropLast()) : host
        ReadLog.debug(.sync, "拉取番茄书架 page=\(page)", detail: normalized)
        let rawData = try await client.fetchRawData(urlString: "\(normalized)/bookshelf?page=\(page)&ssionid=\(cleaned)")
        guard let dict = try JSONSerialization.jsonObject(with: rawData) as? [String: Any] else {
            ReadLog.error(.sync, "番茄书架响应非有效 JSON", detail: "\(rawData.count) bytes")
            throw DahuilangError.invalidJSON
        }
        let records = DahuilangClient.parseSyncedBookArray(dict["data"], defaultSource: "番茄", defaultTab: "小说", origin: "fanqie_shelf")
        ReadLog.info(.sync, "番茄书架拉取完成：\(records.count) 本")
        return records
    }

    public func fetchGroups(sessionId: String, host: String) async throws -> [BookshelfGroup] {
        let cleaned = Self.sanitizeSessionId(sessionId)
        let normalized = host.hasSuffix("/") ? String(host.dropLast()) : host
        let rawData = try await client.fetchRawData(urlString: "\(normalized)/group_name?ssionid=\(cleaned)")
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
        let normalized = host.hasSuffix("/") ? String(host.dropLast()) : host
        let rawData = try await client.fetchRawData(urlString: "\(normalized)/fqhistory?page=\(page)&ssionid=\(cleaned)")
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

    /// 实验性直连回写番茄网页端阅读进度；遇风控或接口拒绝时自动降级，绝不阻塞阅读。
    public func attemptWriteBackProgress(
        bookId: String,
        itemId: String,
        sessionId: String
    ) async -> FanqieWriteBackResult {
        let cleaned = Self.sanitizeSessionId(sessionId)
        guard !cleaned.isEmpty, !bookId.isEmpty, !itemId.isEmpty else {
            return FanqieWriteBackResult(succeeded: false, statusSummary: "未登录番茄或缺少章节 ID")
        }
        guard let url = URL(string: "https://fanqienovel.com/api/bookshelf/multidetail") else {
            return FanqieWriteBackResult(succeeded: false, statusSummary: "无效的番茄回写地址")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("sessionid=\(cleaned)", forHTTPHeaderField: "Cookie")
        req.setValue("https://fanqienovel.com/reader/\(itemId)", forHTTPHeaderField: "Referer")
        req.setValue("https://fanqienovel.com", forHTTPHeaderField: "Origin")
        let payload: [String: Any] = [
            "book_list": [
                [
                    "book_id": bookId,
                    "item_id": itemId
                ]
            ]
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        do {
            let (data, response) = try await session.data(for: req)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            if code == 200,
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               (json["code"] as? Int) == 0 {
                return FanqieWriteBackResult(succeeded: true, statusSummary: "番茄 Web 端已响应同步")
            }
            return FanqieWriteBackResult(
                succeeded: false,
                statusSummary: "番茄官方回写受风控/签名限制 (HTTP \(code))，已保存在本地与大灰狼云端，可一键跳回番茄"
            )
        } catch {
            return FanqieWriteBackResult(
                succeeded: false,
                statusSummary: "番茄回写网络异常：\(error.localizedDescription)"
            )
        }
    }

    public nonisolated static func sanitizeSessionId(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = trimmed.range(of: "sessionid=") {
            let after = String(trimmed[range.upperBound...])
            return after.components(separatedBy: ";").first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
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
