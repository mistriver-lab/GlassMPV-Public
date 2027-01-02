import Foundation

public struct FanqieUserProfile: Sendable {
    public let name: String
    public let isValid: Bool
}

public struct FanqieWriteBackResult: Sendable {
    public let succeeded: Bool
    public let statusSummary: String
}

public struct FanqieOfficialShelfMeta: Sendable {
    public let bookId: String
    public let addShelfTime: Date?
    public let lastOperateTime: Date?
    public let modifyTime: Date?
    public let isPinned: Bool
    public let groupId: String
    public let groupName: String
    public let bookType: Int
    public let orderIndex: Int

    public var effectiveActivityTime: Date? {
        [lastOperateTime, modifyTime, addShelfTime].compactMap { $0 }.max()
    }

    public init(
        bookId: String,
        addShelfTime: Date? = nil,
        lastOperateTime: Date? = nil,
        modifyTime: Date? = nil,
        isPinned: Bool = false,
        groupId: String = "",
        groupName: String = "",
        bookType: Int = 0,
        orderIndex: Int = 0
    ) {
        self.bookId = bookId
        self.addShelfTime = addShelfTime
        self.lastOperateTime = lastOperateTime
        self.modifyTime = modifyTime
        self.isPinned = isPinned
        self.groupId = groupId
        self.groupName = groupName
        self.bookType = bookType
        self.orderIndex = orderIndex
    }
}

public struct FanqieOfficialShelfResult: Sendable {
    public let progressMap: [String: CloudReadingProgress]
    public let books: [SyncedBookRecord]
    public let shelfMetaMap: [String: FanqieOfficialShelfMeta]
    public let orderedShelfBookIds: [String]
    public let officialGroups: [BookshelfGroup]
    public let diagnosticHint: String
    public let isAuthExpired: Bool

