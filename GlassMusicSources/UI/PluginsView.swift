import SwiftUI

// MARK: - Plugin Center View (Spotube-style Modular Sync & Provider Hub)

struct PluginsCenterView: View {
    @EnvironmentObject private var plugins: PluginManager
    @EnvironmentObject private var spotify: SpotifyService
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.openURL) private var openURL

    @State private var selectedPlugin: MusicPluginInfo?

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Image(systemName: "puzzlepiece.extension.fill")
                            .font(.title3)
                            .foregroundStyle(Color.appleMusicPink)
                        Text("GlassMusic 插件生态")
                            .font(.headline)
                    }
                    Text("参考 Spotube 模块化架构，通过插件连接网易云、Spotify、Apple Music 曲库或自建音源，一键登录并同步你的个人歌单。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }

            if let msg = plugins.syncStatusMessage {
                Section {
                    HStack(spacing: 10) {
                        if plugins.isSyncing {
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

            Section("已安装插件") {
                ForEach(PluginManager.builtInPlugins) { plugin in
                    Button {
                        selectedPlugin = plugin
                    } label: {
                        HStack(spacing: 14) {
                            Image(systemName: plugin.systemIcon)
                                .font(.system(size: 20, weight: .semibold))
                                .foregroundStyle(Color.white)
                                .frame(width: 42, height: 42)
                                .background(iconColor(for: plugin.id), in: RoundedRectangle(cornerRadius: 11, style: .continuous))

                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Text(plugin.name)
                                        .font(.headline)
                                        .foregroundStyle(.primary)
                                    Text("v\(plugin.version)")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Text(plugin.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                                HStack(spacing: 6) {
                                    ForEach(plugin.capabilities, id: \.rawValue) { cap in
                                        Text(cap.rawValue)
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundStyle(Color.appleMusicPink)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.appleMusicPink.opacity(0.14), in: Capsule())
                                    }
                                    Spacer()
                                    Text(statusBadge(for: plugin.id))
                                        .font(.caption2.bold())
                                        .foregroundStyle(isConnected(plugin.id) ? Color.green : Color.secondary)
                                }
                            }
                            Image(systemName: "chevron.right")
                                .font(.caption.bold())
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
        }
        .navigationTitle("插件中心")
        .sheet(item: $selectedPlugin) { plugin in
            PluginConfigSheet(plugin: plugin)
        }
    }

    private func iconColor(for id: String) -> Color {
        switch id {
        case "apple-music-meta": return Color.appleMusicPink
        case "netease-sync": return Color(red: 0.85, green: 0.14, blue: 0.16)
        case "qqmusic-sync": return Color(red: 0.14, green: 0.76, blue: 0.42)
        case "spotify-sync": return Color(red: 0.11, green: 0.72, blue: 0.33)
        case "youtube-sync": return Color(red: 0.94, green: 0.16, blue: 0.16)
        default: return Color.indigo
        }
    }

    private func isConnected(_ id: String) -> Bool {
        switch id {
        case "apple-music-meta": return true
        case "netease-sync": return !plugins.neteaseUID.trimmingCharacters(in: .whitespaces).isEmpty
        case "qqmusic-sync": return !plugins.qqCookie.trimmingCharacters(in: .whitespaces).isEmpty || library.playlists.contains { $0.platform == .qqMusic }
        case "spotify-sync": return spotify.isLoggedIn || SpotifyConfig.isConfigured || library.playlists.contains { $0.platform == .spotify }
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
            return count > 0 ? "已同步 \(count) 歌单" : "免登录/可同步"
        case "spotify-sync":
            if spotify.isLoggedIn { return "已登录" }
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
