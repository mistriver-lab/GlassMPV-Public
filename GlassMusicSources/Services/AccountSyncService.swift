import CryptoKit
import Foundation

// MARK: - Unified Account Login, Incremental Playlist Sync & WebDAV Cloud Sync

enum LoginPlatform: String, CaseIterable, Identifiable, Sendable {
    case spotify = "spotify"
    case youtube = "youtube"
    case bilibili = "bilibili"
    case netease = "netease"
    case qqMusic = "qq_music"
    case qishui = "qishui"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .spotify: return "Spotify"
        case .youtube: return "YouTube Music"
        case .bilibili: return "Bilibili"
        case .netease: return "网易云音乐"
        case .qqMusic: return "QQ音乐"
        case .qishui: return "汽水音乐"
        }
    }

    var loginURL: URL {
        switch self {
        case .spotify: return URL(string: "https://accounts.spotify.com/login?continue=https%3A%2F%2Fopen.spotify.com%2F")!
        case .youtube: return URL(string: "https://accounts.google.com/ServiceLogin?ltmpl=music&service=youtube&uilel=3&passive=true&continue=https%3A%2F%2Fwww.youtube.com%2Fsignin%3Faction_handle_signin%3Dtrue%26app%3Dm%26hl%3Dzh-CN%26next%3Dhttps%253A%252F%252Fmusic.youtube.com%252F%26noapp%3D1&hl=zh-CN")!
        case .bilibili: return URL(string: "https://passport.bilibili.com/login")!
        case .netease: return URL(string: "https://music.163.com/#/login")!
        case .qqMusic:
            return URL(string: "https://xui.ptlogin2.qq.com/cgi-bin/xlogin?appid=716027609&daid=383&style=33&login_text=%E7%99%BB%E5%BD%95&hide_title_bar=1&hide_border=1&target=self&s_url=https%3A%2F%2Fi.y.qq.com%2Fn2%2Fm%2Findex.html&pt_3rd_aid=100497308")!
        // 锚定 Coda 汽水登录方案：直接进入汽水音乐官方 Web 端（桌面模式），由 WKWebView 原生承载
        // 官方 bdms / msToken / 短信验证码 / 汽水扫码及 2046 安全验证，自动采集 qishui.com 会话 Cookie。
        case .qishui: return URL(string: "https://music.douyin.com/qishui")!
        }
    }

    /// Uses desktop browser mode for platforms with mobile "Download App" landing walls or QR flows.
    /// Qishui uses desktop mode so `music.douyin.com/qishui` opens the full web login modal
    /// instead of a mobile "Download App" landing wall.
    var prefersDesktopMode: Bool {
        switch self {
        case .bilibili, .qishui: return true
        case .spotify, .youtube, .netease, .qqMusic: return false
        }
    }

    var loginHint: String {
        switch self {
        case .spotify:
            return "请使用 Spotify 邮箱/密码或验证码登录（登录成功后自动捕获会话与 Token）"
        case .youtube:
            return "登录 YouTube Music 后自动共享给 WEB_REMIX 与播放器，突破风控拉取高码率纯音频流；也可点右侧「手动导入」粘贴 Cookie"
        case .bilibili:
            return "已启用桌面登录页，可使用密码或短信登录，完成后自动保存凭证"
        case .netease:
            return "推荐使用「扫码登录」免密码；也可切到「网页登录」"
        case .qqMusic:
            return "推荐使用「扫码登录」避开密码风控；也可点右侧「QQ号同步」免密拉取公开歌单"
        case .qishui:
            return "已直连汽水音乐官方 Web 登录页（原生承载安全验证），支持手机号验证码/扫码，也可点右侧「手动导入」粘贴 sessionid"
        }
    }

    var keychainKey: String {
        switch self {
        case .spotify: return "GlassMusic.spotify.cookie"
        case .youtube: return "GlassMusic.youtube.cookie"
        case .bilibili: return BilibiliCookieStore.sessdataKeychainKey
        case .netease: return "GlassMusic.netease.cookie"
        case .qqMusic: return "GlassMusic.qqmusic.cookie"
        case .qishui: return "GlassMusic.qishui.cookie"
        }
    }

    var requiredCookieNames: [String] {
        switch self {
        case .spotify: return ["sp_dc"]
        case .youtube: return ["SAPISID", "__Secure-3PAPISID", "__Secure-1PAPISID"]
        case .bilibili: return ["SESSDATA"]
        case .netease: return ["MUSIC_U"]
        case .qqMusic: return ["qm_keyst", "qqmusic_key", "p_skey", "skey"]
        case .qishui: return ["sessionid", "sessionid_ss", "sid_guard", "uid_tt"]
        }
    }

    var cookieDomains: [String] {
        switch self {
        case .spotify: return ["spotify.com"]
        // 严格只采集 .youtube.com 域 Cookie（含 LOGIN_INFO + SAPISID），严禁混入 .google.com Cookie 导致过早关窗与 401
        case .youtube: return ["youtube.com"]
        case .bilibili: return ["bilibili.com"]
        case .netease: return ["163.com"]
        case .qqMusic: return ["qq.com"]
        case .qishui: return ["douyin.com", "qishui.com"]
        }
    }

    var iconName: String {
        switch self {
        case .spotify: return "dot.radiowaves.left.and.right"
        case .youtube: return "play.rectangle.fill"
        case .bilibili: return "play.tv.fill"
        case .netease: return "cloud.fill"
        case .qqMusic: return "music.quarternote.3"
        case .qishui: return "bubbles.and.sparkles.fill"
        }
    }
}