    public init(
        progressMap: [String: CloudReadingProgress] = [:],
        books: [SyncedBookRecord] = [],
        shelfMetaMap: [String: FanqieOfficialShelfMeta] = [:],
        orderedShelfBookIds: [String] = [],
        officialGroups: [BookshelfGroup] = [],
        diagnosticHint: String = "",
        isAuthExpired: Bool = false
    ) {
        self.progressMap = progressMap
        self.books = books
        self.shelfMetaMap = shelfMetaMap
        self.orderedShelfBookIds = orderedShelfBookIds
        self.officialGroups = officialGroups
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
        maxPages: Int = 35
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

    /// 番茄官方直连完整书架协议（与 fanqienovel.com/bookshelf 官网保持 100% 一致）：
    /// 1) GET `/reading/bookapi/bookshelf/info/v:version/` 获取全量书架 ID、真实 `last_operate_time`/`add_shelf_time`、置顶 `asterisked` 与分组；
    /// 2) 并发拉取 GET `/api/reader/book/progress`（全量云端阅读进度）与 GET `/reading/bookapi/read_history/list/v:version/`（补充最近阅读历史进度）；
    /// 3) 分批 POST `/api/bookshelf/multidetail`（失败回退 `/api/book/simple/info`）一次性补全全部书架书目、总章数 `serial_count` 与精确已读章序号 `real_chapter_order`/`order`。
    public func fetchOfficialBookshelfWithDiagnostics(
        sessionId: String,
        fullCookie: String = ""
    ) async -> FanqieOfficialShelfResult {
        let cookieHeader = Self.resolvedCookieHeader(sessionId: sessionId, fullCookie: fullCookie)
        guard !cookieHeader.isEmpty else {
            return FanqieOfficialShelfResult(diagnosticHint: "未配置番茄登录态")
        }

        let shelfEndpoint = "https://fanqienovel.com/reading/bookapi/bookshelf/info/v:version/?aid=1967&iid=0&version_code=57700&update_version_code=57700"
        let headers = Self.buildWebWriteHeaders(cookie: cookieHeader, referer: "https://fanqienovel.com/bookshelf?enter_from=menu")

        var shelfMetaList: [FanqieOfficialShelfMeta] = []
        var shelfGroups: [BookshelfGroup] = []
        var mergedProgress: [String: CloudReadingProgress] = [:]
        var inlineShelfBooks: [SyncedBookRecord] = []
        var sawAuthExpired = false
        var lastDiagnostic = ""

        // Step 1: 拉取全量官方书架元数据（含全部 200~300+ 本书的 book_id / last_operate_time / add_shelf_time / asterisked / group）
        if let shelfURL = URL(string: shelfEndpoint) {
            var req = URLRequest(url: shelfURL)
            req.httpMethod = "GET"
            for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
            do {
                let (data, response) = try await session.data(for: req)
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                if code == 401 || code == 403 {
                    sawAuthExpired = true
                    lastDiagnostic = "番茄官网拒绝访问 (HTTP \(code))，请到「我的」网页重登"
                    ReadLog.warn(.sync, lastDiagnostic, detail: shelfEndpoint)
                } else if code == 200 {
                    if let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                        let apiCode = Self.intValue(root["code"])
                        let apiMsg = (root["message"] as? String) ?? (root["msg"] as? String) ?? ""
                        if let apiCode, apiCode != 0 {
                            if apiMsg.contains("登录") || apiMsg.lowercased().contains("login") || apiCode == 10002 || apiCode == 101108 {
                                sawAuthExpired = true
                                lastDiagnostic = "番茄登录态已失效：\(apiMsg.isEmpty ? "code=\(apiCode)" : apiMsg)"
                            } else {
                                lastDiagnostic = "番茄官方书架返回异常：\(apiMsg.isEmpty ? "code=\(apiCode)" : apiMsg)"
                            }
                            ReadLog.warn(.sync, lastDiagnostic, detail: shelfEndpoint)
                        } else {
                            let parsedMeta = Self.parseOfficialShelfMetadata(data: data)
                            shelfMetaList = parsedMeta.items
                            shelfGroups = parsedMeta.groups
                            // 兼容旧响应若直接附带进度或完整书目
                            let inlineProg = Self.parseOfficialBookshelfProgress(data: data)
                            for (k, v) in inlineProg { mergedProgress[k] = v }
                            inlineShelfBooks = Self.parseOfficialBookshelfRecords(data: data)
                        }
                    }
                } else {
                    lastDiagnostic = "番茄官方书架接口 HTTP \(code)"
                    ReadLog.warn(.sync, lastDiagnostic, detail: shelfEndpoint)
                }
            } catch {
                if Self.isCancellationError(error) {
                    return FanqieOfficialShelfResult(diagnosticHint: "同步已取消")
                }
                lastDiagnostic = "番茄官方书架连接异常：\(error.localizedDescription)"
                ReadLog.warn(.sync, lastDiagnostic, detail: shelfEndpoint)
            }
        }

        // Step 2: 并发拉取官方真实阅读进度 (`/api/reader/book/progress`) 与阅读历史进度 (`/reading/bookapi/read_history/list/v:version/`)
        async let readerProgressTask = fetchOfficialReaderProgress(cookieHeader: cookieHeader)
        async let readHistoryTask = fetchOfficialReadHistoryProgress(cookieHeader: cookieHeader)
        let (readerProgMap, readerAuthExpired, readerHint) = await readerProgressTask
        let historyProgMap = await readHistoryTask

        if readerAuthExpired {
            sawAuthExpired = true
            if lastDiagnostic.isEmpty { lastDiagnostic = readerHint }
        }
        for (bid, prog) in readerProgMap {
            mergedProgress[bid] = Self.chooseNewerProgress(existing: mergedProgress[bid], incoming: prog)
        }
        for (bid, prog) in historyProgMap {
            mergedProgress[bid] = Self.chooseNewerProgress(existing: mergedProgress[bid], incoming: prog)
        }

        // 构建官方书架元数据映射并按官方规则排序（置顶优先 -> max(阅读时间, 最后操作时间, 修改时间, 加书架时间) 降序）
        var metaMap: [String: FanqieOfficialShelfMeta] = [:]
        for meta in shelfMetaList {
            metaMap[meta.bookId] = meta
        }

        let sortedMetaList = shelfMetaList.sorted { lhs, rhs in
            if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
            let lhsTime = Self.effectiveShelfSortDate(meta: lhs, progress: mergedProgress[lhs.bookId])
            let rhsTime = Self.effectiveShelfSortDate(meta: rhs, progress: mergedProgress[rhs.bookId])
            if let lt = lhsTime, let rt = rhsTime, lt != rt {
                return lt > rt
            }
            if lhsTime != nil && rhsTime == nil { return true }
            if lhsTime == nil && rhsTime != nil { return false }
            return lhs.orderIndex < rhs.orderIndex
        }
        let orderedIds = sortedMetaList.map(\.bookId)

        // Step 3: 批量通过 `/api/bookshelf/multidetail`（失败回退 `/api/book/simple/info`）拉取全部书架书目详情 + 真实已读章数 + 总章数
        var officialBooks: [SyncedBookRecord] = []
        if !orderedIds.isEmpty {
            let detailResult = await fetchOfficialMultiDetails(
                orderedBookIds: orderedIds,
                progressMap: mergedProgress,
                metaMap: metaMap,
                cookieHeader: cookieHeader
            )
            // 将 multidetail 计算出的真实 real_chapter_order / serial_count 回填到 mergedProgress
            for (bid, enrichedProg) in detailResult.enrichedProgressMap {
                mergedProgress[bid] = Self.chooseNewerProgress(existing: mergedProgress[bid], incoming: enrichedProg)
            }
            // 按官方精确顺序组装最终 SyncedBookRecord 列表
            for meta in sortedMetaList {
                guard let baseBook = detailResult.booksByNumericId[meta.bookId] else { continue }
                let prog = mergedProgress[meta.bookId].map { p in
                    CloudReadingProgress(
                        bookId: baseBook.bookId,
                        source: baseBook.source,
                        chapterIndex: p.chapterIndex,
                        chapterItemId: p.chapterItemId,
                        chapterTitle: p.chapterTitle,
                        charOffset: p.charOffset,
                        totalChapters: p.totalChapters,
                        updatedAt: p.updatedAt ?? meta.effectiveActivityTime,
                        origin: p.origin
                    )
                }
                let effectiveOp = Self.effectiveShelfSortDate(meta: meta, progress: prog)
                officialBooks.append(
                    SyncedBookRecord(
                        book: baseBook,
                        progress: prog,
                        addedAt: meta.addShelfTime,
                        lastOperateAt: effectiveOp,
                        isPinned: meta.isPinned,
                        officialGroupName: meta.groupName.isEmpty ? nil : meta.groupName
                    )
                )
            }
        } else if !inlineShelfBooks.isEmpty {
            officialBooks = inlineShelfBooks
        }

        if !orderedIds.isEmpty || !mergedProgress.isEmpty || !officialBooks.isEmpty {
            let hint = "官方书架 \(orderedIds.count) 本 / 详情 \(officialBooks.count) 本 / 进度 \(mergedProgress.count) 本"
            ReadLog.info(.sync, "番茄官方书架拉取成功：\(hint)", detail: "readerProg=\(readerProgMap.count), histProg=\(historyProgMap.count)")
            return FanqieOfficialShelfResult(
                progressMap: mergedProgress,
                books: officialBooks,
                shelfMetaMap: metaMap,
                orderedShelfBookIds: orderedIds,
                officialGroups: shelfGroups,
                diagnosticHint: hint,
                isAuthExpired: false
            )
        }

        return FanqieOfficialShelfResult(
            progressMap: [:],
            books: [],
            shelfMetaMap: [:],
            orderedShelfBookIds: [],
            officialGroups: [],
            diagnosticHint: lastDiagnostic.isEmpty ? "番茄官方未返回书架或进度（可尝试网页重登刷新 Cookie）" : lastDiagnostic,
            isAuthExpired: sawAuthExpired
        )
    }

