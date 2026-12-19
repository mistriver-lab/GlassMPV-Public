import Foundation

// MARK: - Unified Account Login, Incremental Playlist Sync & WebDAV Cloud Sync

enum LoginPlatform: String, CaseIterable, Identifiable, Sendable {
    case spotify = "spotify"
    case bilibili = "bilibili"
    case netease = "netease"
    case qishui = "qishui"
    case qq = "qq"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .spotify: return "Spotify"
        case .bilibili: return "Bilibili"
        case .netease: return "网易云音乐"
        case .qishui: return "汽水音乐"
        case .qq: return "QQ 音乐"
        }
    }

    var loginURL: URL {
        switch self {
        case .spotify: return URL(string: "https://accounts.spotify.com/login?continue=https%3A%2F%2Fopen.spotify.com%2F")!
        case .bilibili: return URL(string: "https://passport.bilibili.com/login")!
        case .netease: return URL(string: "https://music.163.com/#/login")!
        case .qishui: return URL(string: "https://music.douyin.com/qishui")!
        case .qq: return URL(string: "https://y.qq.com/n/ryqq/profile")!
        }
    }

    /// Uses desktop browser mode + desktop UA to bypass mobile "Download App" landing walls.
    var prefersDesktopMode: Bool {
        switch self {
        case .netease: return false
        case .spotify, .bilibili, .qishui, .qq: return true
        }
    }

    var loginHint: String {
        switch self {
        case .spotify:
            return "Google 禁止在内置浏览器授权，请使用 Spotify 邮箱/密码登录，或点击下方手动导入 sp_dc"
        case .bilibili:
            return "已启用桌面登录页，可使用密码或短信登录，完成后自动保存凭证"
        case .qq:
            return "已启用桌面登录页，请点击页面右上角登录按钮完成 QQ/微信登录"
        case .qishui:
            return "完成网页登录后点击「检测凭证」保存（若页面提示下载 App 可手动导入 Cookie）"
        case .netease:
            return "完成登录后将自动安全保存凭证"
        }
    }

    var keychainKey: String {
        switch self {
        case .spotify: return "GlassMusic.spotify.cookie"
        case .bilibili: return BilibiliCookieStore.sessdataKeychainKey
        case .netease: return "GlassMusic.netease.cookie"
        case .qishui: return "GlassMusic.qishui.cookie"
        case .qq: return "GlassMusic.qq.cookie"
        }
    }

    var requiredCookieNames: [String] {
        switch self {
        case .spotify: return ["sp_dc"]
        case .bilibili: return ["SESSDATA"]
        case .netease: return ["MUSIC_U"]
        case .qishui: return ["sessionid", "sessionid_ss", "sid_tt", "passport_csrf_token"]
        case .qq: return ["qqmusic_key", "qm_keyst", "p_skey"]
        }
    }

    var cookieDomains: [String] {
        switch self {
        case .spotify: return ["spotify.com"]
        case .bilibili: return ["bilibili.com"]
        case .netease: return ["163.com"]
        case .qishui: return ["douyin.com", "qishui.com", "bytedance.com"]
        case .qq: return ["qq.com"]
        }
    }

    var iconName: String {
        switch self {
        case .spotify: return "dot.radiowaves.left.and.right"
        case .bilibili: return "play.tv.fill"
        case .netease: return "cloud.fill"
        case .qishui: return "drop.fill"
        case .qq: return "music.quarternote.3"
        }
    }
}

@MainActor
final class AccountSyncManager: ObservableObject {
    static let shared = AccountSyncManager()

    @Published var isSpotifySignedIn = false
    @Published var isNetEaseSignedIn = false
    @Published var isBilibiliSignedIn = false
    @Published var isQishuiSignedIn = false
    @Published var isQQSignedIn = false
    @Published var spotifyAccountName: String?
    @Published var neteaseAccountName: String?
    @Published var bilibiliAccountName: String?
    @Published var qishuiAccountName: String?
    @Published var isSyncing = false
    @Published var syncStatusMessage: String?
    @Published var lastCloudSyncAt: Date?

    // WebDAV config
    @Published var webdavURL: String {
        didSet { UserDefaults.standard.set(webdavURL, forKey: "GlassMusic.webdav.url") }
    }
    @Published var webdavUsername: String {
        didSet { UserDefaults.standard.set(webdavUsername, forKey: "GlassMusic.webdav.user") }
    }
    @Published var webdavPassword: String {
        didSet { KeychainStore.save(webdavPassword, forKey: "GlassMusic.webdav.pass") }
    }

    init() {
        self.webdavURL = UserDefaults.standard.string(forKey: "GlassMusic.webdav.url") ?? ""
        self.webdavUsername = UserDefaults.standard.string(forKey: "GlassMusic.webdav.user") ?? ""
        self.webdavPassword = KeychainStore.read(forKey: "GlassMusic.webdav.pass") ?? ""
        refreshAuthStates()
    }