/// Builds Google standard `SAPISIDHASH` authorization headers from a YouTube cookie string
/// so InnerTube `/youtubei/v1/player` requests authenticate cleanly and bypass `LOGIN_REQUIRED`.
enum YouTubeAuthHelper {
    nonisolated static func storedCookieHeader() -> String? {
        let raw = KeychainStore.read(forKey: LoginPlatform.youtube.keychainKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let raw, !raw.isEmpty else { return nil }
        return raw
    }

    nonisolated static func extractCookieValue(named name: String, from cookieHeader: String) -> String? {
        for part in cookieHeader.split(separator: ";") {
            let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
            if let eq = trimmed.firstIndex(of: "=") {
                let k = String(trimmed[..<eq]).trimmingCharacters(in: .whitespaces)
                if k == name {
                    let v = String(trimmed[trimmed.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
                    return v.isEmpty ? nil : v
                }
            }
        }
        return nil
    }

    nonisolated static func sapisidHashHeader(
        sapisid: String,
        origin: String = "https://www.youtube.com",
        timestamp: Int = Int(Date().timeIntervalSince1970),
        scheme: String = "SAPISIDHASH"
    ) -> String {
        let payload = "\(timestamp) \(sapisid) \(origin)"
        let digest = Insecure.SHA1.hash(data: Data(payload.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return "\(scheme) \(timestamp)_\(hex)"
    }

    nonisolated static func hasSAPISID(in cookieHeader: String? = storedCookieHeader()) -> Bool {
        guard let cookie = cookieHeader else { return false }
        return extractCookieValue(named: "SAPISID", from: cookie) != nil
            || extractCookieValue(named: "__Secure-3PAPISID", from: cookie) != nil
            || extractCookieValue(named: "__Secure-1PAPISID", from: cookie) != nil
    }

    /// True only when the stored YouTube cookie header contains a real `.youtube.com` signed-in session
    /// (both SAPISID-family key AND YouTube's `LOGIN_INFO` cookie — not premature `.google.com`-only cookies).
    nonisolated static func hasCompleteSession(in cookieHeader: String? = storedCookieHeader()) -> Bool {
        guard let cookie = cookieHeader, !cookie.isEmpty else { return false }
        return hasSAPISID(in: cookie) && extractCookieValue(named: "LOGIN_INFO", from: cookie) != nil
    }

    /// Safe cookie-key presence summary for diagnostics (never logs cookie values).
    nonisolated static func cookieAuthSummary(in cookieHeader: String? = storedCookieHeader()) -> String {
        guard let cookie = cookieHeader, !cookie.isEmpty else { return "empty" }
        let sapisid = hasSAPISID(in: cookie) ? "1" : "0"
        let loginInfo = extractCookieValue(named: "LOGIN_INFO", from: cookie) != nil ? "1" : "0"
        let psid = (extractCookieValue(named: "__Secure-1PSID", from: cookie) != nil
            || extractCookieValue(named: "__Secure-3PSID", from: cookie) != nil
            || extractCookieValue(named: "SID", from: cookie) != nil) ? "1" : "0"
        return "sapisid=\(sapisid),login=\(loginInfo),psid=\(psid)"
    }

    nonisolated static func authHeaders(
        origin: String = "https://www.youtube.com",
        cookieHeader: String? = storedCookieHeader(),
        timestamp: Int = Int(Date().timeIntervalSince1970)
    ) -> [String: String] {
        guard let cookie = cookieHeader, !cookie.isEmpty else { return [:] }
        var headers: [String: String] = [
            "Cookie": cookie,
            "Origin": origin,
            "X-Origin": origin,
            "Referer": "\(origin)/",
        ]
        var authParts: [String] = []
        if let sapisid = extractCookieValue(named: "SAPISID", from: cookie) {
            authParts.append(sapisidHashHeader(sapisid: sapisid, origin: origin, timestamp: timestamp, scheme: "SAPISIDHASH"))
        }
        if let p1 = extractCookieValue(named: "__Secure-1PAPISID", from: cookie) {
            authParts.append(sapisidHashHeader(sapisid: p1, origin: origin, timestamp: timestamp, scheme: "SAPISID1PHASH"))
        }
        if let p3 = extractCookieValue(named: "__Secure-3PAPISID", from: cookie) {
            authParts.append(sapisidHashHeader(sapisid: p3, origin: origin, timestamp: timestamp, scheme: "SAPISID3PHASH"))
        }
        if !authParts.isEmpty {
            headers["Authorization"] = authParts.joined(separator: " ")
            headers["X-Goog-AuthUser"] = "0"
        }
        return headers
    }
}

@MainActor
final class AccountSyncManager: ObservableObject {
    static let shared = AccountSyncManager()

    @Published var isSpotifySignedIn = false
    @Published var isYouTubeSignedIn = false
    @Published var isYouTubeSessionIncomplete = false
    @Published var isNetEaseSignedIn = false
    @Published var isBilibiliSignedIn = false
    @Published var isQQMusicSignedIn = false
    @Published var isQishuiSignedIn = false
    @Published var spotifyAccountName: String?
    @Published var youtubeAccountName: String?
    @Published var neteaseAccountName: String?
    @Published var bilibiliAccountName: String?
    @Published var qqAccountName: String?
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

        let yt = KeychainStore.read(forKey: LoginPlatform.youtube.keychainKey)
        let ytNonEmpty = !(yt ?? "").isEmpty
        isYouTubeSignedIn = ytNonEmpty
        isYouTubeSessionIncomplete = ytNonEmpty && !YouTubeAuthHelper.hasCompleteSession(in: yt)

        let ne = KeychainStore.readOrMigrate(
            keychainKey: LoginPlatform.netease.keychainKey,
            legacyDefaultsKey: "GlassMusic.plugin.netease.cookie"
        )
        isNetEaseSignedIn = !(ne ?? "").isEmpty

        let bili = KeychainStore.read(forKey: LoginPlatform.bilibili.keychainKey)
        isBilibiliSignedIn = !(bili ?? "").isEmpty

        let qq = KeychainStore.read(forKey: LoginPlatform.qqMusic.keychainKey)
        isQQMusicSignedIn = !(qq ?? "").isEmpty

        let qishui = KeychainStore.read(forKey: LoginPlatform.qishui.keychainKey)
        isQishuiSignedIn = !(qishui ?? "").isEmpty
    }

    func saveCookie(_ cookie: String, for platform: LoginPlatform) {
        KeychainStore.save(cookie, forKey: platform.keychainKey)
        if platform == .youtube {
            YouTubeWebExtractor.clearStoredWebCookies()
        } else if platform == .bilibili {
            Task {
                await BilibiliCookieStore.shared.invalidate()
                await verifyBilibiliSession()
            }
        } else if platform == .qishui {
            Task {
                await verifyQishuiSession()
            }
        }
        refreshAuthStates()
    }

    /// Verifies Qishui session cookie via Luna PC user info endpoint and populates `qishuiAccountName`.
    @discardableResult
    func verifyQishuiSession() async -> Bool {
        guard let cookie = KeychainStore.read(forKey: LoginPlatform.qishui.keychainKey), !cookie.isEmpty else {
            qishuiAccountName = nil
            return false
        }
        if let nickname = await QishuiSyncPlugin.verifySession(cookie: cookie) {
            qishuiAccountName = nickname
            syncStatusMessage = "汽水音乐已验证登录：\(nickname)"
            await AppLogger.shared.log(.account, "Qishui login verified as \(nickname)")
            return true
        }
        let hasSessionCookie = cookie.contains("sessionid=") || cookie.contains("sessionid_ss=")
        await AppLogger.shared.log(.account, "Qishui profile verify returned empty (hasSession=\(hasSessionCookie))")
        return hasSessionCookie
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
        if platform == .youtube {
            youtubeAccountName = nil
            YouTubeWebExtractor.clearStoredWebCookies()
        }
        if platform == .netease { neteaseAccountName = nil }
        if platform == .qqMusic { qqAccountName = nil }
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

    // MARK: - Sync QQ Music Personal Playlists via Logged-In Cookie

    func syncQQMusicPersonalPlaylists(into library: LibraryStore) async -> String {
        guard let cookie = KeychainStore.read(forKey: LoginPlatform.qqMusic.keychainKey), !cookie.isEmpty else {
            return "请先登录 QQ 音乐账号"
        }
        isSyncing = true
        defer { isSyncing = false }

        let uin = extractCookieValue(named: "uin", from: cookie)
            ?? extractCookieValue(named: "p_uin", from: cookie)
            ?? extractCookieValue(named: "wxuin", from: cookie)
        let numericUin = (uin ?? "").filter(\.isNumber)
        guard !numericUin.isEmpty else {
            return "未从 QQ 音乐凭证中读取到用户 UIN，请重新登录或在资料库粘贴歌单链接导入"
        }

        let playlists = await QQMusicSyncPlugin.fetchUserPlaylists(uin: numericUin, cookie: cookie)
        guard !playlists.isEmpty else {
            return "未获取到 QQ 音乐个人歌单，可尝试在资料库直接粘贴歌单链接导入"
        }
        var synced = 0
        var totalTracks = 0
        for pl in playlists.prefix(12) {
            if let detail = await QQMusicSyncPlugin.fetchPlaylistTracks(playlistID: pl.id, cookie: cookie),
               !detail.tracks.isEmpty {
                library.upsertSyncedPlaylist(id: "plugin:qq:\(pl.id)", name: detail.name, tracks: detail.tracks)
                synced += 1
                totalTracks += detail.tracks.count
            }
        }
        let msg = synced > 0
            ? "已同步 \(synced) 个 QQ 音乐歌单（共 \(totalTracks) 首）"
            : "获取到 QQ 音乐歌单但曲目为空，请检查登录状态或粘贴链接导入"
        syncStatusMessage = msg
        return msg
    }

    // MARK: - Unified Cross-Platform Like Sync (Coda-style Aggregate + Live Writeback)

    /// 实时把本地红心/取消红心同步到网易云音乐（仅当已登录且曲目具备/可匹配网易云 ID）。
    @discardableResult
    func syncNetEaseLikeStatus(track: Track, like: Bool) async -> Bool {
        guard isNetEaseSignedIn, let cookie = AudioService.neteaseCookieHeader() else { return false }
        var songID: String?
        if track.id.hasPrefix("netease:") {
            let raw = String(track.id.dropFirst("netease:".count)).filter(\.isNumber)
            if !raw.isEmpty { songID = raw }
        }
        if songID == nil {
            let candidates = await AggregatedSearchService.searchNetEaseSongs(query: "\(track.title) \(track.artist)", limit: 5)
            let normTitle = track.title.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            if let hit = candidates.first(where: { $0.title.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) == normTitle }) {
                let raw = String(hit.id.dropFirst("netease:".count)).filter(\.isNumber)
                if !raw.isEmpty { songID = raw }
            }
        }
        guard let sid = songID,
              let url = URL(string: "https://music.163.com/api/radio/like?alg=itembased&trackId=\(sid)&like=\(like ? "true" : "false")&time=25") else {
            return false
        }
        var req = AudioService.request(url: url, timeout: 8)
        req.httpMethod = "POST"
        req.setValue("https://music.163.com", forHTTPHeaderField: "Referer")
        req.setValue(cookie, forHTTPHeaderField: "Cookie")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (json["code"] as? Int) == 200 else {
            return false
        }
        await AppLogger.shared.log(.account, "NetEase like writeback ok: \(track.displayTitle) like=\(like) id=\(sid)")
        return true
    }

    /// 聚合同步所有已登录平台的「我喜欢 / 已点赞」歌曲到本地资料库（Spotify 双向 + 网易云/QQ/汽水拉取去重合并）。
    @discardableResult
    func syncAllPlatformLikes(library: LibraryStore, spotify: SpotifyService) async -> String {
        isSyncing = true
        defer { isSyncing = false }

        var parts: [String] = []
        var totalAdded = 0

        // 1. Spotify（双向同步）
        if spotify.isLoggedIn || isSpotifySignedIn {
            let spMsg = await spotify.syncLikesBothWays(library: library)
            parts.append(spMsg)
        }

        // 2. 网易云音乐（「我喜欢的音乐」specialType == 5 或首位喜欢歌单）
        if isNetEaseSignedIn, let cookie = AudioService.neteaseCookieHeader(),
           let statusURL = URL(string: "https://music.163.com/api/nuser/account/get") {
            var statusReq = AudioService.request(url: statusURL, timeout: 8)
            statusReq.setValue("https://music.163.com", forHTTPHeaderField: "Referer")
            statusReq.setValue(cookie, forHTTPHeaderField: "Cookie")
            if let (accData, _) = try? await URLSession.shared.data(for: statusReq),
               let accResp = try? JSONDecoder().decode(NEAccountStatusResp.self, from: accData),
               let uid = accResp.profile?.userId {
                neteaseAccountName = accResp.profile?.nickname
                if let plURL = URL(string: "https://music.163.com/api/user/playlist?uid=\(uid)&limit=10&offset=0") {
                    var plReq = AudioService.request(url: plURL, timeout: 8)
                    plReq.setValue("https://music.163.com", forHTTPHeaderField: "Referer")
                    plReq.setValue(cookie, forHTTPHeaderField: "Cookie")
                    if let (plData, _) = try? await URLSession.shared.data(for: plReq),
                       let plResp = try? JSONDecoder().decode(NEUserPlaylistsResp.self, from: plData),
                       let fav = (plResp.playlist ?? []).first(where: { $0.specialType == 5 || ($0.name?.contains("喜欢") ?? false) }) ?? plResp.playlist?.first,
                       let pid = fav.id {
                        let tracks = await AggregatedSearchService.fetchNetEasePlaylistTracks(playlistID: String(pid))
                        if !tracks.isEmpty {
                            let added = library.mergeLikedFromRemote(tracks)
                            totalAdded += added
                            parts.append("网易云 +\(added)/\(tracks.count)")
                        }
                    }
                }
            }
        }

        // 3. QQ 音乐（「我喜欢」歌单）
        if isQQMusicSignedIn, let cookie = KeychainStore.read(forKey: LoginPlatform.qqMusic.keychainKey), !cookie.isEmpty {
            let uin = (extractCookieValue(named: "uin", from: cookie)
                ?? extractCookieValue(named: "p_uin", from: cookie)
                ?? extractCookieValue(named: "wxuin", from: cookie) ?? "").filter(\.isNumber)
            if !uin.isEmpty {
                let playlists = await QQMusicSyncPlugin.fetchUserPlaylists(uin: uin, cookie: cookie)
                if let fav = playlists.first(where: { $0.name.contains("喜欢") || $0.name.contains("红心") }) ?? playlists.first,
                   let detail = await QQMusicSyncPlugin.fetchPlaylistTracks(playlistID: fav.id, cookie: cookie),
                   !detail.tracks.isEmpty {
                    let added = library.mergeLikedFromRemote(detail.tracks)
                    totalAdded += added
                    parts.append("QQ音乐 +\(added)/\(detail.tracks.count)")
                }
            }
        }

        // 4. 汽水音乐（「我喜欢 / 收藏」）
        if isQishuiSignedIn, let cookie = KeychainStore.read(forKey: LoginPlatform.qishui.keychainKey), !cookie.isEmpty {
            let personal = await QishuiSyncPlugin.fetchPersonalPlaylists(cookie: cookie)
            if let fav = personal.first(where: { $0.name.contains("喜欢") || $0.name.contains("收藏") }) ?? personal.first,
               !fav.tracks.isEmpty {
                let added = library.mergeLikedFromRemote(fav.tracks)
                totalAdded += added
                parts.append("汽水 +\(added)/\(fav.tracks.count)")
            }
        }

        // 5. YouTube Music（「喜欢的音乐」FEmusic_liked_videos）
        if isYouTubeSignedIn && YouTubeAuthHelper.hasSAPISID() {
            let ytLiked = await YouTubeSyncPlugin.fetchLikedSongs(limit: 50)
            if !ytLiked.isEmpty {
                let added = library.mergeLikedFromRemote(ytLiked)
                totalAdded += added
                parts.append("YouTube +\(added)/\(ytLiked.count)")
            }
        }

        let summary = parts.isEmpty
            ? "未检测到已登录平台，请先在账号管理中登录"
            : "聚合喜欢同步完成（新增 \(totalAdded) 首）：\(parts.joined(separator: " · "))"
        syncStatusMessage = summary
        await AppLogger.shared.log(.account, summary)
        return summary
    }

    // MARK: - Sync YouTube Music Personal Liked Songs & Playlists

    func syncYouTubeLibrary(into library: LibraryStore) async -> String {
        guard isYouTubeSignedIn, YouTubeAuthHelper.hasSAPISID() else {
            return "请先登录 YouTube Music 账号"
        }
        isSyncing = true
        defer { isSyncing = false }

        async let likedTask = YouTubeSyncPlugin.fetchLikedSongs(limit: 60)
        async let playlistsTask = YouTubeSyncPlugin.fetchAccountPlaylists(limit: 8)
        let (liked, playlists) = await (likedTask, playlistsTask)

        var syncedPlaylists = 0
        var totalTracks = 0
        if !liked.isEmpty {
            _ = library.mergeLikedFromRemote(liked)
            library.upsertSyncedPlaylist(id: "plugin:youtube:liked", name: "YouTube · 喜欢的音乐", tracks: liked)
            syncedPlaylists += 1
            totalTracks += liked.count
        }
        for pl in playlists {
            library.upsertSyncedPlaylist(id: "plugin:youtube:\(pl.id)", name: "YouTube · \(pl.name)", tracks: pl.tracks)
            syncedPlaylists += 1
            totalTracks += pl.tracks.count
        }

        let msg = syncedPlaylists > 0
            ? "已同步 \(syncedPlaylists) 个 YouTube Music 歌单（共 \(totalTracks) 首）"
            : "未拉取到 YouTube Music 个人歌单，请检查登录态或代理后重试"
        syncStatusMessage = msg
        await AppLogger.shared.log(.account, msg)
        return msg
    }

    // MARK: - Sync Qishui Music Personal & Hot Feed

    func syncQishuiPlaylists(into library: LibraryStore) async -> String {
        isSyncing = true
        defer { isSyncing = false }
        let cookie = KeychainStore.read(forKey: LoginPlatform.qishui.keychainKey) ?? ""
        var syncedCount = 0
        var totalTracks = 0

        if !cookie.isEmpty {
            let personal = await QishuiSyncPlugin.fetchPersonalPlaylists(cookie: cookie)
            for pl in personal.prefix(12) {
                if !pl.tracks.isEmpty {
                    library.upsertSyncedPlaylist(id: "plugin:qishui:\(pl.id)", name: "汽水 · \(pl.name)", tracks: pl.tracks)
                    syncedCount += 1
                    totalTracks += pl.tracks.count
                }
            }
        }

        let hotTracks = await QishuiSyncPlugin.fetchHotChartTracks(limit: 30)
        if !hotTracks.isEmpty {
            library.upsertSyncedPlaylist(id: "plugin:qishui:hot", name: "汽水音乐 · 热门歌单", tracks: hotTracks)
            syncedCount += 1
            totalTracks += hotTracks.count
        }
        if syncedCount > 0 {
            let msg = "已同步 \(syncedCount) 个汽水音乐歌单（共 \(totalTracks) 首）· 支持在资料库粘贴任意汽水歌单链接导入"
            syncStatusMessage = msg
            return msg
        }
        return "汽水音乐暂未拉取到歌单，请在资料库粘贴汽水分享链接导入"
    }

    private func extractCookieValue(named name: String, from header: String) -> String? {
        for part in header.split(separator: ";") {
            let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("\(name)=") {
                return String(trimmed.dropFirst(name.count + 1))
            }
        }
        return nil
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
        guard let url = URL(string: raw + "glassmusic-library-sync.json"),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" else {
            return nil
        }
        return url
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
    struct Item: Decodable { var id: Int?; var name: String?; var specialType: Int? }
    var playlist: [Item]?
}