    private func fetchOfficialReaderProgress(
        cookieHeader: String
    ) async -> (map: [String: CloudReadingProgress], authExpired: Bool, hint: String) {
        let endpoint = "https://fanqienovel.com/api/reader/book/progress"
        guard let url = URL(string: endpoint) else { return ([:], false, "") }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        for (k, v) in Self.buildWebWriteHeaders(cookie: cookieHeader, referer: "https://fanqienovel.com/bookshelf?enter_from=menu") {
            req.setValue(v, forHTTPHeaderField: k)
        }
        do {
            let (data, response) = try await session.data(for: req)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            if code == 401 || code == 403 {
                return ([:], true, "番茄阅读进度接口拒绝访问 (HTTP \(code))")
            }
            guard code == 200 else {
                ReadLog.debug(.sync, "番茄进度接口 HTTP \(code)", detail: endpoint)
                return ([:], false, "番茄进度接口 HTTP \(code)")
            }
            if let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let apiCode = Self.intValue(root["code"]), apiCode != 0 {
                let msg = (root["message"] as? String) ?? (root["msg"] as? String) ?? ""
                let expired = msg.contains("登录") || msg.lowercased().contains("login") || apiCode == -1 || apiCode == 10002
                ReadLog.warn(.sync, "番茄进度接口返回异常：\(msg.isEmpty ? "code=\(apiCode)" : msg)", detail: endpoint)
                return ([:], expired, expired ? "番茄登录态已失效，请到「我的」网页重登" : msg)
            }
            let parsed = Self.parseOfficialReaderProgress(data: data)
            ReadLog.debug(.sync, "番茄官方阅读进度命中 \(parsed.count) 本", detail: endpoint)
            return (parsed, false, "")
        } catch {
            if !Self.isCancellationError(error) {
                ReadLog.debug(.sync, "番茄进度接口请求异常：\(error.localizedDescription)", detail: endpoint)
            }
            return ([:], false, error.localizedDescription)
        }
    }

