import SwiftUI

// MARK: - Plugin Center View (Spotube-style Modular Sync & Provider Hub)

struct PluginsCenterView: View {
    @EnvironmentObject private var plugins: PluginManager
    @EnvironmentObject private var spotify: SpotifyService
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: AudioPlayerManager
    @StateObject private var accounts = AccountSyncManager.shared
    @StateObject private var extensions = GlassExtensionManager.shared
    @Environment(\.openURL) private var openURL

    @State private var selectedPlugin: MusicPluginInfo?
    @State private var loginPlatform: LoginPlatform?
    @State private var repoURLInput: String = ""
    @State private var sourceOrder: [AudioService.ResolvedSource] = AudioSourcePriorityStore.allOrdered()
    @State private var disabledSources: Set<AudioService.ResolvedSource> = AudioSourcePriorityStore.disabledSources()
    @State private var allowYouTubeVideoFallback: Bool = AudioSourcePriorityStore.allowYouTubeVideoFallback
    @State private var pinnedCount: Int = PinnedSourceStore.allPinned().count
    @State private var statusBanner: String?

    var body: some View {
        List {
            if let msg = statusBanner ?? extensions.statusMessage ?? accounts.syncStatusMessage ?? plugins.syncStatusMessage {
                Section {
                    HStack(spacing: 10) {
                        if plugins.isSyncing || accounts.isSyncing || extensions.isWorking {
                            ProgressView()
                        } else {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(Color.appleMusicPink)
                        }
                        Text(msg)
                            .font(.footnote)
                    }
                }
            }

            // MARK: 一键账号登录与歌单同步（Keychain 安全存储）
            Section {
                ForEach(LoginPlatform.allCases) { platform in
                    let signedIn = isSignedIn(platform)
                    HStack(spacing: 12) {
                        Image(systemName: platform.iconName)
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                            .background(platformColor(platform), in: RoundedRectangle(cornerRadius: 9, style: .continuous))

                        VStack(alignment: .leading, spacing: 2) {
                            Text(platform.title)
                                .font(.headline)
                            Text(accountSubtitle(platform))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if signedIn {
                            if platform == .youtube && accounts.isYouTubeSessionIncomplete {
                                Button("重新登录") {
                                    loginPlatform = .youtube
                                }
                                .buttonStyle(WhitePillButtonStyle())
                                .controlSize(.small)
                                .tint(.orange)
                            } else {
                                Button("同步歌单") {
                                    Task {
                                        switch platform {
                                        case .netease:
                                            statusBanner = await accounts.syncNetEasePersonalPlaylists(into: library)
                                        case .bilibili:
                                            statusBanner = await accounts.syncBilibiliFavorites(into: library)
                                        case .spotify:
                                            statusBanner = await spotify.syncPersonalPlaylists(into: library)
                                        case .youtube:
                                            statusBanner = "YouTube 完整会话已就绪（含 LOGIN_INFO + SAPISID），已用于解锁音频播放"
                                        case .qqMusic:
                                            statusBanner = await accounts.syncQQMusicPersonalPlaylists(into: library)
                                        case .qishui:
                                            statusBanner = await accounts.syncQishuiPlaylists(into: library)
                                        }
                                    }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .tint(Color.appleMusicPink)
                            }
                            Button("退出", role: .destructive) {
                                accounts.signOut(platform)
                                if platform == .spotify {
                                    spotify.signOut()
                                }
                                statusBanner = "已退出 \(platform.title)"
                            }
                            .buttonStyle(.borderless)
                            .font(.caption)
                        } else {
                            Button("一键登录") {
                                loginPlatform = platform
                            }
                            .buttonStyle(WhitePillButtonStyle())
                            .controlSize(.small)
                            .tint(Color.appleMusicPink)
                        }
                    }
                    .padding(.vertical, 2)
                }
            } header: {
                Text("账号登录与个人歌单同步")
            } footer: {
                Text("支持 App 内置安全网页登录，凭证加密保存于 iOS Keychain（不存明文），登录后可直接同步个人歌单并解锁更高音质。")
            }

            // MARK: Spotube 双层音源优先级与平台说明
            Section {
                ForEach(Array(sourceOrder.enumerated()), id: \.element) { idx, src in
                    let isOn = !disabledSources.contains(src)
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text("\(idx + 1). \(src.label)")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(isOn ? Color.primary : Color.secondary)
                                if src == .bilibili || src == .youtube {
                                    Text("主力")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(.black)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.appleMusicPink, in: Capsule())
                                }
                            }
                            Text(sourceDescription(src))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if idx > 0 {
                            Button("置顶") {
                                withAnimation {
                                    sourceOrder.remove(at: idx)
                                    sourceOrder.insert(src, at: 0)
                                    AudioSourcePriorityStore.saveOrder(sourceOrder)
                                    AudioSourcePriorityStore.setEnabled(true, for: src)
                                    disabledSources = AudioSourcePriorityStore.disabledSources()
                                }
                                if src == .youtube && !NetworkRegionStore.shared.isOverseasAvailable {
                                    statusBanner = "已将 YouTube 置顶，但当前网络被识别为国内直连；请在设置→网络与地区中切换「强制开启海外源」或启用代理"
                                } else {
                                    statusBanner = "已将「\(src.label)」设为首选音源并立即生效"
                                }
                                player.reloadCurrentTrackWithNewPriority()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                            .tint(Color.appleMusicPink)
                        }
                        Toggle("", isOn: Binding(
                            get: { isOn },
                            set: { newVal in
                                AudioSourcePriorityStore.setEnabled(newVal, for: src)
                                disabledSources = AudioSourcePriorityStore.disabledSources()
                                if newVal && src == .youtube && !NetworkRegionStore.shared.isOverseasAvailable {
                                    statusBanner = "已启用 YouTube，但当前网络被识别为国内直连；请在设置→网络与地区中切换「强制开启海外源」或启用代理"
                                } else {
                                    statusBanner = newVal ? "已启用 \(src.label) 音源" : "已停用 \(src.label) 音源"
                                }
                            }
                        ))
                        .labelsHidden()
                        .tint(Color(white: 0.45))
                    }
                }
                .onMove { from, to in
                    sourceOrder.move(fromOffsets: from, toOffset: to)
                    AudioSourcePriorityStore.saveOrder(sourceOrder)
                    player.reloadCurrentTrackWithNewPriority()
                }

                if !disabledSources.contains(.youtube) {
                    Toggle(isOn: Binding(
                        get: { allowYouTubeVideoFallback },
                        set: { newVal in
                            allowYouTubeVideoFallback = newVal
                            AudioSourcePriorityStore.allowYouTubeVideoFallback = newVal
                            statusBanner = newVal
                                ? "已开启 YouTube 普通视频备选：YTM 单曲未命中时可回退视频/MV"
                                : "已开启仅 YTM 官方单曲：未命中时自动切至下一音源，不回退视频"
                            player.reloadCurrentTrackWithNewPriority()
                        }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("YouTube 允许回退普通视频（MV）")
                                .font(.subheadline)
                            Text(allowYouTubeVideoFallback
                                 ? "优先 YTM 官方单曲，未命中时作为备选回退普通视频"
                                 : "仅播 YTM 官方单曲，未命中时跳过视频、顺延下一音源")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .tint(Color.appleMusicPink)
                }

                if pinnedCount > 0 {
                    Button(role: .destructive) {
                        PinnedSourceStore.clearAll()
                        pinnedCount = 0
                        statusBanner = "已清空所有单曲换源记忆"
                    } label: {
                        HStack {
                            Label("清除单曲换源记忆（已记住 \(pinnedCount) 首）", systemImage: "pin.slash")
                            Spacer()
                        }
                    }
                }
            } header: {
                Text("播放音源优先级（对标 Spotube 双层解耦）")
            } footer: {
                Text("目录发现与音频播放完全解耦：可上下拖动调整匹配顺序，系统自动过滤伴奏与试听片段，手动换源后自动为该曲永久记忆。")
            }

            // MARK: 扩展中心（账号数据与播放音源彻底分离）
            Section {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(extensions.isOfficialAggregatorInstalled ? "GlassMusic 官方扩展源" : "官方免登录聚合音源")
                            .font(.subheadline.weight(.semibold))
                        Text(extensions.isOfficialAggregatorInstalled
                             ? "已安装官方聚合音源，可随时检查热更新"
                             : "一键订阅官方源并安装免登录多通道播放音源")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(extensions.isOfficialAggregatorInstalled ? "检查更新" : "一键安装") {
                        Task {
                            do {
                                if extensions.isOfficialAggregatorInstalled {
                                    _ = try await extensions.syncOfficialRepository()
                                } else {
                                    _ = try await extensions.installOfficialAggregator()
                                }
                                statusBanner = extensions.statusMessage
                            } catch {
                                statusBanner = error.localizedDescription
                            }
                        }
                    }
                    .buttonStyle(WhitePillButtonStyle())
                    .controlSize(.small)
                    .tint(Color.appleMusicPink)
                    .disabled(extensions.isWorking)
                }
                .padding(.vertical, 2)

                HStack(spacing: 8) {
                    TextField("粘贴扩展源 index.json 地址", text: $repoURLInput)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    Button("订阅") {
                        let target = repoURLInput
                        Task {
                            do {
                                _ = try await extensions.addOrRefreshRepository(urlString: target)
                                repoURLInput = ""
                                statusBanner = extensions.statusMessage
                            } catch {
                                statusBanner = error.localizedDescription
                            }
                        }
                    }
                    .buttonStyle(WhitePillButtonStyle())
                    .controlSize(.small)
                    .tint(Color.appleMusicPink)
                    .disabled(repoURLInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || extensions.isWorking)
                }

                if !extensions.audioSourceExtensions.isEmpty {
                    ForEach(Array(extensions.audioSourceExtensions.enumerated()), id: \.element.id) { idx, ext in
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(ext.manifest.displayName)
                                        .font(.subheadline.weight(.semibold))
                                    Text(ext.manifest.isStandaloneAudioSource ? "纯音源·免登录" : "音源轨道")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(.black)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.appleMusicPink, in: Capsule())
                                }
                                Text("v\(ext.manifest.version)\(ext.manifest.author.map { " · \($0)" } ?? "")")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if idx > 0 {
                                Button("置顶") {
                                    extensions.moveAudioExtensionToTop(id: ext.id)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            }
                            Toggle("", isOn: Binding(
                                get: { ext.isAudioEnabled },
                                set: { extensions.setAudioEnabled($0, for: ext.id) }
                            ))
                            .labelsHidden()
                            .tint(Color.appleMusicPink)
                        }
                        .swipeActions(edge: .trailing) {
                            Button("卸载", role: .destructive) {
                                extensions.uninstall(id: ext.id)
                            }
                        }
                    }
                }

                if !extensions.catalogExtensions.isEmpty {
                    ForEach(extensions.catalogExtensions) { ext in
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(ext.manifest.displayName)
                                        .font(.subheadline.weight(.semibold))
                                    Text("账号与曲库")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.indigo, in: Capsule())
                                }
                                Text("v\(ext.manifest.version) · 仅管歌单与目录，不强绑播放源")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Toggle("", isOn: Binding(
                                get: { ext.isCatalogEnabled },
                                set: { extensions.setCatalogEnabled($0, for: ext.id) }
                            ))
                            .labelsHidden()
                            .tint(.indigo)
                        }
                        .swipeActions(edge: .trailing) {
                            Button("卸载", role: .destructive) {
                                extensions.uninstall(id: ext.id)
                            }
                        }
                    }
                }

                ForEach(extensions.repositories) { repo in
                    DisclosureGroup("\(repo.name)（\(repo.entries.count) 个扩展）") {
                        ForEach(repo.entries) { entry in
                            let installedExt = extensions.installed.first { $0.id == entry.id }
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(entry.name) v\(entry.version)")
                                        .font(.subheadline.weight(.medium))
                                    if let desc = entry.description, !desc.isEmpty {
                                        Text(desc)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                    }
                                }
                                Spacer()
                                Button(installedExt == nil ? "安装" : (installedExt?.manifest.version == entry.version ? "重装" : "更新")) {
                                    Task {
                                        do {
                                            _ = try await extensions.install(entry: entry, from: repo.url)
                                            statusBanner = extensions.statusMessage
                                        } catch {
                                            statusBanner = error.localizedDescription
                                        }
                                    }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .tint(Color.appleMusicPink)
                                .disabled(extensions.isWorking)
                            }
                        }
                        HStack(spacing: 16) {
                            Button("刷新此源") {
                                Task {
                                    do {
                                        _ = try await extensions.addOrRefreshRepository(urlString: repo.url)
                                        statusBanner = extensions.statusMessage
                                    } catch {
                                        statusBanner = error.localizedDescription
                                    }
                                }
                            }
                            .font(.caption)
                            .disabled(extensions.isWorking)

                            Button("移除此订阅源", role: .destructive) {
                                extensions.removeRepository(url: repo.url)
                            }
                            .font(.caption)
                        }
                    }
                }
            } header: {
                Text("扩展中心（账号数据与播放音源分离）")
            } footer: {
                Text("支持用户自主订阅标准 JSON 扩展源：账号曲库与播放音源各自独立开关，所有扩展流均经过宿主 4 层真实性探测与胜出源记忆。")
            }

            // MARK: WebDAV 跨设备云同步
            Section {
                TextField("WebDAV 目录地址（如坚果云 / Alist）", text: $accounts.webdavURL)
                    .keyboardType(.URL)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                TextField("用户名 / 邮箱", text: $accounts.webdavUsername)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                SecureField("应用密码（存 Keychain）", text: $accounts.webdavPassword)
                HStack(spacing: 12) {
                    Button {
                        Task { statusBanner = await accounts.uploadLibraryToWebDAV(library) }
                    } label: {
                        Label("备份到云端", systemImage: "icloud.and.arrow.up")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(WhitePillButtonStyle())
                    .tint(Color.appleMusicPink)
                    .disabled(!accounts.isWebDAVConfigured || accounts.isSyncing)

                    Button {
                        Task { statusBanner = await accounts.pullLibraryFromWebDAV(library) }
                    } label: {
                        Label("从云端合并", systemImage: "icloud.and.arrow.down")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(!accounts.isWebDAVConfigured || accounts.isSyncing)
                }
            } header: {
                Text("WebDAV 跨设备云同步")
            } footer: {
                Text("专为无签自签 IPA 打造，无需 iCloud 付费容器即可跨设备双向同步所有歌单、红心收藏与黑名单。")
            }

            // MARK: 高级平台配置（折叠收纳，避免「插件」干扰日常使用）
            Section {
                DisclosureGroup("高级平台配置") {
                    ForEach(PluginManager.builtInPlugins) { plugin in
                        Button {
                            selectedPlugin = plugin
                        } label: {
                            HStack(spacing: 14) {
                                Image(systemName: plugin.systemIcon)
                                    .font(.system(size: 18, weight: .semibold))
                                    .foregroundStyle(Color.white)
                                    .frame(width: 38, height: 38)
                                    .background(iconColor(for: plugin.id), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(plugin.name)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.primary)
                                        Spacer()
                                        Text(statusBadge(for: plugin.id))
                                            .font(.caption2.bold())
                                            .foregroundStyle(isConnected(plugin.id) ? Color.green : Color.secondary)
                                    }
                                    Text(plugin.subtitle)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                                Image(systemName: "chevron.right")
                                    .font(.caption.bold())
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.vertical, 3)
                        }
                    }
                }
            } footer: {
                Text("平台发现与歌单同步底层引擎默认自动运行，一般无需手动配置。")
            }
        }
        .navigationTitle("账号与音源管理")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                EditButton()
            }
        }
        .sheet(item: $selectedPlugin) { plugin in
            PluginConfigSheet(plugin: plugin)
        }
        .sheet(item: $loginPlatform) { platform in
            WebLoginSheet(
                platform: platform,
                customStartURL: platform == .spotify ? spotify.inAppPKCEAuthorizationURL() : nil,
                finishURLPrefixes: platform == .spotify ? [SpotifyConfig.loopbackRedirectURI] : []
            ) { result in
                if !result.cookieHeader.isEmpty {
                    accounts.saveCookie(result.cookieHeader, for: platform)
                }
                if platform == .spotify {
                    statusBanner = "正在换取 Spotify PKCE 授权令牌并同步账号信息…"
                    Task {
                        let ok: Bool
                        if let code = result.spotifyAuthCode, !code.isEmpty {
                            ok = await spotify.handleInAppPKCECallback(
                                code: code,
                                state: result.spotifyAuthState,
                                capturedCookie: result.cookieHeader
                            )
                        } else {
                            ok = await spotify.applyWebSession(
                                accessToken: result.spotifyAccessToken,
                                clientToken: result.spotifyClientToken,
                                expiresAtMs: result.spotifyExpiresAtMs,
                                spDcCookie: result.cookieHeader
                            )
                        }
                        if ok {
                            accounts.spotifyAccountName = spotify.userProfile?.displayName ?? spotify.userProfile?.id
                            statusBanner = "Spotify 登录成功：\(accounts.spotifyAccountName ?? "已连接")"
                        } else {
                            statusBanner = "已保存 Spotify 会话，正在后台重试令牌同步"
                        }
                    }
                } else if platform == .youtube {
                    if YouTubeAuthHelper.hasCompleteSession(in: result.cookieHeader) {
                        statusBanner = "YouTube 完整会话已验证保存（含 LOGIN_INFO + SAPISID）"
                    } else {
                        statusBanner = "已保存 YouTube Cookie，但缺少 LOGIN_INFO，若播放仍受限请重新网页登录至 YouTube 首页"
                    }
                } else {
                    statusBanner = "\(platform.title) 登录成功，凭证已安全保存至 Keychain"
                }
            }
        }
        .onAppear {
            accounts.refreshAuthStates()
            pinnedCount = PinnedSourceStore.allPinned().count
        }
    }

    private func isSignedIn(_ platform: LoginPlatform) -> Bool {
        switch platform {
        case .spotify: return accounts.isSpotifySignedIn || spotify.isLoggedIn
        case .youtube: return accounts.isYouTubeSignedIn
        case .netease: return accounts.isNetEaseSignedIn
        case .bilibili: return accounts.isBilibiliSignedIn
        case .qqMusic: return accounts.isQQMusicSignedIn
        case .qishui: return accounts.isQishuiSignedIn
        }
    }

    private func accountSubtitle(_ platform: LoginPlatform) -> String {
        switch platform {
        case .spotify:
            return (accounts.isSpotifySignedIn || spotify.isLoggedIn)
                ? (spotify.userProfile?.displayName ?? accounts.spotifyAccountName ?? "已安全登录 Spotify 网页会话")
                : "网页一键登录（无需 Client ID），同步首页口味与歌单"
        case .youtube:
            if accounts.isYouTubeSignedIn {
                if accounts.isYouTubeSessionIncomplete {
                    return "⚠️ 旧版凭证缺少 YouTube LOGIN_INFO，请点右侧「重新登录」完成跳转"
                }
                return accounts.youtubeAccountName ?? "已验证完整会话 · 自动为 InnerTube 与 WebKit 解锁风控"
            }
            return "海外代理必备 · 登录后突破「请登录以确认你不是机器人」拦截"
        case .netease:
            return accounts.isNetEaseSignedIn ? (accounts.neteaseAccountName ?? "已安全登录 · 可同步个人歌单") : "登录后可一键同步红心与自建歌单"
        case .bilibili:
            return accounts.isBilibiliSignedIn ? (accounts.bilibiliAccountName ?? "已安全登录 · 解锁高码率 DASH 音频") : "主力免费音源 · 登录后解锁高码率音频与收藏夹"
        case .qqMusic:
            return accounts.isQQMusicSignedIn ? (accounts.qqAccountName ?? "已安全登录 · 可同步个人歌单") : "登录后可同步 QQ 音乐自建/收藏歌单"
        case .qishui:
            return accounts.isQishuiSignedIn ? (accounts.qishuiAccountName ?? "已安全登录 · 支持同步热歌与导入歌单") : "登录后同步汽水音乐偏好，亦支持粘贴歌单链接导入"
        }
    }

    private func platformColor(_ platform: LoginPlatform) -> Color {
        switch platform {
        case .spotify: return Color(red: 0.11, green: 0.72, blue: 0.33)
        case .youtube: return Color(red: 0.94, green: 0.16, blue: 0.16)
        case .netease: return Color(red: 0.86, green: 0.16, blue: 0.20)
        case .bilibili: return Color(red: 0.98, green: 0.45, blue: 0.60)
        case .qqMusic: return Color(red: 0.14, green: 0.76, blue: 0.42)
        case .qishui: return Color(red: 0.06, green: 0.84, blue: 0.68)
        }
    }

    private func sourceDescription(_ source: AudioService.ResolvedSource) -> String {
        switch source {
        case .audioExtension: return "已启用的独立播放音源扩展 · 零登录解耦出流，经宿主 4 层质检兜底"
        case .bilibili: return "B站 DASH 纯音频流 · 华语原唱主力，免代理直连最快，已自动过滤翻唱/伴奏/付费视频"
        case .youtube: return "YouTube 双引擎直连 · 欧美/日韩与国际曲库，自动突破风控提取可播音频流"
        case .netease: return "网易云音乐 · 官方完整原唱流，已强拦截 30s/45s VIP 试听片段"
        default: return source.label
        }
    }

    private func iconColor(for id: String) -> Color {
        switch id {
        case "apple-music-meta": return Color.appleMusicPink
        case "netease-sync": return Color(red: 0.85, green: 0.14, blue: 0.16)
        case "qqmusic-sync": return Color(red: 0.14, green: 0.76, blue: 0.42)
        case "qishui-sync": return Color(red: 0.06, green: 0.84, blue: 0.68)
        case "spotify-sync": return Color(red: 0.11, green: 0.72, blue: 0.33)
        case "youtube-sync": return Color(red: 0.94, green: 0.16, blue: 0.16)
        default: return Color.indigo
        }
    }

    private func isConnected(_ id: String) -> Bool {
        switch id {
        case "apple-music-meta": return true
        case "netease-sync": return !plugins.neteaseUID.trimmingCharacters(in: .whitespaces).isEmpty
        case "qqmusic-sync": return !plugins.qqCookie.trimmingCharacters(in: .whitespaces).isEmpty || accounts.isQQMusicSignedIn || library.playlists.contains { $0.platform == .qqMusic }
        case "qishui-sync": return accounts.isQishuiSignedIn || library.playlists.contains { $0.platform == .qishui }
        case "spotify-sync": return spotify.isLoggedIn || accounts.isSpotifySignedIn || SpotifyConfig.isConfigured || library.playlists.contains { $0.platform == .spotify }
        case "youtube-sync": return library.playlists.contains { $0.platform == .youtube }
        case "custom-audio-plugin": return CustomResolverConfig.isConfigured
        default: return false
        }
    }

    private func statusBadge(for id: String) -> String {
        switch id {
        case "apple-music-meta": return "已启用 (\(plugins.appleMusicCountry.uppercased()))"
        case "netease-sync":
            if !plugins.neteaseAccountName.isEmpty { return "已绑定 \(plugins.neteaseAccountName)" }
            return plugins.neteaseUID.isEmpty ? "未绑定" : "UID \(plugins.neteaseUID)"
        case "qqmusic-sync":
            let count = library.playlists.filter { $0.platform == .qqMusic }.count
            return count > 0 ? "已同步 \(count) 歌单" : (accounts.isQQMusicSignedIn ? "已登录" : "免登录/可同步")
        case "qishui-sync":
            let count = library.playlists.filter { $0.platform == .qishui }.count
            return count > 0 ? "已同步 \(count) 歌单" : (accounts.isQishuiSignedIn ? "已登录" : "链接导入就绪")
        case "spotify-sync":
            if spotify.isLoggedIn || accounts.isSpotifySignedIn { return "已登录" }
            return SpotifyConfig.isConfigured ? "已配 Client ID" : "免登录/待配置"
        case "youtube-sync":
            let count = library.playlists.filter { $0.platform == .youtube }.count
            return count > 0 ? "已同步 \(count) 歌单" : "链接导入就绪"
        case "custom-audio-plugin":
            return CustomResolverConfig.isConfigured ? "已配置后端" : "M3U8 就绪"
        default:
            return "就绪"
        }
    }
}

