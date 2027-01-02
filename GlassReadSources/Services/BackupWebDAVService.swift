import Foundation

public struct WebDAVConfig: Codable, Equatable, Sendable {
    public var serverURL: String = "https://dav.jianguoyun.com/dav/"
    public var username: String = ""
    public var password: String = ""
    public var remoteFolder: String = "GlassReadBackup"
    public var backupFileName: String = "glassread_backup_latest.json"
    public var lastBackupAt: Date? = nil
    public var lastStatusMessage: String = ""
    public var autoBackupEnabled: Bool = false
    public var autoBackupIntervalHours: Int = 24

    public var isConfigured: Bool {
        !serverURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !password.isEmpty
    }

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.serverURL = try c.decodeIfPresent(String.self, forKey: .serverURL) ?? "https://dav.jianguoyun.com/dav/"
        self.username = try c.decodeIfPresent(String.self, forKey: .username) ?? ""
        self.password = try c.decodeIfPresent(String.self, forKey: .password) ?? ""
        self.remoteFolder = try c.decodeIfPresent(String.self, forKey: .remoteFolder) ?? "GlassReadBackup"
        self.backupFileName = try c.decodeIfPresent(String.self, forKey: .backupFileName) ?? "glassread_backup_latest.json"
        self.lastBackupAt = try c.decodeIfPresent(Date.self, forKey: .lastBackupAt)
        self.lastStatusMessage = try c.decodeIfPresent(String.self, forKey: .lastStatusMessage) ?? ""
        self.autoBackupEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoBackupEnabled) ?? false
        self.autoBackupIntervalHours = max(1, try c.decodeIfPresent(Int.self, forKey: .autoBackupIntervalHours) ?? 24)
    }
}

public struct GlassReadBackupSnapshot: Codable, Sendable {
    public var schemaVersion: Int
    public var exportedAt: Date
    public var appVersion: String
    public var bookshelfEntries: [BookshelfEntry]
    public var bookshelfGroups: [BookshelfGroup]
    public var readerSettings: ReaderSettings
    public var ttsSettings: TTSSettings
    public var bookSources: [LegadoBookSource]
    public var subscriptions: [SourceSubscription]
    public var bookmarks: [ReaderBookmark]?
    public var highlights: [ReaderHighlightNote]?
    public var cachePolicy: CachePolicySettings?

    public init(
        schemaVersion: Int = 2,
        exportedAt: Date = Date(),
        appVersion: String = "0.1.0",
        bookshelfEntries: [BookshelfEntry],
        bookshelfGroups: [BookshelfGroup],
        readerSettings: ReaderSettings,
        ttsSettings: TTSSettings,
        bookSources: [LegadoBookSource],
        subscriptions: [SourceSubscription],
        bookmarks: [ReaderBookmark]? = nil,
        highlights: [ReaderHighlightNote]? = nil,
        cachePolicy: CachePolicySettings? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.exportedAt = exportedAt
        self.appVersion = appVersion
        self.bookshelfEntries = bookshelfEntries
        self.bookshelfGroups = bookshelfGroups
        self.readerSettings = readerSettings
        self.ttsSettings = ttsSettings
        self.bookSources = bookSources
        self.subscriptions = subscriptions
        self.bookmarks = bookmarks
        self.highlights = highlights
        self.cachePolicy = cachePolicy
    }

    public var summaryText: String {
        let bmCount = bookmarks?.count ?? 0
        let hlCount = highlights?.count ?? 0
        var parts = ["书架 \(bookshelfEntries.count) 本", "书源 \(bookSources.count) 条", "订阅 \(subscriptions.count) 项"]
        if bmCount > 0 { parts.append("书签 \(bmCount) 条") }
        if hlCount > 0 { parts.append("笔记 \(hlCount) 条") }
        return parts.joined(separator: " · ")
    }
}

public enum WebDAVError: LocalizedError, Sendable {
    case invalidConfiguration(String)
    case invalidURL
    case httpStatus(Int, String)
    case invalidBackupData(String)

