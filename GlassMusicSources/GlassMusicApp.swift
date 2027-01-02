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

    var activeTab: Int = 0 {
        didSet {
            if activeTab != oldValue {
                reopenPlayerTask?.cancel()
                reopenPlayerTask = nil
            }
        }
    }
    @Published var artistRoute: ArtistRoute?
    @Published var albumRoute: AlbumRoute?
    var returnToPlayerTab: Int?
    @Published var reopenPlayerTrigger: Int = 0
    private var reopenPlayerTask: Task<Void, Never>?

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
        reopenPlayerTask?.cancel()
        reopenPlayerTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled, let self, self.activeTab == tabIndex else { return }
            self.reopenPlayerTrigger &+= 1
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
    @StateObject private var player: AudioPlayerManager
    @StateObject private var spotify = SpotifyService()
    @StateObject private var library: LibraryStore
    @StateObject private var downloads = DownloadManager()
    @StateObject private var plugins = PluginManager()
    @StateObject private var homeLayout = HomeLayoutStore()
    @StateObject private var router = AppNavigationRouter()
    @ObservedObject private var appearance = AppAppearanceStore.shared

    init() {
        let sharedPlayer = AudioPlayerManager()
        let sharedLibrary = LibraryStore()
        _player = StateObject(wrappedValue: sharedPlayer)
        _library = StateObject(wrappedValue: sharedLibrary)
        GlassMusicIntentBridge.shared.register(player: sharedPlayer, library: sharedLibrary)
        GlassMusicAppShortcuts.updateAppShortcutParameters()
    }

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
                .tint(appearance.accentColor)
                .toggleStyle(MonochromeSwitchToggleStyle())
                .preferredColorScheme(appearance.preferredColorScheme)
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
    @ObservedObject private var appearance = AppAppearanceStore.shared
    @ObservedObject private var iconManager = AppIconManager.shared
    @ObservedObject private var xiaomanCompanion = XiaomanCompanionStore.shared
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
        .tint(appearance.accentColor)
        .tabBarMinimizeBehavior(.onScrollDown)
        .tabViewBottomAccessory {
            MiniPlayerView(namespace: playerNamespace) {
                guard player.currentTrack != nil, !showFullPlayer else { return }
                showFullPlayer = true
            }
            .matchedTransitionSource(id: "miniPlayerZoom", in: playerNamespace)
        }
        .task {
            // 播放回调：开始播一首歌就记进「最近播放」与陪听里程碑；自动切歌跳过黑名单；提供红心与最近记录供 Spotify 智能随机使用。
            player.onTrackStarted = { track in
                library.addRecent(track)
                if let milestone = xiaomanCompanion.recordTrackStarted(track),
                   xiaomanCompanion.isEasterEggActive {
                    GlassToastCenter.shared.show(
                        icon: "pawprint.fill",
                        title: milestone
                    )
                }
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
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            xiaomanCompanion.checkSeasonalCelebrationIfNeeded()
            try? await Task.sleep(nanoseconds: 2_800_000_000)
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
        .sheet(item: $xiaomanCompanion.activeCelebrationSheet) { event in
            XiaomanCelebrationSheet(celebration: event) {
                xiaomanCompanion.dismissCelebration(event)
            }
            .presentationDetents([.medium])
            .presentationCornerRadius(32)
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
    @ObservedObject private var regionStore = NetworkRegionStore.shared
    @ObservedObject private var appearance = AppAppearanceStore.shared
    @ObservedObject private var iconManager = AppIconManager.shared
    @ObservedObject private var xiaomanCompanion = XiaomanCompanionStore.shared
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
    @State private var showXiaomanCard = false
    @State private var versionTapCount = 0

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

    private var activeAudioShortMetric: String {
        let activeCount = extensions.audioSourceExtensions.filter(\.isAudioEnabled).count
        if activeCount == 0 { return "未安装" }
        if let src = player.resolvedSource?.label { return src }
        return "\(activeCount) 个已启用"
    }

    private var regionBadgeText: String {
        switch regionStore.overrideMode {
        case .mainlandOnly:
            return "仅国内"
        case .overseasEnabled:
            return "强制海外"
        case .auto:
            if let code = regionStore.detectedCountryCode, !code.isEmpty {
                return regionStore.isOverseasAvailable ? "\(code) · 海外" : "\(code) · 国内"
            }
            return regionStore.isOverseasAvailable ? "海外可用" : "国内直连"
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // 1. 顶部 iOS 26 Liquid Glass 个人档案与状态总览 Hero 卡
                profileHeroCard

                // 2. 扩展与数据
                ProfileModuleSection(title: "扩展与数据") {
                    NavigationLink {
                        PluginsCenterView(initialTab: .extensions)
                    } label: {
                        ProfileModuleRow(
                            icon: "waveform.badge.magnifyingglass",
                            tint: Color.appleMusicPink,
                            title: "播放音源与扩展",
                            subtitle: activeAudioSummary,
                            badgeText: extensions.audioSourceExtensions.filter(\.isAudioEnabled).isEmpty ? "待安装" : nil,
                            badgeTint: .orange
                        )
                    }
                    .buttonStyle(ScalePressButtonStyle(scale: 0.985))

                    ProfileRowDivider()

                    NavigationLink {
                        PluginsCenterView(initialTab: .cloud)
                    } label: {
                        ProfileModuleRow(
                            icon: "icloud.fill",
                            tint: .blue,
                            title: "云同步与缓存维护",
                            subtitle: accounts.isWebDAVConfigured ? "WebDAV 已配置 · 换源记忆管理" : "配置 WebDAV 同步与清理换源缓存",
                            badgeText: accounts.isWebDAVConfigured ? "已启用" : nil,
                            badgeTint: .blue
                        )
                    }
                    .buttonStyle(ScalePressButtonStyle(scale: 0.985))
                }

                // 3. 偏好与体验（外观与强调色 + 首页布局 + 播放偏好统一卡片交互）
                ProfileModuleSection(title: "偏好与体验") {
                    NavigationLink {
                        AppearanceSettingsView()
                    } label: {
                        ProfileModuleRow(
                            icon: "app.badge.checkmark",
                            tint: appearance.accentColor,
                            title: String(localized: "外观与图标"),
                            subtitle: "\(appearance.colorSchemeMode.title) · \(iconManager.currentOption.title)",
                            badgeText: appearance.accentPreset == .monochrome ? "黑白" : appearance.accentPreset.title,
                            badgeTint: appearance.accentColor
                        )
                    }
                    .buttonStyle(ScalePressButtonStyle(scale: 0.985))

                    ProfileRowDivider()

                    Button {
                        showHomeCustomize = true
                    } label: {
                        ProfileModuleRow(
                            icon: "rectangle.grid.1x2.fill",
                            tint: .primary,
                            title: "首页模块与排序",
                            subtitle: "推荐源：\(homeLayout.recommendationSource.shortLabel)",
                            badgeText: homeLayout.recommendationSource.shortLabel,
                            badgeTint: .secondary
                        )
                    }
                    .buttonStyle(ScalePressButtonStyle(scale: 0.985))

                    ProfileRowDivider()

                    NavigationLink {
                        PlaybackPreferencesView()
                    } label: {
                        let blacklistTotal = library.blacklistedTrackIDs.count + library.blacklistedArtists.count
                        ProfileModuleRow(
                            icon: "slider.horizontal.3",
                            tint: .primary,
                            title: "播放与显示设置",
                            subtitle: "随机算法 · 续播 · 繁简转换 · 歌词偏移",
                            badgeText: blacklistTotal > 0 ? "屏蔽 \(blacklistTotal)" : nil,
                            badgeTint: .secondary
                        )
                    }
                    .buttonStyle(ScalePressButtonStyle(scale: 0.985))

                    if xiaomanCompanion.companionModeEnabled {
                        ProfileRowDivider()

                        Button {
                            showXiaomanCard = true
                        } label: {
                            ProfileModuleRow(
                                icon: "pawprint.fill",
                                tint: XiaomanPalette.caramelEar,
                                title: xiaomanCompanion.hasCustomProfile
                                    ? xiaomanCompanion.shortDisplayName
                                    : String(localized: "小满陪听与彩蛋"),
                                subtitle: String(localized: "陪听名片 · 桌面图标 · 节拍徽章"),
                                badgeText: xiaomanCompanion.isPlayerBadgeActive ? String(localized: "已开启") : nil,
                                badgeTint: XiaomanPalette.caramelEar
                            )
                        }
                        .buttonStyle(ScalePressButtonStyle(scale: 0.985))
                    }

                    ProfileRowDivider()

                    Button {
                        if let settingsURL = URL(string: UIApplication.openSettingsURLString) {
                            openURL(settingsURL)
                        }
                    } label: {
                        ProfileModuleRow(
                            icon: "globe",
                            tint: .indigo,
                            title: String(localized: "应用语言"),
                            subtitle: String(localized: "支持简体中文 / 繁體中文 / English（前往系统设置切换）"),
                            badgeText: Self.currentLanguageDisplayName,
                            badgeTint: .indigo
                        )
                    }
                    .buttonStyle(ScalePressButtonStyle(scale: 0.985))
                }

                // 4. 网络与诊断
                ProfileModuleSection(title: "网络与诊断") {
                    NavigationLink {
                        RegionSettingsPage()
                    } label: {
                        ProfileModuleRow(
                            icon: "globe.asia.australia.fill",
                            tint: .teal,
                            title: "网络地区与代理适配",
                            subtitle: regionStore.statusDescription,
                            badgeText: regionBadgeText,
                            badgeTint: regionStore.isOverseasAvailable ? .teal : .secondary
                        )
                    }
                    .buttonStyle(ScalePressButtonStyle(scale: 0.985))

                    ProfileRowDivider()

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
                        ProfileModuleRow(
                            icon: "stethoscope",
                            tint: .secondary,
                            title: "诊断日志与高级设置",
                            subtitle: logEntries.isEmpty ? "查看实时日志与自建解析器" : "分享 / 复制实时日志 · 自建解析源",
                            badgeText: logEntries.isEmpty ? nil : "\(logEntries.count) 条",
                            badgeTint: .secondary
                        )
                    }
                    .buttonStyle(ScalePressButtonStyle(scale: 0.985))
                }

                // 5. 底部极简版本栏（纯净模式下展示通用音符；开启陪听模式时展示陪听头像并轻点打开名片，连点 5 次可随时唤出名片）
                Button {
                    versionTapCount += 1
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    if xiaomanCompanion.companionModeEnabled {
                        if versionTapCount >= 5 {
                            versionTapCount = 0
                            GlassToastCenter.shared.show(
                                icon: "pawprint.fill",
                                title: String(localized: "小满摇着尾巴向你打招呼啦")
                            )
                        }
                        showXiaomanCard = true
                    } else if versionTapCount >= 5 {
                        versionTapCount = 0
                        showXiaomanCard = true
                    }
                } label: {
                    HStack(spacing: 10) {
                        if xiaomanCompanion.companionModeEnabled {
                            XiaomanBeatBadge(isPlaying: player.isPlaying, size: 28)
                            Text(xiaomanCompanion.shortDisplayName)
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.primary)
                        } else {
                            ZStack {
                                Circle()
                                    .fill(Color.primary.opacity(0.08))
                                    .frame(width: 28, height: 28)
                                Image(systemName: "music.note")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.secondary)
                            }
                            Text("GlassMusic")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.primary)
                        }
                        Spacer()
                        ProfileStatusPill(text: String(localized: "v0.5.0 · 侧载原生版"), tint: .secondary)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                    .liquidGlassCard(cornerRadius: 18)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 110)
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .progressiveTopEdgeFade(.groupedBackground)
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
        .sheet(isPresented: $showXiaomanCard) {
            XiaomanProfileCardSheet()
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(28)
        }
    }

    private static var currentLanguageDisplayName: String {
        let code = Bundle.main.preferredLocalizations.first ?? Locale.preferredLanguages.first ?? "zh-Hans"
        if code.hasPrefix("en") { return "English" }
        if code.contains("Hant") || code.contains("TW") || code.contains("HK") { return "繁體中文" }
        return "简体中文"
    }

    private var profileHeroCard: some View {
        NavigationLink {
            PluginsCenterView(initialTab: .accounts)
        } label: {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 14) {
                    ZStack {
                        Circle()
                            .fill(
                                LinearGradient(
                                    colors: [
                                        Color(.systemGray4),
                                        Color(.systemGray2),
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .frame(width: 54, height: 54)
                            .overlay(
                                Circle()
                                    .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
                            )
                        let initial = spotify.userProfile?.displayName?.prefix(1).uppercased()
                        if let initial, !initial.isEmpty {
                            Text(initial)
                                .font(.title2.weight(.bold))
                                .foregroundStyle(.white)
                        } else {
                            Image(systemName: "person.2.fill")
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(.white)
                        }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(spotify.userProfile?.displayName ?? "账号与喜欢同步")
                                .font(.headline)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            if !connectedPlatformNames.isEmpty {
                                ProfileStatusPill(text: "已连 \(connectedPlatformNames.count) 平台", tint: .green)
                            }
                        }
                        Text(connectedPlatformNames.isEmpty
                             ? "连接 Spotify / 网易云 / QQ / 汽水 / YouTube · 同步歌单与红心"
                             : connectedPlatformNames.joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.tertiary)
                }

                HStack(spacing: 8) {
                    ProfileMetricChip(
                        label: "收藏喜欢",
                        value: "\(library.likedTracks.count) 首",
                        tint: Color.appleMusicPink
                    )
                    ProfileMetricChip(
                        label: "当前音源",
                        value: activeAudioShortMetric,
                        tint: .secondary
                    )
                    ProfileMetricChip(
                        label: "网络路由",
                        value: regionBadgeText,
                        tint: .teal
                    )
                }
            }
            .padding(16)
            .liquidGlassCard(cornerRadius: 24)
        }
        .buttonStyle(ScalePressButtonStyle(scale: 0.985))
    }

    private func refreshLogs() async {
        logEntries = await AppLogger.shared.recentEntries()
        exportedLogText = await AppLogger.shared.exportText()
    }
}

private struct PlaybackPreferencesView: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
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

            Section("显示与语音控制") {
                Toggle(isOn: $convertTraditionalToSimplified) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("繁体转简体显示")
                        Text("仅优化界面与歌词显示，不影响曲库搜索")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Label("Siri 与快捷指令已就绪", systemImage: "waveform.circle.fill")
                        .font(.subheadline.weight(.medium))
                    Text("可直接对 Siri 说：“用小满播放下一首 / 暂停 / 播放我喜欢的音乐 / 收藏这首歌 / 点歌”，亦支持快捷指令与操作按钮。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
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
        .toggleStyle(MonochromeSwitchToggleStyle())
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
    @ObservedObject private var regionStore = NetworkRegionStore.shared
    @Binding var customResolverURL: String
    @Binding var customResolverToken: String
    let diagnostics: AudioDiagnosticsStore.Snapshot
    let logEntries: [AppLogger.Entry]
    @Binding var copiedLogs: Bool
    @Binding var showLogSheet: Bool
    let onRefreshLogs: () async -> Void

    @State private var isCheckingSources = false
    @State private var healthResults: [AudioService.AudioSourceHealthCheckResult] = []
    @State private var lastHealthCheckAt: Date?
    @State private var circuitRefreshTick = 0

    private var ytRemainingCooldown: Int {
        _ = circuitRefreshTick
        return YouTubeStreamCircuitBreaker.shared.remainingCooldownSeconds()
    }

    var body: some View {
        List {
            Section {
                HStack {
                    Text("当前网络出口")
                    Spacer()
                    Text(regionStore.isOverseasAvailable ? "海外 / 代理（\(regionStore.detectedCountryCode ?? "已放行")）" : "国内直连")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if ytRemainingCooldown > 0 {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("YouTube 流熔断降级中")
                                .font(.subheadline)
                            Text("剩余 \(ytRemainingCooldown)s，期间自动优先使用 B站 / 酷我")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("解除冷却") {
                            YouTubeStreamCircuitBreaker.shared.reset()
                            circuitRefreshTick += 1
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }

                Button {
                    guard !isCheckingSources else { return }
                    isCheckingSources = true
                    Task {
                        let results = await AudioService.runSourceHealthCheck(probeTrack: player.currentTrack)
                        await onRefreshLogs()
                        await MainActor.run {
                            healthResults = results
                            lastHealthCheckAt = Date()
                            isCheckingSources = false
                            circuitRefreshTick += 1
                        }
                    }
                } label: {
                    HStack {
                        if isCheckingSources {
                            ProgressView()
                                .controlSize(.small)
                            Text("正在并发检测全部已启用音源…")
                        } else {
                            Label("一键检测全部音源连通性", systemImage: "stethoscope")
                        }
                    }
                }
                .disabled(isCheckingSources)

                ForEach(healthResults) { item in
                    HStack(alignment: .top, spacing: 10) {
                        Circle()
                            .fill(statusColor(for: item.status))
                            .frame(width: 9, height: 9)
                            .padding(.top, 5)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(item.name)
                                    .font(.subheadline.weight(.medium))
                                Spacer()
                                if item.latencyMs > 0 {
                                    Text("\(item.latencyMs) ms")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Text(item.detail)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                    .padding(.vertical, 2)
                }
            } header: {
                Text("音源健康体检")
            } footer: {
                if let checkedAt = lastHealthCheckAt {
                    Text("上次检测：\(checkedAt.formatted(date: .omitted, time: .standard)) · 结果已同步写入诊断日志。")
                } else {
                    Text("使用当前歌曲（或默认参考曲目）并发测试每个已启用音源的搜索与出流能力。")
                }
            }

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

    private func statusColor(for status: AudioService.AudioSourceHealthCheckResult.Status) -> Color {
        switch status {
        case .healthy: return .green
        case .degraded: return .orange
        case .failed: return .red
        case .skipped: return .secondary
        }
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
            .background(filter == category ? Color.appleMusicPink : Color.primary.opacity(0.10), in: Capsule())
            .foregroundStyle(filter == category ? Color.contrastOnAccent : Color.primary)
    }

    private func reload() async {
        entries = await AppLogger.shared.recentEntries()
        exportText = await AppLogger.shared.exportText()
    }
}

struct MonochromeSwitchToggleStyle: ToggleStyle {
    var activeTint: Color? = nil
    @ObservedObject private var appearance = AppAppearanceStore.shared
    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        let onTrackColor: Color = activeTint ?? appearance.accentColor
        let offTrackColor: Color = colorScheme == .dark
            ? Color.white.opacity(0.18)
            : Color(.systemGray4)
        let onKnobColor: Color = {
            if activeTint != nil {
                return .white
            }
            return appearance.contrastColor
        }()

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
                    .fill(configuration.isOn ? onTrackColor : offTrackColor)
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                configuration.isOn ? onTrackColor.opacity(0.85) : Color.primary.opacity(0.14),
                                lineWidth: 0.8
                            )
                    )
                    .frame(width: 50, height: 30)
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Circle()
                            .fill(configuration.isOn ? onKnobColor : Color.white)
                            .overlay(
                                Circle()
                                    .strokeBorder(Color.black.opacity(0.10), lineWidth: 0.5)
                            )
                            .frame(width: 24, height: 24)
                            .shadow(color: .black.opacity(0.24), radius: 2.5, y: 1)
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
