import SwiftUI
import UIKit

@MainActor
final class AppNavigationRouter: ObservableObject {
    struct ArtistRoute: Identifiable, Hashable {
        let id = UUID()
        let tab: Int
        let name: String
    }

    struct AlbumRoute: Identifiable, Hashable {
        let id = UUID()
        let tab: Int
        let album: PublicAlbum
    }

    var activeTab: Int = 0
    @Published var artistRoute: ArtistRoute?
    @Published var albumRoute: AlbumRoute?
    var returnToPlayerTab: Int?
    @Published var reopenPlayerTrigger: Int = 0

    func openArtist(_ name: String, returnToPlayer: Bool = false) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if returnToPlayer {
            returnToPlayerTab = activeTab
        }
        albumRoute = nil
        artistRoute = ArtistRoute(tab: activeTab, name: trimmed)
    }

    func openAlbum(_ album: PublicAlbum, returnToPlayer: Bool = false) {
        if returnToPlayer {
            returnToPlayerTab = activeTab
        }
        artistRoute = nil
        albumRoute = AlbumRoute(tab: activeTab, album: album)
    }

    func handleRootRoutePopped(for tabIndex: Int) {
        guard artistRoute == nil, albumRoute == nil, returnToPlayerTab == tabIndex else { return }
        returnToPlayerTab = nil
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 120_000_000)
            self?.reopenPlayerTrigger &+= 1
        }
    }
}

private struct AppGlobalNavigationModifier: ViewModifier {
    let tabIndex: Int
    @EnvironmentObject private var router: AppNavigationRouter

    func body(content: Content) -> some View {
        content
            .navigationDestination(
                item: Binding<AppNavigationRouter.ArtistRoute?>(
                    get: { router.artistRoute?.tab == tabIndex ? router.artistRoute : nil },
                    set: { newValue in
                        if newValue == nil, router.artistRoute?.tab == tabIndex {
                            router.artistRoute = nil
                            router.handleRootRoutePopped(for: tabIndex)
                        }
                    }
                )
            ) { route in
                ArtistDetailView(artistName: route.name)
            }
            .navigationDestination(
                item: Binding<AppNavigationRouter.AlbumRoute?>(
                    get: { router.albumRoute?.tab == tabIndex ? router.albumRoute : nil },
                    set: { newValue in
                        if newValue == nil, router.albumRoute?.tab == tabIndex {
                            router.albumRoute = nil
                            router.handleRootRoutePopped(for: tabIndex)
                        }
                    }
                )
            ) { route in
                AppleMusicAlbumDetailView(album: route.album)
            }
    }
}

extension View {
    func appGlobalNavigationDestinations(tabIndex: Int) -> some View {
        modifier(AppGlobalNavigationModifier(tabIndex: tabIndex))
    }
}

@main
struct GlassMusicApp: App {
    @StateObject private var player = AudioPlayerManager()
    @StateObject private var spotify = SpotifyService()
    @StateObject private var library = LibraryStore()
    @StateObject private var downloads = DownloadManager()
    @StateObject private var plugins = PluginManager()
    @StateObject private var homeLayout = HomeLayoutStore()
    @StateObject private var router = AppNavigationRouter()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(player)
                .environmentObject(spotify)
                .environmentObject(library)
                .environmentObject(downloads)
                .environmentObject(plugins)
                .environmentObject(homeLayout)
                .environmentObject(router)
                .tint(Color.white)
                .toggleStyle(MonochromeSwitchToggleStyle())
                .preferredColorScheme(.dark)
                .onOpenURL { url in
                    Task {
                        if await spotify.handleCallback(url: url) {
                            await spotify.fetchProfile()
                        }
                    }
                }
        }
    }
}