// MARK: - Per-Plugin Configuration & Sync Sheet

private struct PluginConfigSheet: View {
    let plugin: MusicPluginInfo
    @EnvironmentObject private var plugins: PluginManager
    @EnvironmentObject private var spotify: SpotifyService
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss

    @AppStorage(CustomResolverConfig.baseURLKey) private var customResolverURL = ""
    @AppStorage(CustomResolverConfig.tokenKey) private var customResolverToken = ""

    @State private var singleNetEaseURL = ""
    @State private var singleQQURL = ""
    @State private var singleQishuiURL = ""
    @State private var singleSpotifyURL = ""
    @State private var singleYouTubeURL = ""
    @State private var m3u8Input = ""

    var body: some View {
        NavigationStack {
            Form {
                switch plugin.id {
                case "netease-sync":
                    neteaseSection
                case "qqmusic-sync":
                    qqMusicSection
                case "qishui-sync":
                    qishuiSection
                case "spotify-sync":
                    spotifySection
                case "youtube-sync":
                    youtubeSection
                case "apple-music-meta":
                    appleMusicSection
                default:
                    customPluginSection
                }
            }
            .navigationTitle(plugin.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    @ViewBuilder
    private var neteaseSection: some View {
        Section("方式一：绑定网易云账号同步全部歌单") {
            TextField("网易云用户 UID 或个人主页链接", text: $plugins.neteaseUID)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            SecureField("可选 Cookie（MUSIC_U=...，用于私密歌单）", text: $plugins.neteaseCookie)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            Button {
                Task { await plugins.syncNetEaseAccount(into: library) }
            } label: {
                HStack {
                    Label("一键同步账号全部歌单", systemImage: "arrow.triangle.2.circlepath")
                    Spacer()
                    if plugins.isSyncing { ProgressView() }
                }
            }
            .disabled(plugins.isSyncing)
            .foregroundStyle(Color.appleMusicPink)
        }
        Section("方式二：粘贴单个网易云歌单链接") {
            TextField("https://music.163.com/playlist?id=...", text: $singleNetEaseURL)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            Button("同步此歌单到资料库") {
                let target = singleNetEaseURL
                Task { await plugins.syncSingleNetEasePlaylist(target, into: library) }
            }
            .disabled(singleNetEaseURL.trimmingCharacters(in: .whitespaces).isEmpty || plugins.isSyncing)
            .foregroundStyle(Color.appleMusicPink)
        }
        Section {
            Text("同步后的歌单会直接出现在「资料库 → 歌单」中，并自动升级为 1000×1000 高清封面；重复同步会原地更新而不产生重复歌单。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var qqMusicSection: some View {
        Section("粘贴 QQ 音乐歌单链接或 ID") {
            TextField("https://y.qq.com/n/ryqq/playlist/... 或纯数字 ID", text: $singleQQURL)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            SecureField("可选 Cookie（用于私密歌单）", text: $plugins.qqCookie)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            Button {
                let target = singleQQURL
                Task { await plugins.syncQQMusicPlaylist(target, into: library) }
            } label: {
                HStack {
                    Label("同步 QQ 音乐歌单到资料库", systemImage: "arrow.triangle.2.circlepath")
                    Spacer()
                    if plugins.isSyncing { ProgressView() }
                }
            }
            .disabled(singleQQURL.trimmingCharacters(in: .whitespaces).isEmpty || plugins.isSyncing)
            .foregroundStyle(Color.appleMusicPink)
        }
        Section {
            Text("同步后的 QQ 音乐歌单将自动带上「QQ音乐」徽标并与其他平台歌单统一展示；播放时自动匹配高可用免费原唱音源。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var qishuiSection: some View {
        Section("粘贴汽水音乐歌单分享链接") {
            TextField("https://qishui.douyin.com/... 或分享文案", text: $singleQishuiURL)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            Button {
                let target = singleQishuiURL
                Task { await plugins.syncQishuiPlaylist(target, into: library) }
            } label: {
                HStack {
                    Label("解析并同步汽水歌单", systemImage: "arrow.triangle.2.circlepath")
                    Spacer()
                    if plugins.isSyncing { ProgressView() }
                }
            }
            .disabled(singleQishuiURL.trimmingCharacters(in: .whitespaces).isEmpty || plugins.isSyncing)
            .foregroundStyle(Color.appleMusicPink)
        }
        Section {
            Text("支持直接粘贴汽水音乐 App 分享出来的完整文案或短链接，自动跟随跳转提取歌单曲目并补全高清封面。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var youtubeSection: some View {
        Section("粘贴 YouTube / YouTube Music 播放列表链接") {
            TextField("https://www.youtube.com/playlist?list=PL...", text: $singleYouTubeURL)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            Button {
                let target = singleYouTubeURL
                Task { await plugins.syncYouTubePlaylist(target, into: library) }
            } label: {
                HStack {
                    Label("同步 YouTube 播放列表", systemImage: "arrow.triangle.2.circlepath")
                    Spacer()
                    if plugins.isSyncing { ProgressView() }
                }
            }
            .disabled(singleYouTubeURL.trimmingCharacters(in: .whitespaces).isEmpty || plugins.isSyncing)
            .foregroundStyle(Color.appleMusicPink)
        }
        Section {
            Text("支持 YouTube 与 YouTube Music 公开播放列表，导入后曲目保留原生 videoId，并可在资料库中按平台一键筛选。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var spotifySection: some View {
        Section("方式一：Spotify OAuth 登录同步") {
            TextField("粘贴 Spotify Client ID（无需重新编译）", text: $plugins.spotifyClientID)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            Text("回调地址：\(SpotifyConfig.redirectURI)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            if spotify.isLoggedIn {
                HStack {
                    Text("已登录账号")
                    Spacer()
                    Text(spotify.userProfile?.displayName ?? spotify.userProfile?.id ?? "Spotify 用户")
                        .foregroundStyle(.secondary)
                }
                Button("退出 Spotify 登录", role: .destructive) {
                    spotify.signOut()
                }
            } else if SpotifyConfig.isConfigured {
                Button("登录 Spotify 并同步歌单") {
                    if let url = spotify.authorizationURL() {
                        openURL(url)
                    }
                }
                .foregroundStyle(Color.appleMusicPink)
            }
        }
        Section("方式二：免登录导入公开 Spotify 歌单") {
            TextField("https://open.spotify.com/playlist/...", text: $singleSpotifyURL)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            Button("同步此公开歌单（自动补 1200px 封面）") {
                let target = singleSpotifyURL
                Task { await plugins.syncPublicSpotifyPlaylist(target, into: library) }
            }
            .disabled(singleSpotifyURL.trimmingCharacters(in: .whitespaces).isEmpty || plugins.isSyncing)
            .foregroundStyle(Color.appleMusicPink)
        }
    }

    @ViewBuilder
    private var appleMusicSection: some View {
        Section("排行榜与曲库地区") {
            Picker("商店区域", selection: $plugins.appleMusicCountry) {
                Text("中国大陆 (CN)").tag("cn")
                Text("美国 (US)").tag("us")
                Text("日本 (JP)").tag("jp")
                Text("中国香港 (HK)").tag("hk")
                Text("中国台湾 (TW)").tag("tw")
            }
            Text("影响 Apple Music 热门排行榜与新歌推荐区域，所有专辑封面默认强制升级至 1200×1200 高清图并本地缓存。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var customPluginSection: some View {
        Section("自建音频解析后端") {
            TextField("后端地址（例如 https://music-api.example.com）", text: $customResolverURL)
                .keyboardType(.URL)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            SecureField("可选 Bearer Token", text: $customResolverToken)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
        }
        Section("Spotube 兼容 M3U8 歌单导入") {
            TextEditor(text: $m3u8Input)
                .frame(minHeight: 110)
                .font(.caption.monospaced())
            Button("解析并导入 M3U8 歌单") {
                let parsed = M3U8PlaylistCodec.parse(m3u8Input)
                if !parsed.tracks.isEmpty {
                    library.importPlaylist(name: parsed.name, tracks: parsed.tracks)
                    plugins.syncStatusMessage = "已导入 M3U8 歌单「\(parsed.name)」（\(parsed.tracks.count) 首）"
                    m3u8Input = ""
                } else {
                    plugins.syncStatusMessage = "未在内容中解析到 #EXTINF 曲目行。"
                }
            }
            .disabled(m3u8Input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .foregroundStyle(Color.appleMusicPink)
        }
    }
}