    func refreshAuthStates() {
        let sp = KeychainStore.read(forKey: LoginPlatform.spotify.keychainKey)
        isSpotifySignedIn = !(sp ?? "").isEmpty

        let ne = KeychainStore.readOrMigrate(
            keychainKey: LoginPlatform.netease.keychainKey,
            legacyDefaultsKey: "GlassMusic.plugin.netease.cookie"
        )
        isNetEaseSignedIn = !(ne ?? "").isEmpty

        let bili = KeychainStore.read(forKey: LoginPlatform.bilibili.keychainKey)
        isBilibiliSignedIn = !(bili ?? "").isEmpty

        let qishui = KeychainStore.read(forKey: LoginPlatform.qishui.keychainKey)
        isQishuiSignedIn = !(qishui ?? "").isEmpty

        let qq = KeychainStore.readOrMigrate(
            keychainKey: LoginPlatform.qq.keychainKey,
            legacyDefaultsKey: "GlassMusic.plugin.qq.cookie"
        )
        isQQSignedIn = !(qq ?? "").isEmpty
    }

    func saveCookie(_ cookie: String, for platform: LoginPlatform) {
        KeychainStore.save(cookie, forKey: platform.keychainKey)
        if platform == .bilibili {
            Task {
                await BilibiliCookieStore.shared.invalidate()
                await verifyBilibiliSession()
            }
        }
        refreshAuthStates()
    }

    /// Verifies that the stored Bilibili SESSDATA actually authenticates via `/x/web-interface/nav`.
    @discardableResult
    func verifyBilibiliSession() async -> Bool {
        guard let cookie = KeychainStore.read(forKey: LoginPlatform.bilibili.keychainKey), !cookie.isEmpty,
              let navURL = URL(string: "https://api.bilibili.com/x/web-interface/nav") else {
            bilibiliAccountName = nil
            return false
        }
        var navReq = AudioService.request(url: navURL, timeout: 8)
        navReq.setValue(BilibiliAudioResolver.desktopUA, forHTTPHeaderField: "User-Agent")
        navReq.setValue(cookie.contains("SESSDATA=") ? cookie : "SESSDATA=\(cookie)", forHTTPHeaderField: "Cookie")
        do {
            let (navData, _) = try await URLSession.shared.data(for: navReq)
            let navResp = try JSONDecoder().decode(BiliNavResponse.self, from: navData)
            if navResp.data?.isLogin == true, let uname = navResp.data?.uname, !uname.isEmpty {
                bilibiliAccountName = uname
                syncStatusMessage = "Bilibili 已验证登录：\(uname)"
                await AppLogger.shared.log(.audio, "Bilibili login verified as \(uname)")
                return true
            } else {
                bilibiliAccountName = nil
                syncStatusMessage = "Bilibili 登录态无效或已过期，请重新登录"
                await AppLogger.shared.log(.audio, "Bilibili login verification failed (isLogin=false)")
                return false
            }
        } catch {
            await AppLogger.shared.log(.audio, "Bilibili nav verify error: \(error.localizedDescription)")
            return false
        }
    }

    func signOut(_ platform: LoginPlatform) {
        KeychainStore.delete(forKey: platform.keychainKey)
        if platform == .spotify { spotifyAccountName = nil }
        if platform == .netease { neteaseAccountName = nil }
        if platform == .qishui { qishuiAccountName = nil }
        if platform == .bilibili {
            bilibiliAccountName = nil
            Task { await BilibiliCookieStore.shared.invalidate() }
        }
        refreshAuthStates()
    }

    // MARK: - Incremental Remote Playlist Refresh

    func refreshPlaylist(_ playlist: LocalPlaylist, in library: LibraryStore) async -> Int {
        guard let remoteSource = playlist.remoteSourceRaw, let remoteID = playlist.remoteID else {
            return playlist.tracks.count
        }
        switch remoteSource {
        case "netease":
            let tracks = await AggregatedSearchService.fetchNetEasePlaylistTracks(playlistID: remoteID)
            if !tracks.isEmpty {
                library.upsertSyncedPlaylist(id: playlist.id, name: playlist.name, tracks: tracks)
                return tracks.count
            }
        case "bilibili":
            let tracks = await fetchBilibiliFolderTracks(mediaID: remoteID)
            if !tracks.isEmpty {
                library.upsertSyncedPlaylist(id: playlist.id, name: playlist.name, tracks: tracks)
                return tracks.count
            }
        default:
            break
        }
        return playlist.tracks.count
    }

    // MARK: - Sync Bilibili Personal Favorite Folders