struct ContentView: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var spotify: SpotifyService
    @EnvironmentObject private var router: AppNavigationRouter
    @State private var selectedTab = 0
    @State private var showFullPlayer = false
    @State private var showKeychainResidualAlert = false
    @Namespace private var playerNamespace

    var body: some View {
        TabView(selection: $selectedTab) {
            Tab("首页", systemImage: "house.fill", value: 0) {
                HomeView()
            }
            Tab("资料库", systemImage: "music.note.list", value: 1) {
                LibraryView()
            }
            Tab("搜索", systemImage: "magnifyingglass", value: 2) {
                SearchView()
            }
        }
        .onChange(of: selectedTab) { _, newValue in
            router.activeTab = newValue
            router.returnToPlayerTab = nil
            UISelectionFeedbackGenerator().selectionChanged()
        }
        .onChange(of: router.reopenPlayerTrigger) { _, _ in
            guard player.currentTrack != nil, !showFullPlayer else { return }
            showFullPlayer = true
        }
        .animation(.spring(response: 0.34, dampingFraction: 0.84), value: selectedTab)
        .tint(Color.white)
        .tabBarMinimizeBehavior(.onScrollDown)
        .tabViewBottomAccessory {
            MiniPlayerView(namespace: playerNamespace) {
                guard player.currentTrack != nil, !showFullPlayer else { return }
                showFullPlayer = true
            }
            .matchedTransitionSource(id: "miniPlayerZoom", in: playerNamespace)
        }
        .task {
            // 播放回调：开始播一首歌就记进「最近播放」；自动切歌跳过黑名单；提供红心与最近记录供 Spotify 智能随机使用。
            player.onTrackStarted = { track in
                library.addRecent(track)
            }
            player.isTrackBlocked = { track in
                library.isBlacklisted(track)
            }
            player.likedTrackIDsProvider = {
                Set(library.likedTracks.map(\.id))
            }
            player.recentTrackIDsProvider = {
                library.recentTracks.map(\.id)
            }
            // 多平台红心双向同步：本地新增/取消红心实时推送回 Spotify & 网易云；启动后延迟聚合同步所有已登录平台。
            library.onLikeAdded = { track in
                Task {
                    await spotify.pushLikedTracksToSpotify([track])
                    await AccountSyncManager.shared.syncNetEaseLikeStatus(track: track, like: true)
                }
            }
            library.onLikeRemoved = { track in
                Task {
                    await spotify.removeLikedTrackFromSpotify(track)
                    await AccountSyncManager.shared.syncNetEaseLikeStatus(track: track, like: false)
                }
            }
            if !UserDefaults.standard.bool(forKey: KeychainStore.currentInstallLaunchMarkerKey) {
                UserDefaults.standard.set(true, forKey: KeychainStore.currentInstallLaunchMarkerKey)
                if KeychainStore.hasAnyStoredCredentials() {
                    showKeychainResidualAlert = true
                }
            }
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            await AccountSyncManager.shared.syncAllPlatformLikes(library: library, spotify: spotify)
            _ = await StorageBudgetManager.shared.enforceBudgetIfNeeded()
        }
        .alert("检测到卸载前的账号登录态", isPresented: $showKeychainResidualAlert) {
            Button("保留登录态", role: .cancel) {}
            Button("清空全部重新登录", role: .destructive) {
                KeychainStore.clearAllCredentials()
                spotify.signOut()
                AccountSyncManager.shared.refreshAuthStates()
                GlassToastCenter.shared.show(icon: "trash.circle.fill", title: "已清空全部历史登录凭证")
            }
        } message: {
            Text("iOS 卸载 App 后会自动保留系统 Keychain 中的加密凭证。你可以选择保留以继续使用，或一键清空重新登录。")
        }
        .fullScreenCover(isPresented: $showFullPlayer) {
            FullPlayerView(namespace: playerNamespace) {
                showFullPlayer = false
            }
            .presentationBackground(.clear)
            .navigationTransition(.zoom(sourceID: "miniPlayerZoom", in: playerNamespace))
        }
        .overlay(alignment: .top) {
            GlassToastOverlay()
                .zIndex(200)
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject private var spotify: SpotifyService
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var homeLayout: HomeLayoutStore
    @ObservedObject private var accounts = AccountSyncManager.shared
    @ObservedObject private var extensions = GlassExtensionManager.shared
    @ObservedObject private var musicHaptics = MusicHapticsEngine.shared
    @Environment(\.openURL) private var openURL
    @AppStorage(CustomResolverConfig.baseURLKey) private var customResolverURL = ""
    @AppStorage(CustomResolverConfig.tokenKey) private var customResolverToken = ""
    @AppStorage(TextDisplayConverter.storageKey) private var convertTraditionalToSimplified = true
    @State private var diagnostics = AudioDiagnosticsStore.Snapshot()
    @State private var logEntries: [AppLogger.Entry] = []
    @State private var exportedLogText = ""
    @State private var showLogSheet = false
    @State private var copiedLogs = false
    @State private var showHomeCustomize = false

    private var connectedPlatformNames: [String] {
        var names: [String] = []
        if accounts.isSpotifySignedIn || spotify.isLoggedIn { names.append("Spotify") }
        if accounts.isNetEaseSignedIn { names.append("网易云") }
        if accounts.isQQMusicSignedIn { names.append("QQ音乐") }
        if accounts.isQishuiSignedIn { names.append("汽水") }
        if accounts.isYouTubeSignedIn { names.append("YouTube") }
        if accounts.isBilibiliSignedIn { names.append("B站") }
        return names
    }

    private var activeAudioSummary: String {
        let active = extensions.audioSourceExtensions.filter(\.isAudioEnabled)
        if active.isEmpty {
            return "未启用音源扩展（点击安装）"
        }
        if active.count == 1, active[0].id == GlassExtensionManager.officialAggregatorExtensionID {
            let channels = extensions.aggregatorChannels
                .filter(\.isEnabled)
                .map { $0.channel == .bilibili ? "B站" : "YouTube" }
            if !channels.isEmpty {
                return "\(active[0].manifest.displayName) · \(channels.joined(separator: " → "))"
            }
        }
        return active.map(\.manifest.displayName).joined(separator: " → ")
    }

    var body: some View {
        List {
            // 1. 顶部账号与喜欢同步入口（唯一账号入口，避免与下方列表重复）
            Section {
                NavigationLink {
                    PluginsCenterView(initialTab: .accounts)
                } label: {
                    HStack(spacing: 14) {
                        ZStack {
                            Circle()
                                .fill(
                                    LinearGradient(
                                        colors: [Color(red: 0.96, green: 0.24, blue: 0.44), Color.purple.opacity(0.88)],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
                                .frame(width: 50, height: 50)
                            let initial = spotify.userProfile?.displayName?.prefix(1).uppercased()
                            if let initial, !initial.isEmpty {
                                Text(initial)
                                    .font(.title3.weight(.bold))
                                    .foregroundStyle(.white)
                            } else {
                                Image(systemName: "person.2.fill")
                                    .font(.title3.weight(.semibold))
                                    .foregroundStyle(.white)
                            }
                        }

                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(spotify.userProfile?.displayName ?? "账号与喜欢同步")
                                    .font(.headline)
                                if !connectedPlatformNames.isEmpty {
                                    Text("已连 \(connectedPlatformNames.count) 平台")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.green)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.green.opacity(0.16), in: Capsule())
                                }
                            }
                            Text(connectedPlatformNames.isEmpty
                                 ? "连接 Spotify / 网易云 / QQ / 汽水 / YouTube · 同步歌单与红心"
                                 : "\(connectedPlatformNames.joined(separator: " · ")) · \(library.likedTracks.count) 首喜欢")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }

            // 2. 扩展与数据（各独立二级页，不再嵌套分段切换）
            Section("扩展与数据") {
                NavigationLink {
                    PluginsCenterView(initialTab: .extensions)
                } label: {
                    settingsRow(
                        icon: "waveform.badge.magnifyingglass",
                        tint: Color(red: 0.96, green: 0.24, blue: 0.44),
                        title: "播放音源与扩展",
                        subtitle: activeAudioSummary
                    )
                }

                NavigationLink {
                    PluginsCenterView(initialTab: .cloud)
                } label: {
                    settingsRow(
                        icon: "icloud.fill",
                        tint: .blue,
                        title: "云同步与缓存维护",
                        subtitle: accounts.isWebDAVConfigured ? "WebDAV 已配置 · 换源记忆管理" : "配置 WebDAV 同步与清理换源缓存"
                    )
                }
            }

            // 3. 偏好与体验（首页布局 + 独立播放偏好二级页）
            Section("偏好与体验") {
                Button {
                    showHomeCustomize = true
                } label: {
                    HStack {
                        settingsRow(
                            icon: "rectangle.grid.1x2.fill",
                            tint: .indigo,
                            title: "首页模块与排序",
                            subtitle: "推荐源：\(homeLayout.recommendationSource.shortLabel)"
                        )
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption.bold())
                            .foregroundStyle(.tertiary)
                    }
                }
                .buttonStyle(.plain)

                NavigationLink {
                    PlaybackPreferencesView()
                } label: {
                    let blacklistTotal = library.blacklistedTrackIDs.count + library.blacklistedArtists.count
                    settingsRow(
                        icon: "slider.horizontal.3",
                        tint: .purple,
                        title: "播放与显示设置",
                        subtitle: "随机算法 · 续播 · 繁简转换 · 歌词偏移\(blacklistTotal > 0 ? " · 黑名单 \(blacklistTotal)" : "")"
                    )
                }
            }

            // 4. 网络与诊断（独立二级页，保持首页极简清爽）
            Section("网络与诊断") {
                NavigationLink {
                    RegionSettingsPage()
                } label: {
                    settingsRow(
                        icon: "globe.asia.australia.fill",
                        tint: .teal,
                        title: "网络地区与代理适配",
                        subtitle: "自动检测或手动指定海内外音源路由"
                    )
                }

                NavigationLink {
                    AdvancedDiagnosticsView(
                        customResolverURL: $customResolverURL,
                        customResolverToken: $customResolverToken,
                        diagnostics: diagnostics,
                        logEntries: logEntries,
                        copiedLogs: $copiedLogs,
                        showLogSheet: $showLogSheet,
                        onRefreshLogs: { await refreshLogs() }
                    )
                } label: {
                    settingsRow(
                        icon: "stethoscope",
                        tint: .gray,
                        title: "诊断日志与高级设置",
                        subtitle: logEntries.isEmpty ? "查看实时日志与自建解析器" : "\(logEntries.count) 条运行日志 · 分享 / 复制 / 自建源"
                    )
                }
            }

            // 5. 关于
            Section {
                HStack {
                    Text("GlassMusic")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Text("v0.5.0 · 侧载原生版")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("个人中心")
        .appGlobalNavigationDestinations(tabIndex: 3)
        .task {
            accounts.refreshAuthStates()
            diagnostics = await AudioDiagnosticsStore.shared.snapshot()
            await refreshLogs()
        }
        .onChange(of: player.resolvedProviderDetail) { _, _ in
            Task {
                diagnostics = await AudioDiagnosticsStore.shared.snapshot()
                await refreshLogs()
            }
        }
        .onChange(of: player.resolveError) { _, _ in
            Task {
                diagnostics = await AudioDiagnosticsStore.shared.snapshot()
                await refreshLogs()
            }
        }
        .sheet(isPresented: $showLogSheet) {
            LogViewerSheet()
        }
        .sheet(isPresented: $showHomeCustomize) {
            HomeCustomizationSheet()
        }
    }

    private func settingsRow(icon: String, tint: Color, title: String, subtitle: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(tint, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private func refreshLogs() async {
        logEntries = await AppLogger.shared.recentEntries()
        exportedLogText = await AppLogger.shared.exportText()
    }
}

private struct PlaybackPreferencesView: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @ObservedObject private var musicHaptics = MusicHapticsEngine.shared
    @AppStorage(TextDisplayConverter.storageKey) private var convertTraditionalToSimplified = true

    var body: some View {
        List {
            Section("播放控制") {
                Picker("随机播放算法", selection: $player.shuffleAlgorithm) {
                    ForEach(ShuffleAlgorithm.allCases) { algo in
                        Text(algo.title).tag(algo)
                    }
                }

                Toggle("播完后自动续播相似推荐", isOn: $player.autoPlayEnabled)

                Toggle("播中卡顿自动换源续播", isOn: $player.autoStallFallbackEnabled)

                Picker("切歌平滑淡入", selection: $player.crossfadeDuration) {
                    Text("关闭（标准防爆音）").tag(0.0)
                    Text("1.5 秒").tag(1.5)
                    Text("3 秒").tag(3.0)
                    Text("5 秒").tag(5.0)
                }

                HStack {
                    Text("当前曲目歌词偏移")
                    Spacer()
                    Button("−0.5s") { player.adjustLyricsOffset(by: -0.5) }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    Text(String(format: "%+.1fs", player.lyricsOffset))
                        .monospacedDigit()
                        .frame(minWidth: 50)
                    Button("+0.5s") { player.adjustLyricsOffset(by: 0.5) }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }

            Section("界面与触感") {
                Toggle(isOn: $convertTraditionalToSimplified) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("繁体转简体显示")
                        Text("仅优化界面与歌词显示，不影响曲库搜索")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                HStack {
                    Label("iOS 系统音乐触感反馈", systemImage: "iphone.radiowaves.left.and.right")
                    Spacer()
                    Text(musicHaptics.isSystemMusicHapticsActive ? "系统已开启" : "已注册支持")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(musicHaptics.isSystemMusicHapticsActive ? Color.green : Color.secondary)
                }
            }

            Section("屏蔽管理") {
                let blacklistTotal = library.blacklistedTrackIDs.count + library.blacklistedArtists.count
                if blacklistTotal == 0 {
                    HStack {
                        Label("歌曲与艺人黑名单", systemImage: "hand.raised")
                        Spacer()
                        Text("0 项")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    ForEach(library.blacklistedTrackIDs, id: \.self) { id in
                        HStack {
                            Text(id).lineLimit(1)
                            Spacer()
                            Button("移出") { library.removeBlacklistedTrack(id: id) }
                                .foregroundStyle(Color.nowPlayingAccent)
                        }
                    }
                    ForEach(library.blacklistedArtists, id: \.self) { artist in
                        HStack {
                            Text("艺人：\(artist)").lineLimit(1)
                            Spacer()
                            Button("移出") { library.removeBlacklistedArtist(artist) }
                                .foregroundStyle(Color.nowPlayingAccent)
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("播放与显示设置")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct RegionSettingsPage: View {
    var body: some View {
        List {
            RegionSettingsSection()
        }
        .listStyle(.insetGrouped)
        .navigationTitle("网络地区与代理")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct AdvancedDiagnosticsView: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @Binding var customResolverURL: String
    @Binding var customResolverToken: String
    let diagnostics: AudioDiagnosticsStore.Snapshot
    let logEntries: [AppLogger.Entry]
    @Binding var copiedLogs: Bool
    @Binding var showLogSheet: Bool
    let onRefreshLogs: () async -> Void

    var body: some View {
        List {
            Section("诊断日志（\(logEntries.count) 条）") {
                if let detail = diagnostics.lastProviderDetail {
                    HStack {
                        Text("最近成功音源")
                        Spacer()
                        Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                if let lastError = diagnostics.lastResolveError {
                    Text("上次失败：\(lastError)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Button {
                    showLogSheet = true
                } label: {
                    Label("查看实时日志", systemImage: "doc.text.magnifyingglass")
                }
                Button {
                    Task {
                        if let fileURL = await AppLogger.shared.writeExportFile() {
                            GlassMusicSharePresenter.present(fileURL: fileURL)
                        }
                    }
                } label: {
                    Label("分享日志 .txt（微信 / 隔空投送）", systemImage: "square.and.arrow.up")
                }
                Button {
                    Task {
                        let text = await AppLogger.shared.exportText()
                        UIPasteboard.general.string = text
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        copiedLogs = true
                        try? await Task.sleep(for: .seconds(2))
                        copiedLogs = false
                    }
                } label: {
                    Label(
                        copiedLogs ? "已复制日志到剪贴板" : "复制日志到剪贴板",
                        systemImage: copiedLogs ? "checkmark.circle.fill" : "doc.on.doc"
                    )
                    .foregroundStyle(copiedLogs ? Color.green : Color.primary)
                }
                if !logEntries.isEmpty {
                    Button("清空诊断日志", role: .destructive) {
                        Task {
                            await AppLogger.shared.clear()
                            await onRefreshLogs()
                        }
                    }
                }
            }

            Section("当前音源与自建解析器") {
                HStack {
                    Text("已启用音源扩展")
                    Spacer()
                    let activeNames = GlassExtensionManager.shared.audioSourceExtensions
                        .filter(\.isAudioEnabled)
                        .map(\.manifest.displayName)
                    Text(activeNames.isEmpty ? "纯空壳模式（未安装音源扩展）" : activeNames.joined(separator: " → "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                HStack {
                    Text("当前这首在用")
                    Spacer()
                    Text(player.resolvedProviderDetail ?? player.resolvedSource?.label ?? "尚未播放")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                TextField("自建解析器地址（如 http://192.168.1.10:8787）", text: $customResolverURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                SecureField("访问令牌（Bearer Token，可选）", text: $customResolverToken)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if !customResolverURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button("清除自建解析器", role: .destructive) {
                        customResolverURL = ""
                        customResolverToken = ""
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("诊断日志与高级设置")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct LogViewerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [AppLogger.Entry] = []
    @State private var exportText = ""
    @State private var filter: AppLogger.Category? = nil
    @State private var copiedNotice: String?

    private var filteredEntries: [AppLogger.Entry] {
        guard let filter else { return entries }
        return entries.filter { $0.category == filter }
    }

    private func copyText(_ text: String, notice: String) {
        UIPasteboard.general.string = text
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.easeInOut(duration: 0.2)) {
            copiedNotice = notice
        }
        Task {
            try? await Task.sleep(for: .seconds(2))
            await MainActor.run {
                withAnimation(.easeInOut(duration: 0.2)) {
                    if copiedNotice == notice { copiedNotice = nil }
                }
            }
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        filterChip(title: "全部", category: nil)
                        ForEach([AppLogger.Category.audio, .player, .lyrics, .home, .account, .metadata, .spotify], id: \.rawValue) { cat in
                            filterChip(title: cat.rawValue, category: cat)
                        }
                    }
                    .padding(.horizontal)
                }
                if let copiedNotice {
                    Label(copiedNotice, systemImage: "checkmark.circle.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.green)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(Color.green.opacity(0.14), in: Capsule())
                        .transition(.opacity)
                }
                List(filteredEntries) { entry in
                    Text(entry.formatted)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .contextMenu {
                            Button {
                                copyText(entry.formatted, notice: "已复制单条日志")
                            } label: {
                                Label("复制此条日志", systemImage: "doc.on.doc")
                            }
                            Button {
                                Task {
                                    let text = await AppLogger.shared.exportText()
                                    exportText = text
                                    copyText(text, notice: "已复制全部日志")
                                }
                            } label: {
                                Label("复制全部日志", systemImage: "doc.on.clipboard")
                            }
                        }
                }
                .listStyle(.plain)
            }
            .navigationTitle("实时日志")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        Task {
                            if let filter {
                                let lines = entries
                                    .filter { $0.category == filter }
                                    .reversed()
                                    .map(\.formatted)
                                    .joined(separator: "\n")
                                copyText(lines, notice: "已复制 \(filter.rawValue) 日志")
                            } else {
                                let text = await AppLogger.shared.exportText()
                                exportText = text
                                copyText(text, notice: "已复制全部日志")
                            }
                        }
                    } label: {
                        Image(systemName: copiedNotice != nil ? "checkmark" : "doc.on.doc")
                    }
                    .accessibilityLabel("复制日志")
                    Button { Task { await reload() } } label: { Image(systemName: "arrow.clockwise") }
                    Button {
                        Task {
                            if let fileURL = await AppLogger.shared.writeExportFile() {
                                GlassMusicSharePresenter.present(fileURL: fileURL)
                            }
                        }
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                }
            }
            .task { await reload() }
        }
    }

    private func filterChip(title: String, category: AppLogger.Category?) -> some View {
        Button(title) { filter = category }
            .font(.caption.bold())
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(filter == category ? Color.white : Color.white.opacity(0.14), in: Capsule())
            .foregroundStyle(filter == category ? Color.black : Color.white)
    }

    private func reload() async {
        entries = await AppLogger.shared.recentEntries()
        exportText = await AppLogger.shared.exportText()
    }
}

struct MonochromeSwitchToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            configuration.label
            Spacer(minLength: 12)
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                withAnimation(.spring(response: 0.24, dampingFraction: 0.82)) {
                    configuration.isOn.toggle()
                }
            } label: {
                Capsule()
                    .fill(configuration.isOn ? Color.white.opacity(0.92) : Color.white.opacity(0.20))
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                configuration.isOn ? Color.white.opacity(0.95) : Color.white.opacity(0.28),
                                lineWidth: 0.8
                            )
                    )
                    .frame(width: 50, height: 30)
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Circle()
                            .fill(configuration.isOn ? Color(white: 0.08) : Color.white.opacity(0.92))
                            .frame(width: 24, height: 24)
                            .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                            .padding(3)
                    }
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(.isButton)
            .accessibilityValue(configuration.isOn ? "已开启" : "已关闭")
        }
    }
}

struct RegionSettingsSection: View {
    @ObservedObject private var region = NetworkRegionStore.shared

    var body: some View {
        Section {
            Picker("音源与地区模式", selection: $region.overrideMode) {
                ForEach(RegionOverrideMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            HStack(spacing: 10) {
                Image(systemName: region.isOverseasAvailable ? "globe.americas.fill" : "location.fill")
                    .foregroundStyle(.secondary)
                Text(region.statusDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    Task { await region.refresh(force: true) }
                } label: {
                    if region.isChecking {
                        ProgressView().controlSize(.mini)
                    } else {
                        Text("重检")
                            .font(.caption.weight(.semibold))
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
        } header: {
            Text("网络地区与海外源")
        } footer: {
            Text("自动检测到国外或港澳台出口（或分流代理可连 YouTube/Spotify）时显示 Spotify、YouTube、LRCLIB 与海外音源；国内直连时自动切换国内源并避免超时。")
        }
    }
}