    private func fetchOfficialReadHistoryProgress(
        cookieHeader: String
    ) async -> [String: CloudReadingProgress] {
        let endpoint = "https://fanqienovel.com/reading/bookapi/read_history/list/v:version/?aid=1967&iid=0&version_code=57700&update_version_code=57700&full_field=true"
        guard let url = URL(string: endpoint) else { return [:] }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        for (k, v) in Self.buildWebWriteHeaders(cookie: cookieHeader, referer: "https://fanqienovel.com/bookshelf?enter_from=menu") {
            req.setValue(v, forHTTPHeaderField: k)
        }
        do {
            let (data, response) = try await session.data(for: req)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200 else { return [:] }
            let parsed = Self.parseOfficialReadHistoryProgress(data: data)
            if !parsed.isEmpty {
                ReadLog.debug(.sync, "番茄官方阅读历史进度命中 \(parsed.count) 本", detail: endpoint)
            }
            return parsed
        } catch {
            return [:]
        }
    }

    private func fetchOfficialMultiDetails(
        orderedBookIds: [String],
        progressMap: [String: CloudReadingProgress],
        metaMap: [String: FanqieOfficialShelfMeta],
        cookieHeader: String
    ) async -> (booksByNumericId: [String: BookItem], enrichedProgressMap: [String: CloudReadingProgress]) {
        let batchSize = 50
        var batches: [[String]] = []
        var cursor = 0
        while cursor < orderedBookIds.count {
            let end = min(cursor + batchSize, orderedBookIds.count)
            batches.append(Array(orderedBookIds[cursor..<end]))
            cursor = end
        }

        var booksById: [String: BookItem] = [:]
        var enrichedProgress: [String: CloudReadingProgress] = [:]
        let headers = Self.buildWebWriteHeaders(cookie: cookieHeader, referer: "https://fanqienovel.com/bookshelf?enter_from=menu")
        var loggedSample = false

        for batch in batches {
            if Task.isCancelled { break }
            var batchMatched = 0
            // 优先 POST /api/bookshelf/multidetail（返回书目详情 + real_chapter_order + serial_count）
            if let url = URL(string: "https://fanqienovel.com/api/bookshelf/multidetail") {
                var req = URLRequest(url: url)
                req.httpMethod = "POST"
                for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
                let booksPayload: [[String: String]] = batch.map { bid in
                    let itemId = progressMap[bid]?.chapterItemId ?? ""
                    return ["book_id": bid, "item_id": itemId.isEmpty ? "0" : Self.resolveFanqieNumericId(itemId)]
                }
                req.httpBody = try? JSONSerialization.data(withJSONObject: ["books": booksPayload])
                if let (data, response) = try? await session.data(for: req),
                   (response as? HTTPURLResponse)?.statusCode == 200 {
                    let parsed = Self.parseOfficialMultiDetailRecords(
                        data: data,
                        existingProgressMap: progressMap,
                        logSample: !loggedSample
                    )
                    if !parsed.books.isEmpty {
                        loggedSample = true
                        for (bid, book) in parsed.books {
                            booksById[bid] = book
                            batchMatched += 1
                        }
                        for (bid, prog) in parsed.enrichedProgress {
                            enrichedProgress[bid] = Self.chooseNewerProgress(existing: enrichedProgress[bid], incoming: prog)
                        }
                    }
                }
            }

            // 若该批次 multidetail 未覆盖完整，使用 /api/book/simple/info 轻量补漏
            let missingIds = batch.filter { booksById[$0] == nil }
            if !missingIds.isEmpty, let simpleURL = URL(string: "https://fanqienovel.com/api/book/simple/info") {
                var req = URLRequest(url: simpleURL)
                req.httpMethod = "POST"
                for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
                req.httpBody = try? JSONSerialization.data(withJSONObject: ["book_ids": missingIds])
                if let (data, response) = try? await session.data(for: req),
                   (response as? HTTPURLResponse)?.statusCode == 200 {
                    let fallbackParsed = Self.parseOfficialMultiDetailRecords(
                        data: data,
                        existingProgressMap: progressMap,
                        logSample: false
                    )
                    for (bid, book) in fallbackParsed.books where booksById[bid] == nil {
                        booksById[bid] = book
                        batchMatched += 1
                    }
                }
            }

            _ = batchMatched
            _ = metaMap
        }

        return (booksById, enrichedProgress)
    }

    public nonisolated static func parseOfficialShelfMetadata(
        data: Data
    ) -> (items: [FanqieOfficialShelfMeta], groups: [BookshelfGroup]) {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return ([], [])
        }
        let dataObj = (root["data"] as? [String: Any]) ?? root
        let list: [[String: Any]] =
            (dataObj["book_shelf_info"] as? [[String: Any]])
            ?? (root["book_shelf_info"] as? [[String: Any]])
            ?? []
        if let firstKeys = list.first?.keys.sorted() {
            ReadLog.debug(.sync, "番茄官方书架字段样本(\(list.count)本)", detail: firstKeys.joined(separator: ","))
        }