    func syncBilibiliFavorites(into library: LibraryStore) async -> String {
        guard let cookie = KeychainStore.read(forKey: LoginPlatform.bilibili.keychainKey), !cookie.isEmpty else {
            return "请先登录 Bilibili 账号"
        }
        isSyncing = true
        defer { isSyncing = false }

        // 1. Fetch current user's mid & nickname
        guard let navURL = URL(string: "https://api.bilibili.com/x/web-interface/nav") else { return "地址错误" }
        var navReq = AudioService.request(url: navURL, timeout: 8)
        navReq.setValue(BilibiliAudioResolver.desktopUA, forHTTPHeaderField: "User-Agent")
        navReq.setValue(cookie.contains("SESSDATA=") ? cookie : "SESSDATA=\(cookie)", forHTTPHeaderField: "Cookie")
        guard let (navData, _) = try? await URLSession.shared.data(for: navReq),
              let navResp = try? JSONDecoder().decode(BiliNavResponse.self, from: navData),
              let mid = navResp.data?.mid else {
            return "Bilibili 登录态已失效，请重新登录"
        }
        bilibiliAccountName = navResp.data?.uname

        // 2. Fetch created favorite folders
        guard let listURL = URL(string: "https://api.bilibili.com/x/v3/fav/folder/created/list-all?up_mid=\(mid)") else { return "地址错误" }
        var listReq = AudioService.request(url: listURL, timeout: 8)
        listReq.setValue(BilibiliAudioResolver.desktopUA, forHTTPHeaderField: "User-Agent")
        listReq.setValue(cookie.contains("SESSDATA=") ? cookie : "SESSDATA=\(cookie)", forHTTPHeaderField: "Cookie")
        guard let (listData, _) = try? await URLSession.shared.data(for: listReq),
              let listResp = try? JSONDecoder().decode(BiliFavListResponse.self, from: listData) else {
            return "未获取到 Bilibili 收藏夹"
        }

        let folders = (listResp.data?.list ?? []).prefix(8)
        var importedCount = 0
        for folder in folders {
            guard let fid = folder.id, let title = folder.title else { continue }
            let tracks = await fetchBilibiliFolderTracks(mediaID: String(fid))
            if !tracks.isEmpty {
                library.upsertSyncedPlaylist(id: "plugin:bilibili:\(fid)", name: "B站 · \(title)", tracks: tracks)
                importedCount += 1
            }
        }
        let msg = "已同步 \(importedCount) 个 Bilibili 收藏夹"
        syncStatusMessage = msg
        return msg
    }

    private func fetchBilibiliFolderTracks(mediaID: String) async -> [Track] {
        guard let url = URL(string: "https://api.bilibili.com/x/v3/fav/resource/list?media_id=\(mediaID)&pn=1&ps=40") else {
            return []
        }
        let cookie = await BilibiliCookieStore.shared.cookieHeader()
        var req = AudioService.request(url: url, timeout: 8)
        req.setValue(BilibiliAudioResolver.desktopUA, forHTTPHeaderField: "User-Agent")
        req.setValue(cookie, forHTTPHeaderField: "Cookie")
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let resp = try? JSONDecoder().decode(BiliFavResourceResponse.self, from: data) else {
            return []
        }
        return (resp.data?.medias ?? []).compactMap { m in
            guard let bvid = m.bvid, let title = m.title, !title.isEmpty, title != "已失效视频" else { return nil }
            let cover = m.cover?.replacingOccurrences(of: "http://", with: "https://")
            return Track(
                id: "bili:\(bvid)",
                title: title,
                artist: ArtistNormalizer.normalize(m.upper?.name ?? "Bilibili"),
                album: "B站收藏夹",
                duration: m.duration.map { TimeInterval($0) },
                artworkURL: cover.flatMap { URL(string: $0) }
            )
        }
    }

    // MARK: - Sync NetEase Personal Playlists via Logged-In Cookie