    public var errorDescription: String? {
        switch self {
        case .invalidConfiguration(let msg): return msg
        case .invalidURL: return "WebDAV 服务器地址格式无效"
        case .httpStatus(let code, let detail): return "WebDAV HTTP \(code)：\(detail)"
        case .invalidBackupData(let msg): return "备份文件格式无效：\(msg)"
        }
    }
}

/// 纯原生 WebDAV 客户端（零第三方依赖，支持坚果云/Nextcloud/Alist/群晖等标准 WebDAV）
public actor WebDAVClient {
    public static let shared = WebDAVClient()

    private let session: URLSession

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let cfg = URLSessionConfiguration.default
            cfg.timeoutIntervalForRequest = 20
            cfg.timeoutIntervalForResource = 45
            self.session = URLSession(configuration: cfg)
        }
    }

    public nonisolated static func basicAuthHeader(username: String, password: String) -> String {
        let raw = "\(username):\(password)"
        let encoded = Data(raw.utf8).base64EncodedString()
        return "Basic \(encoded)"
    }

    public nonisolated static func normalizeFolderURL(serverURL: String, folder: String) -> URL? {
        var base = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !base.isEmpty else { return nil }
        if !base.hasPrefix("http://") && !base.hasPrefix("https://") {
            base = "https://" + base
        }
        while base.hasSuffix("/") {
            base.removeLast()
        }
        let cleanFolder = folder
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if cleanFolder.isEmpty {
            return URL(string: "\(base)/")
        }
        let encodedSegments = cleanFolder
            .split(separator: "/")
            .map { seg -> String in
                String(seg).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String(seg)
            }
            .joined(separator: "/")
        return URL(string: "\(base)/\(encodedSegments)/")
    }

    public nonisolated static func normalizeFileURL(serverURL: String, folder: String, fileName: String) -> URL? {
        guard let folderURL = normalizeFolderURL(serverURL: serverURL, folder: folder) else { return nil }
        let cleanFile = fileName.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !cleanFile.isEmpty else { return nil }
        return folderURL.appendingPathComponent(cleanFile)
    }

    public func testConnection(config: WebDAVConfig) async throws -> String {
        guard config.isConfigured else {
            throw WebDAVError.invalidConfiguration("请先填写服务器地址、账号和应用密码")
        }
        guard let baseURL = Self.normalizeFolderURL(serverURL: config.serverURL, folder: "") else {
            throw WebDAVError.invalidURL
        }
        var req = URLRequest(url: baseURL)
        req.httpMethod = "PROPFIND"
        req.setValue("0", forHTTPHeaderField: "Depth")
        req.setValue(Self.basicAuthHeader(username: config.username, password: config.password), forHTTPHeaderField: "Authorization")

        let (_, response) = try await session.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if (200...299).contains(code) || code == 207 {
            return "连接成功（HTTP \(code)）"
        }
        if code == 401 || code == 403 {
            throw WebDAVError.httpStatus(code, "认证失败，请确认使用的是 WebDAV 应用专用密码")
        }
        throw WebDAVError.httpStatus(code, "服务器未返回预期 WebDAV 状态")
    }

    public func ensureFolder(config: WebDAVConfig) async throws {
        guard let folderURL = Self.normalizeFolderURL(serverURL: config.serverURL, folder: config.remoteFolder) else {
            throw WebDAVError.invalidURL
        }
        var req = URLRequest(url: folderURL)
        req.httpMethod = "MKCOL"
        req.setValue(Self.basicAuthHeader(username: config.username, password: config.password), forHTTPHeaderField: "Authorization")

        let (_, response) = try await session.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        // 201 Created / 405 Method Not Allowed (目录已存在) / 200 / 204 均视为就绪
        if code == 201 || code == 405 || code == 200 || code == 204 || code == 301 || code == 302 {
            return
        }
        if code == 401 || code == 403 {
            throw WebDAVError.httpStatus(code, "目录创建被拒，请检查账号权限或应用密码")
        }
        throw WebDAVError.httpStatus(code, "创建备份目录失败")
    }

    public func uploadBackup(_ data: Data, config: WebDAVConfig) async throws {
        guard config.isConfigured else {
            throw WebDAVError.invalidConfiguration("请先填写完整的 WebDAV 配置")
        }
        if !config.remoteFolder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            try await ensureFolder(config: config)
        }
        guard let fileURL = Self.normalizeFileURL(
            serverURL: config.serverURL,
            folder: config.remoteFolder,
            fileName: config.backupFileName
        ) else {
            throw WebDAVError.invalidURL
        }
        var req = URLRequest(url: fileURL)
        req.httpMethod = "PUT"
        req.httpBody = data
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.setValue(Self.basicAuthHeader(username: config.username, password: config.password), forHTTPHeaderField: "Authorization")

        let (_, response) = try await session.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(code) else {
            throw WebDAVError.httpStatus(code, "上传备份失败")
        }
    }

    public func downloadBackup(config: WebDAVConfig) async throws -> Data {
        guard config.isConfigured else {
            throw WebDAVError.invalidConfiguration("请先填写完整的 WebDAV 配置")
        }
        guard let fileURL = Self.normalizeFileURL(
            serverURL: config.serverURL,
            folder: config.remoteFolder,
            fileName: config.backupFileName
        ) else {
            throw WebDAVError.invalidURL
        }
        var req = URLRequest(url: fileURL)
        req.httpMethod = "GET"
        req.setValue(Self.basicAuthHeader(username: config.username, password: config.password), forHTTPHeaderField: "Authorization")

        let (data, response) = try await session.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 404 {
            throw WebDAVError.httpStatus(404, "云端尚未找到备份文件（\(config.backupFileName)）")
        }
        guard (200...299).contains(code) else {
            throw WebDAVError.httpStatus(code, "下载备份失败")
        }
        return data
    }
}