        var groupIdToName: [String: String] = [:]
        if let groupData = dataObj["group_data"] as? [[String: Any]] {
            for g in groupData {
                if let gid = stringValue(g["group_id"]), !gid.isEmpty,
                   let gname = stringValue(g["group_name"]), !gname.isEmpty {
                    groupIdToName[gid] = gname
                }
            }
        }

        var items: [FanqieOfficialShelfMeta] = []
        var seenIds: Set<String> = []
        var groupBookMap: [String: [String]] = [:]
        var groupOrder: [String] = []

        for (idx, item) in list.enumerated() {
            guard let rawId = stringValue(item["book_id"]) else { continue }
            let numericId = resolveFanqieNumericId(rawId)
            guard !numericId.isEmpty, seenIds.insert(numericId).inserted else { continue }

            let bookType = intValue(item["book_type"]) ?? 0
            // 仅保留正常阅读书籍（0=小说阅读）；其它如听书(1)若无阅读源也保留兼容，但默认按元数据透传
            let addTime = parseUnixDate(item["add_shelf_time"])
            let opTime = parseUnixDate(item["last_operate_time"])
            let modTime = parseUnixDate(item["modify_time"])
            let pinned = boolValue(item["asterisked"]) || boolValue(item["is_pin"])
            let gid = stringValue(item["group_id"]) ?? ""
            var gname = (stringValue(item["group_name"]) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if gname.isEmpty && !gid.isEmpty {
                gname = groupIdToName[gid] ?? ""
            }

            items.append(
                FanqieOfficialShelfMeta(
                    bookId: numericId,
                    addShelfTime: addTime,
                    lastOperateTime: opTime,
                    modifyTime: modTime,
                    isPinned: pinned,
                    groupId: gid,
                    groupName: gname,
                    bookType: bookType,
                    orderIndex: idx
                )
            )
            if !gname.isEmpty && gname != "全部" {
                if groupBookMap[gname] == nil {
                    groupOrder.append(gname)
                    groupBookMap[gname] = []
                }
                groupBookMap[gname]?.append(encodeDahuilangFanqieBookId(numericId))
            }
        }

        let groups = groupOrder.compactMap { name -> BookshelfGroup? in
            guard let ids = groupBookMap[name], !ids.isEmpty else { return nil }
            return BookshelfGroup(name: name, bookIds: ids)
        }
        return (items, groups)
    }

    public nonisolated static func parseOfficialReaderProgress(data: Data) -> [String: CloudReadingProgress] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        var items: [[String: Any]] = []
        if let arr = root["data"] as? [[String: Any]] {
            items = arr
        } else if let dataObj = root["data"] as? [String: Any] {
            if let arr = (dataObj["list"] as? [[String: Any]])
                ?? (dataObj["progress_list"] as? [[String: Any]])
                ?? (dataObj["data_list"] as? [[String: Any]])
                ?? (dataObj["book_read_progress"] as? [[String: Any]]) {
                items = arr
            } else {
                // 某些版本 data 直接是以 book_id 为 key 的字典
                for (k, v) in dataObj {
                    if var dict = v as? [String: Any] {
                        if dict["book_id"] == nil { dict["book_id"] = k }
                        items.append(dict)
                    }
                }
            }
        }
        if let firstKeys = items.first?.keys.sorted() {
            ReadLog.debug(.sync, "番茄进度字段样本(\(items.count)本)", detail: firstKeys.joined(separator: ","))
        }