    func syncNetEasePersonalPlaylists(into library: LibraryStore) async -> String {
        guard let cookie = AudioService.neteaseCookieHeader() else {
            return "请先登录网易云账号"
        }
        isSyncing = true
        defer { isSyncing = false }

        guard let statusURL = URL(string: "https://music.163.com/api/nuser/account/get") else { return "地址错误" }
        var statusReq = AudioService.request(url: statusURL, timeout: 8)
        statusReq.setValue("https://music.163.com", forHTTPHeaderField: "Referer")
        statusReq.setValue(cookie, forHTTPHeaderField: "Cookie")
        guard let (accData, _) = try? await URLSession.shared.data(for: statusReq),
              let accResp = try? JSONDecoder().decode(NEAccountStatusResp.self, from: accData),
              let uid = accResp.profile?.userId else {
            return "网易云登录态已过期，请重新登录"
        }
        neteaseAccountName = accResp.profile?.nickname

        guard let plURL = URL(string: "https://music.163.com/api/user/playlist?uid=\(uid)&limit=30&offset=0") else { return "地址错误" }
        var plReq = AudioService.request(url: plURL, timeout: 8)
        plReq.setValue("https://music.163.com", forHTTPHeaderField: "Referer")
        plReq.setValue(cookie, forHTTPHeaderField: "Cookie")
        guard let (plData, _) = try? await URLSession.shared.data(for: plReq),
              let plResp = try? JSONDecoder().decode(NEUserPlaylistsResp.self, from: plData) else {
            return "获取网易云歌单列表失败"
        }

        let lists = (plResp.playlist ?? []).prefix(12)
        var synced = 0
        for pl in lists {
            guard let pid = pl.id, let name = pl.name else { continue }
            let tracks = await AggregatedSearchService.fetchNetEasePlaylistTracks(playlistID: String(pid))
            if !tracks.isEmpty {
                library.upsertSyncedPlaylist(id: "plugin:netease:\(pid)", name: name, tracks: tracks)
                synced += 1
            }
        }
        let msg = "已同步 \(synced) 个网易云歌单"
        syncStatusMessage = msg
        return msg
    }

    // MARK: - WebDAV Cross-Device Cloud Sync (Works on Unsigned/Sideloaded IPAs)

    var isWebDAVConfigured: Bool {
        !webdavURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !webdavUsername.isEmpty
    }

    func uploadLibraryToWebDAV(_ library: LibraryStore) async -> String {
        guard let targetURL = webdavFileURL(), let body = library.exportBackupJSON() else {
            return "请先配置有效的 WebDAV 地址"
        }
        isSyncing = true
        defer { isSyncing = false }

        var req = AudioService.request(url: targetURL, timeout: 15)
        req.httpMethod = "PUT"
        req.httpBody = body
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let auth = basicAuthHeader() {
            req.setValue(auth, forHTTPHeaderField: "Authorization")
        }
        do {
            let (_, resp) = try await URLSession.shared.data(for: req)
            if let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
                lastCloudSyncAt = Date()
                let msg = "WebDAV 云端备份成功"
                syncStatusMessage = msg
                return msg
            }
            let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
            return "WebDAV 上传失败 (HTTP \(code))"
        } catch {
            return "WebDAV 上传失败：\(error.localizedDescription)"
        }
    }

    func pullLibraryFromWebDAV(_ library: LibraryStore) async -> String {
        guard let targetURL = webdavFileURL() else {
            return "请先配置有效的 WebDAV 地址"
        }
        isSyncing = true
        defer { isSyncing = false }

        var req = AudioService.request(url: targetURL, timeout: 15)
        req.httpMethod = "GET"
        if let auth = basicAuthHeader() {
            req.setValue(auth, forHTTPHeaderField: "Authorization")
        }
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
                return "WebDAV 拉取失败 (HTTP \(code))"
            }
            if library.mergeBackupJSON(data) {
                lastCloudSyncAt = Date()
                let msg = "WebDAV 歌单与收藏已合并同步"
                syncStatusMessage = msg
                return msg
            }
            return "云端备份格式无法识别"
        } catch {
            return "WebDAV 拉取失败：\(error.localizedDescription)"
        }
    }

    private func webdavFileURL() -> URL? {
        var raw = webdavURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        if !raw.hasSuffix("/") { raw += "/" }
        return URL(string: raw + "glassmusic-library-sync.json")
    }

    private func basicAuthHeader() -> String? {
        let token = "\(webdavUsername):\(webdavPassword)"
        guard let data = token.data(using: .utf8) else { return nil }
        return "Basic \(data.base64EncodedString())"
    }
}

// MARK: - Decodables

private struct BiliNavResponse: Decodable {
    struct DataObj: Decodable { var isLogin: Bool?; var mid: Int?; var uname: String? }
    var data: DataObj?
}
private struct BiliFavListResponse: Decodable {
    struct Folder: Decodable { var id: Int?; var title: String? }
    struct DataObj: Decodable { var list: [Folder]? }
    var data: DataObj?
}
private struct BiliFavResourceResponse: Decodable {
    struct Upper: Decodable { var name: String? }
    struct Media: Decodable { var bvid: String?; var title: String?; var cover: String?; var duration: Int?; var upper: Upper? }
    struct DataObj: Decodable { var medias: [Media]? }
    var data: DataObj?
}
private struct NEAccountStatusResp: Decodable {
    struct Profile: Decodable { var userId: Int?; var nickname: String? }
    var profile: Profile?
}
private struct NEUserPlaylistsResp: Decodable {
    struct Item: Decodable { var id: Int?; var name: String? }
    var playlist: [Item]?
}