/// WebDAV 配置持久化与完整快照构建/恢复调度器
@MainActor
public final class BackupManager: ObservableObject {
    public static let shared = BackupManager()

    @Published public var config: WebDAVConfig {
        didSet { persistConfig() }
    }

    private let configKey = "glassread.webdav.config.v1"

    public init() {
        var loaded: WebDAVConfig
        if let data = UserDefaults.standard.data(forKey: "glassread.webdav.config.v1"),
           let decoded = try? JSONDecoder().decode(WebDAVConfig.self, from: data) {
            loaded = decoded
        } else {
            loaded = WebDAVConfig()
        }

        var migrated = false
        if let kcPass = KeychainVault.load(forKey: KeychainVault.AccountKey.webdavPassword), !kcPass.isEmpty {
            loaded.password = kcPass
        } else if !loaded.password.isEmpty {
            KeychainVault.save(loaded.password, forKey: KeychainVault.AccountKey.webdavPassword)
            migrated = true
        }
        self.config = loaded
        if migrated {
            persistConfig()
        }
    }

    public func encodeSnapshot(
        bookshelfStore: BookshelfStore,
        settingsStore: ReaderSettingsStore,
        ttsService: TTSPlayerService,
        bookSourceStore: BookSourceStore,
        subscriptionStore: SubscriptionStore,
        bookmarkStore: ReaderBookmarkStore = .shared,
        highlightStore: ReaderHighlightStore = .shared,
        downloadManager: OfflineDownloadManager = .shared
    ) throws -> (snapshot: GlassReadBackupSnapshot, data: Data) {
        let ver = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
        let snapshot = GlassReadBackupSnapshot(
            schemaVersion: 2,
            exportedAt: Date(),
            appVersion: ver,
            bookshelfEntries: bookshelfStore.entries,
            bookshelfGroups: bookshelfStore.groups,
            readerSettings: settingsStore.settings,
            ttsSettings: ttsService.settings,
            bookSources: bookSourceStore.sources,
            subscriptions: subscriptionStore.subscriptions,
            bookmarks: bookmarkStore.bookmarks,
            highlights: highlightStore.highlights,
            cachePolicy: downloadManager.policy
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(snapshot)
        return (snapshot, data)
    }

    public static func decodeSnapshot(from data: Data) throws -> GlassReadBackupSnapshot {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode(GlassReadBackupSnapshot.self, from: data)
        } catch {
            throw WebDAVError.invalidBackupData(error.localizedDescription)
        }
    }