        var result: [String: CloudReadingProgress] = [:]
        for item in items {
            guard let rawBookId = stringValue(item["book_id"]) else { continue }
            let numericBookId = resolveFanqieNumericId(rawBookId)
            guard !numericBookId.isEmpty else { continue }

            let rawItemId = stringValue(item["item_id"])
                ?? stringValue(item["read_item_id"])
                ?? stringValue(item["chapter_id"])
                ?? ""
            let numericItemId = (rawItemId == "0") ? "" : resolveFanqieNumericId(rawItemId)
            let chapterTitle = stringValue(item["read_chapter_title"])
                ?? stringValue(item["chapter_title"])
                ?? ""

            // 番茄 Web `/api/reader/book/progress` 中 `index` / `read_progress` 在有值时可能是 1-based chapter order 或 0-based index
            // 若 read_progress > 0 且无其它偏移，统一记录为 chapterIndex（后续 multidetail 会用 real_chapter_order 精准校正）
            let rawOrder = intValue(item["real_chapter_order"]) ?? intValue(item["order"])
            let rawIndex = intValue(item["index"]) ?? intValue(item["read_progress"])
            let chapterIndex: Int?
            if let ord = rawOrder, ord > 0 {
                chapterIndex = ord - 1
            } else if let idx = rawIndex, idx > 0 {
                chapterIndex = idx - 1
            } else if !numericItemId.isEmpty {
                chapterIndex = nil
            } else {
                chapterIndex = nil
            }

            let updatedAt = parseUnixDate(item["read_timestamp"])
                ?? parseUnixDate(item["last_read_time"])
                ?? parseUnixDate(item["update_time"])
                ?? parseUnixDate(item["modify_time"])
            let totalChapters = intValue(item["serial_count"]) ?? intValue(item["total_chapters"]) ?? 0

            let prog = CloudReadingProgress(
                bookId: numericBookId,
                source: "番茄",
                chapterIndex: chapterIndex,
                chapterItemId: numericItemId,
                chapterTitle: chapterTitle,
                charOffset: max(0, intValue(item["char_offset"]) ?? 0),
                totalChapters: max(0, totalChapters),
                updatedAt: updatedAt,
                origin: "fanqie_official"
            )
            if prog.hasMeaningfulProgress {
                result[numericBookId] = chooseNewerProgress(existing: result[numericBookId], incoming: prog)
            }
        }
        return result
    }

    public nonisolated static func parseOfficialReadHistoryProgress(data: Data) -> [String: CloudReadingProgress] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        let dataObj = (root["data"] as? [String: Any]) ?? root
        let list: [[String: Any]] =
            (dataObj["data_list"] as? [[String: Any]])
            ?? (dataObj["list"] as? [[String: Any]])
            ?? (dataObj["book_list"] as? [[String: Any]])
            ?? []
        if let firstKeys = list.first?.keys.sorted() {
            ReadLog.debug(.sync, "番茄官方历史字段样本(\(list.count)本)", detail: firstKeys.joined(separator: ","))
        }
        var result: [String: CloudReadingProgress] = [:]
        for item in list {
            let bookObj = (item["book_info"] as? [String: Any]) ?? item
            guard let rawBookId = stringValue(item["book_id"]) ?? stringValue(bookObj["book_id"]) else { continue }
            let numericBookId = resolveFanqieNumericId(rawBookId)
            guard !numericBookId.isEmpty else { continue }

            let rawItemId = stringValue(item["item_id"])
                ?? stringValue(item["read_item_id"])
                ?? stringValue(item["last_read_item_id"])
                ?? ""
            let numericItemId = (rawItemId == "0") ? "" : resolveFanqieNumericId(rawItemId)
            let chapterTitle = stringValue(item["read_chapter_title"])
                ?? stringValue(item["chapter_title"])
                ?? stringValue(item["item_title"])
                ?? ""
            let rawOrder = intValue(item["real_chapter_order"]) ?? intValue(item["order"]) ?? intValue(item["read_chapter_index"])
            let chapterIndex: Int? = (rawOrder != nil && rawOrder! > 0) ? (rawOrder! - 1) : nil
            let updatedAt = parseUnixDate(item["read_timestamp"])
                ?? parseUnixDate(item["last_read_time"])
                ?? parseUnixDate(item["read_time"])
                ?? parseUnixDate(item["modify_time"])
            let totalChapters = intValue(item["serial_count"]) ?? intValue(bookObj["serial_count"]) ?? 0

            let prog = CloudReadingProgress(
                bookId: numericBookId,
                source: "番茄",
                chapterIndex: chapterIndex,
                chapterItemId: numericItemId,
                chapterTitle: chapterTitle,
                charOffset: 0,
                totalChapters: max(0, totalChapters),
                updatedAt: updatedAt,
                origin: "fanqie_official"
            )
            if prog.hasMeaningfulProgress {
                result[numericBookId] = chooseNewerProgress(existing: result[numericBookId], incoming: prog)
            }
        }
        return result
    }

    public nonisolated static func parseOfficialMultiDetailRecords(
        data: Data,
        existingProgressMap: [String: CloudReadingProgress] = [:],
        logSample: Bool = false
    ) -> (books: [String: BookItem], enrichedProgress: [String: CloudReadingProgress]) {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return ([:], [:])
        }
        let dataObj = (root["data"] as? [String: Any]) ?? root
        let list: [[String: Any]] =
            (dataObj["detail_list"] as? [[String: Any]])
            ?? (dataObj["bookList"] as? [[String: Any]])
            ?? (dataObj["book_list"] as? [[String: Any]])
            ?? (dataObj["list"] as? [[String: Any]])
            ?? []
        if logSample, let firstKeys = list.first?.keys.sorted() {
            ReadLog.debug(.sync, "番茄官方详情字段样本(\(list.count)本)", detail: firstKeys.joined(separator: ","))
        }

        var books: [String: BookItem] = [:]
        var enriched: [String: CloudReadingProgress] = [:]

        for item in list {
            guard let rawBookId = stringValue(item["book_id"]) else { continue }
            let numericBookId = resolveFanqieNumericId(rawBookId)
            guard !numericBookId.isEmpty else { continue }

            let name = (stringValue(item["book_name"]) ?? stringValue(item["title"]) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }

            let author = stringValue(item["author"]) ?? "佚名"
            let cover = stringValue(item["thumb_url"])
                ?? stringValue(item["audio_thumb_uri"])
                ?? stringValue(item["thumb_pic"])
                ?? ""
            let abstract = stringValue(item["abstract"]) ?? stringValue(item["sub_abstract"]) ?? ""
            let category = stringValue(item["category"]) ?? ""
            let score = stringValue(item["score"]) ?? ""
            let creationStatus = stringValue(item["creation_status"]) ?? ""
            let status: String
            if creationStatus == "0" {
                status = "已完结"
            } else if creationStatus == "1" {
                status = "连载中"
            } else {
                status = stringValue(item["status"]) ?? ""
            }
            let wordCount = stringValue(item["word_number"]) ?? ""
            let tags = stringValue(item["tags"]) ?? ""
            let lastChapterTitle = stringValue(item["last_chapter_title"]) ?? ""
            let lastUpdateTime = stringValue(item["last_chapter_update_time"]) ?? ""
            let serialCount = max(0, intValue(item["serial_count"]) ?? 0)

            // 使用大灰狼兼容的 URL-safe Base64 bookId，确保书架点击直接可读目录与正文
            let dhlBookId = encodeDahuilangFanqieBookId(numericBookId)
            let book = BookItem(
                bookId: dhlBookId,
                name: name,
                author: author,
                coverUrl: cover,
                abstract: abstract,
                category: category,
                score: score,
                status: status,
                wordCount: wordCount,
                tags: tags,
                source: "番茄",
                tab: "小说",
                tocUrl: "",
                lastChapterTitle: lastChapterTitle,
                lastUpdateTime: lastUpdateTime
            )
            books[numericBookId] = book

            // 番茄官网 `multidetail` 计算规则：real_chapter_order != "0" ? real_chapter_order : order（1-based 章节序）
            let realOrder = intValue(item["real_chapter_order"]) ?? 0
            let fallbackOrder = intValue(item["order"]) ?? 0
            let resolvedOrder = realOrder > 0 ? realOrder : fallbackOrder

            let existing = existingProgressMap[numericBookId]
            let detailItemIdRaw = stringValue(item["item_id"]) ?? ""
            let detailItemId = (detailItemIdRaw == "0") ? "" : resolveFanqieNumericId(detailItemIdRaw)
            let finalItemId = !(existing?.chapterItemId ?? "").isEmpty ? (existing?.chapterItemId ?? "") : detailItemId

            if resolvedOrder > 0 || !finalItemId.isEmpty || (existing?.hasMeaningfulProgress == true) {
                let chapterIndex: Int?
                if resolvedOrder > 0 {
                    chapterIndex = max(0, resolvedOrder - 1)
                } else {
                    chapterIndex = existing?.chapterIndex
                }
                let prog = CloudReadingProgress(
                    bookId: dhlBookId,
                    source: "番茄",
                    chapterIndex: chapterIndex,
                    chapterItemId: finalItemId,
                    chapterTitle: existing?.chapterTitle ?? "",
                    charOffset: existing?.charOffset ?? 0,
                    totalChapters: max(serialCount, existing?.totalChapters ?? 0),
                    updatedAt: existing?.updatedAt,
                    origin: "fanqie_official"
                )
                if prog.hasMeaningfulProgress {
                    enriched[numericBookId] = prog
                }
            }
        }

        return (books, enriched)
    }

    private nonisolated static func chooseNewerProgress(
        existing: CloudReadingProgress?,
        incoming: CloudReadingProgress
    ) -> CloudReadingProgress {
        guard let existing else { return incoming }
        if let incDate = incoming.updatedAt, let extDate = existing.updatedAt {
            if incDate > extDate {
                return CloudReadingProgress(
                    bookId: incoming.bookId,
                    source: incoming.source,
                    chapterIndex: incoming.chapterIndex ?? existing.chapterIndex,
                    chapterItemId: incoming.chapterItemId.isEmpty ? existing.chapterItemId : incoming.chapterItemId,
                    chapterTitle: incoming.chapterTitle.isEmpty ? existing.chapterTitle : incoming.chapterTitle,
                    charOffset: incoming.charOffset > 0 ? incoming.charOffset : existing.charOffset,
                    totalChapters: max(incoming.totalChapters, existing.totalChapters),
                    updatedAt: incDate,
                    origin: incoming.origin
                )
            }
            if extDate > incDate {
                return CloudReadingProgress(
                    bookId: existing.bookId,
                    source: existing.source,
                    chapterIndex: existing.chapterIndex ?? incoming.chapterIndex,
                    chapterItemId: existing.chapterItemId.isEmpty ? incoming.chapterItemId : existing.chapterItemId,
                    chapterTitle: existing.chapterTitle.isEmpty ? incoming.chapterTitle : existing.chapterTitle,
                    charOffset: existing.charOffset > 0 ? existing.charOffset : incoming.charOffset,
                    totalChapters: max(existing.totalChapters, incoming.totalChapters),
                    updatedAt: extDate,
                    origin: existing.origin
                )
            }
        }
        // 同时间戳或缺失时间戳时，保留信息更完整的一方（有 chapterIndex / totalChapters / itemId）
        return CloudReadingProgress(
            bookId: existing.bookId,
            source: existing.source,
            chapterIndex: incoming.chapterIndex ?? existing.chapterIndex,
            chapterItemId: incoming.chapterItemId.isEmpty ? existing.chapterItemId : incoming.chapterItemId,
            chapterTitle: incoming.chapterTitle.isEmpty ? existing.chapterTitle : incoming.chapterTitle,
            charOffset: max(existing.charOffset, incoming.charOffset),
            totalChapters: max(existing.totalChapters, incoming.totalChapters),
            updatedAt: incoming.updatedAt ?? existing.updatedAt,
            origin: incoming.origin
        )
    }

    private nonisolated static func effectiveShelfSortDate(
        meta: FanqieOfficialShelfMeta,
        progress: CloudReadingProgress?
    ) -> Date? {
        [progress?.updatedAt, meta.lastOperateTime, meta.modifyTime, meta.addShelfTime]
            .compactMap { $0 }
            .max()
    }

    private nonisolated static func stringValue(_ raw: Any?) -> String? {
        if let s = raw as? String { return s }
        if let n = raw as? NSNumber { return n.stringValue }
        return nil
    }

    private nonisolated static func intValue(_ raw: Any?) -> Int? {
        if let i = raw as? Int { return i }
        if let n = raw as? NSNumber { return n.intValue }
        if let s = raw as? String, let i = Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) {
            return i
        }
        return nil
    }

    private nonisolated static func boolValue(_ raw: Any?) -> Bool {
        if let b = raw as? Bool { return b }
        if let n = raw as? NSNumber { return n.intValue != 0 }
        if let s = raw as? String {
            let low = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return low == "true" || low == "1"
        }
        return false
    }

    private nonisolated static func parseUnixDate(_ raw: Any?) -> Date? {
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
        guard let ts = numeric, ts > 1_000_000_000 else { return nil }
        let seconds = ts > 10_000_000_000 ? ts / 1000.0 : ts
        return Date(timeIntervalSince1970: seconds)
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
            guard let rawBookId = stringValue(item["book_id"]) else { continue }
            let numericBookId = resolveFanqieNumericId(rawBookId)
            guard !numericBookId.isEmpty else { continue }
            let name = (item["book_name"] as? String) ?? (item["title"] as? String) ?? ""
            guard !name.isEmpty else { continue }
            var normalizedDict = item
            normalizedDict["book_id"] = encodeDahuilangFanqieBookId(numericBookId)
            normalizedDict["book_name"] = name
            let book = DahuilangClient.parseBook(normalizedDict, defaultSource: "番茄", defaultTab: "小说")
            let progress = DahuilangClient.parseCloudProgress(item, book: book, origin: "fanqie_official")
            records.append(
                SyncedBookRecord(
                    book: book,
                    progress: progress,
                    addedAt: parseUnixDate(item["add_shelf_time"]),
                    lastOperateAt: parseUnixDate(item["last_operate_time"]) ?? parseUnixDate(item["modify_time"]),
                    isPinned: boolValue(item["asterisked"]) || boolValue(item["is_pin"])
                )
            )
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
        var result: [String: CloudReadingProgress] = [:]
        for item in list {
            guard let rawBookId = stringValue(item["book_id"]) else { continue }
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

    /// 将纯数字番茄 book_id（如 `7656998233381555225`）编码为大灰狼服务端 `/detail` 与 `/catalog` 要求的
    /// URL-safe Base64（无 `=` 填充，如 `NzY1Njk5ODIzMzM4MTU1NTIyNQ`）；已是 Base64 或非数字 ID 则原样返回。
    public nonisolated static func encodeDahuilangFanqieBookId(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 6, trimmed.allSatisfy({ $0.isASCII && $0.isNumber }) else {
            return trimmed
        }
        return Data(trimmed.utf8)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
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