    @discardableResult
    public func applySnapshot(
        _ snapshot: GlassReadBackupSnapshot,
        replaceExisting: Bool,
        bookshelfStore: BookshelfStore,
        settingsStore: ReaderSettingsStore,
        ttsService: TTSPlayerService,
        bookSourceStore: BookSourceStore,
        subscriptionStore: SubscriptionStore,
        bookmarkStore: ReaderBookmarkStore = .shared,
        highlightStore: ReaderHighlightStore = .shared,
        downloadManager: OfflineDownloadManager = .shared
    ) -> String {
        bookshelfStore.restoreFromBackup(
            entries: snapshot.bookshelfEntries,
            groups: snapshot.bookshelfGroups,
            replaceExisting: replaceExisting
        )
        if replaceExisting {
            settingsStore.settings = snapshot.readerSettings
            ttsService.settings = snapshot.ttsSettings
            if let policy = snapshot.cachePolicy {
                downloadManager.restorePolicy(policy)
            }
        }
        bookSourceStore.restoreFromBackup(snapshot.bookSources, replaceExisting: replaceExisting)
        subscriptionStore.restoreFromBackup(snapshot.subscriptions, replaceExisting: replaceExisting)
        if let bookmarks = snapshot.bookmarks {
            bookmarkStore.restoreFromBackup(bookmarks, replaceExisting: replaceExisting)
        }
        if let highlights = snapshot.highlights {
            highlightStore.restoreFromBackup(highlights, replaceExisting: replaceExisting)
        }
        let msg = "已恢复：\(snapshot.summaryText)"
        ReadLog.info(.sync, "备份恢复完成", detail: msg)
        return msg
    }

    /// App 退后台时按周期触发静默 WebDAV 自动备份（已配置且距上次备份超过间隔才执行）。
    public func performAutoBackupIfDue(
        bookshelfStore: BookshelfStore,
        settingsStore: ReaderSettingsStore,
        ttsService: TTSPlayerService,
        bookSourceStore: BookSourceStore,
        subscriptionStore: SubscriptionStore
    ) async {
        guard config.autoBackupEnabled, config.isConfigured else { return }
        let interval = TimeInterval(max(1, config.autoBackupIntervalHours) * 3600)
        if let last = config.lastBackupAt, Date().timeIntervalSince(last) < interval {
            return
        }
        do {
            let (snapshot, data) = try encodeSnapshot(
                bookshelfStore: bookshelfStore,
                settingsStore: settingsStore,
                ttsService: ttsService,
                bookSourceStore: bookSourceStore,
                subscriptionStore: subscriptionStore
            )
            try await WebDAVClient.shared.uploadBackup(data, config: config)
            config.lastBackupAt = Date()
            config.lastStatusMessage = "自动备份成功：\(snapshot.summaryText)"
            ReadLog.info(.sync, "WebDAV 自动备份成功", detail: snapshot.summaryText)
        } catch {
            ReadLog.warn(.sync, "WebDAV 自动备份跳过", detail: error.localizedDescription)
        }
    }

    public func writeLocalExportFile(_ data: Data) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyyMMdd_HHmmss"
        let name = "GlassRead_Backup_\(fmt.string(from: Date())).json"
        let url = dir.appendingPathComponent(name)
        try data.write(to: url, options: .atomic)
        return url
    }

    private func persistConfig() {
        KeychainVault.save(config.password, forKey: KeychainVault.AccountKey.webdavPassword)
        var redacted = config
        redacted.password = ""
        if let data = try? JSONEncoder().encode(redacted) {
            UserDefaults.standard.set(data, forKey: configKey)
        }
    }
}
