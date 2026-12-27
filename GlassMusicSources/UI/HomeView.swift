import SwiftUI

// MARK: - Shared track row

struct TrackRow: View {
    let track: Track

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(url: track.artworkURL, size: 48)
            VStack(alignment: .leading, spacing: 2) {
                Text(track.displayTitle)
                    .lineLimit(1)
                Text(track.displayArtist)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            if let duration = track.duration, duration > 0 {
                Text(duration.mmss)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
    }
}

struct ArtworkView: View {
    let url: URL?
    let size: CGFloat
    var cornerRadius: CGFloat?

    init(url: URL?, size: CGFloat, cornerRadius: CGFloat? = nil) {
        self.url = url
        self.size = size
        self.cornerRadius = cornerRadius
    }

    var body: some View {
        CachedArtworkImage(url: url)
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius ?? size * 0.18, style: .continuous))
    }
}

/// Container-filling artwork for hero banners and responsive grid cells so wide screens never show black side bars.
struct FlexibleArtworkView: View {
    let url: URL?
    var cornerRadius: CGFloat = 12

    var body: some View {
        CachedArtworkImage(url: url)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

extension TimeInterval {
    var mmss: String {
        guard isFinite, self >= 0 else { return "–:––" }
        let total = Int(self)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - Home

struct HomeView: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var spotify: SpotifyService
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var plugins: PluginManager
    @EnvironmentObject private var homeLayout: HomeLayoutStore
    @ObservedObject private var region = NetworkRegionStore.shared
    @ObservedObject private var accountSync = AccountSyncManager.shared
    @ObservedObject private var extensions = GlassExtensionManager.shared
    @Environment(\.openURL) private var openURL

    enum DiscoveryChannel: String, CaseIterable, Identifiable {
        case spotify = "Spotify"
        case netease = "网易云"
        case qqMusic = "QQ音乐"
        case qishui = "汽水音乐"
        case youtube = "YouTube"
        var id: String { rawValue }
    }

    enum SpotifyHomeFilter: String, CaseIterable, Identifiable {
        case all = "全部"
        case music = "音乐"
        case podcasts = "播客"
        var id: String { rawValue }
    }

    @Environment(\.scenePhase) private var scenePhase
    @State private var madeForYou: [SpotifyPlaylist] = []
    @State private var liked: [Track] = []
    @State private var spotifyHome = SpotifyNativeHomeFeed()
    @State private var spotifyFilter: SpotifyHomeFilter = .all
    @State private var platformHome = PlatformNativeHomeFeed()
    @State private var platformTracks: [Track] = []
    @State private var platformSecondaryTracks: [Track] = []
    @State private var isLoading = false
    @State private var loadingSource: HomeRecommendationSource?
    @State private var shelfChip = "全部"
    @State private var networkWarning: String?
    @State private var openedLocalPlaylist: LocalPlaylist?
    @State private var addSheetTrack: Track?
    @State private var showCustomizeSheet = false
    @State private var showSpotifyLogin = false
    @State private var activeLoginPlatform: LoginPlatform?
    @State private var loadTask: Task<Void, Never>?
    @State private var extensionChangeDebounceTask: Task<Void, Never>?
    @State private var loadGeneration: Int = 0
    @State private var lastLoadedAt: [HomeRecommendationSource: Date] = [:]
    @Namespace private var homeSourceNamespace

    private var activeSource: HomeRecommendationSource {
        homeLayout.recommendationSource
    }

    private var activeAccent: Color {
        activeSource.accentColor
    }

    private var accountAuthFingerprint: String {
        "\(accountSync.isSpotifySignedIn)|\(accountSync.isNetEaseSignedIn)|\(accountSync.isQQMusicSignedIn)|\(accountSync.isQishuiSignedIn)|\(accountSync.isYouTubeSignedIn)"
    }

    private func isSignedIn(for source: HomeRecommendationSource) -> Bool {
        switch source {
        case .spotify: return spotify.isLoggedIn || accountSync.isSpotifySignedIn
        case .netease: return accountSync.isNetEaseSignedIn
        case .qqMusic: return accountSync.isQQMusicSignedIn
        case .qishui: return accountSync.isQishuiSignedIn
        case .youtube: return accountSync.isYouTubeSignedIn
        }
    }

    private var effectiveSections: [HomeSectionID] {
        activeSource.nativeSectionOrder.filter { !homeLayout.hiddenSections.contains($0) }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if visibleHomeSources.isEmpty {
                        emptyShellHomeView
                    } else {
                        homeSourceSwitcherBar

                        let isCurrentEmpty = activeSource == .spotify ? spotifyHome.isEmpty : (platformTracks.isEmpty && platformHome.isEmpty)
                        if let warning = networkWarning, isCurrentEmpty {
                            HStack(spacing: 10) {
                                Image(systemName: "wifi.exclamationmark")
                                    .foregroundStyle(activeAccent)
                                Text(warning)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button("重试") {
                                    scheduleLoad(forceRefresh: true, trigger: "retry_banner")
                                }
                                .font(.caption.bold())
                                .foregroundStyle(activeAccent)
                            }
                            .padding(12)
                            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .padding(.horizontal, 20)
                        }

                        Group {
                            if activeSource == .spotify {
                                spotifyNativeHomeBody
                            } else if isLoading && platformHome.isEmpty && platformTracks.isEmpty {
                                HomeSkeletonView()
                                    .padding(.top, 8)
                            } else if !platformHome.isEmpty {
                                dedicatedNativePlatformHomeBody
                            } else if effectiveSections.isEmpty {
                                VStack(spacing: 14) {
                                    Image(systemName: "slider.horizontal.3")
                                        .font(.system(size: 38))
                                        .foregroundStyle(.secondary)
                                    Text("当前隐藏了所有首页模块")
                                        .font(.headline)
                                    Button("自定义首页展示") {
                                        showCustomizeSheet = true
                                    }
                                    .buttonStyle(WhitePillButtonStyle())
                                    .tint(activeAccent)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 60)
                            } else {
                                ForEach(effectiveSections) { section in
                                    sectionView(for: section)
                                }
                            }
                        }
                        .id(activeSource)
                        .transition(.asymmetric(
                            insertion: .opacity.combined(with: .offset(y: 8)),
                            removal: .opacity
                        ))
                        .animation(.spring(response: 0.34, dampingFraction: 0.84), value: activeSource)
                    }
                }
                .padding(.top, 8)
                .padding(.bottom, player.currentTrack == nil ? 36 : 116)
            }
            .navigationTitle(visibleHomeSources.isEmpty ? "GlassMusic" : activeSource.shortLabel)
            .appGlobalNavigationDestinations(tabIndex: 0)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showCustomizeSheet = true
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                            .foregroundStyle(.white)
                    }
                    .accessibilityLabel("自定义首页")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 14) {
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            scheduleLoad(forceRefresh: true, trigger: "toolbar_button")
                        } label: {
                            if isLoading {
                                ProgressView()
                                    .tint(.white)
                                    .scaleEffect(0.82)
                            } else {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(.white)
                            }
                        }
                        .disabled(isLoading)
                        .accessibilityLabel("刷新首页")

                        NavigationLink {
                            SettingsView()
                        } label: {
                            Image(systemName: "person.crop.circle.fill")
                                .font(.system(size: 20))
                                .foregroundStyle(.white)
                        }
                        .accessibilityLabel("个人中心与设置")
                    }
                }
            }
            .task {
                accountSync.refreshAuthStates()
                guard let first = visibleHomeSources.first else { return }
                if !visibleHomeSources.contains(homeLayout.recommendationSource) {
                    homeLayout.recommendationSource = first
                }
                hydrateFromCache(for: activeSource)
                hydratePlatformHomeCache(for: activeSource)
                scheduleLoad(forceRefresh: false, trigger: "appear")
            }
            .onChange(of: extensions.enabledHomePlatforms) { _, newPlatforms in
                extensionChangeDebounceTask?.cancel()
                guard let first = newPlatforms.first else {
                    loadTask?.cancel()
                    isLoading = false
                    networkWarning = nil
                    return
                }
                if !newPlatforms.contains(homeLayout.recommendationSource) {
                    homeLayout.recommendationSource = first
                } else {
                    hydrateFromCache(for: activeSource)
                    hydratePlatformHomeCache(for: activeSource)
                    // 400ms 防抖：批量安装/切换多个插件时合并为单次首页拉取
                    extensionChangeDebounceTask = Task {
                        try? await Task.sleep(for: .milliseconds(400))
                        guard !Task.isCancelled else { return }
                        scheduleLoad(forceRefresh: false, trigger: "extension_change")
                    }
                }
            }
            .onChange(of: homeLayout.recommendationSource) { _, newSource in
                guard visibleHomeSources.contains(newSource) else { return }
                shelfChip = "全部"
                hydrateFromCache(for: newSource)
                hydratePlatformHomeCache(for: newSource)
                scheduleLoad(forceRefresh: false, trigger: "switch_source")
            }
            .onChange(of: accountAuthFingerprint) { _, _ in
                lastLoadedAt.removeAll()
                scheduleLoad(forceRefresh: true, trigger: "auth_change")
            }
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active else { return }
                accountSync.refreshAuthStates()
                guard !isLoading else { return }
                let last = lastLoadedAt[activeSource]
                // Avoid duplicate foreground + appear storms on cold launch / quick app switch:
                // only refresh after 300s of staleness, and reuse in-flight single-flight cache.
                if let last, Date().timeIntervalSince(last) >= 300 {
                    scheduleLoad(forceRefresh: false, trigger: "foreground")
                }
            }
            .refreshable {
                // Decouple from SwiftUI's transient refreshable cancellation so scrolling while
                // Spotify Pathfinder or account APIs load does not discard the freshly fetched feed.
                loadTask?.cancel()
                await Task { @MainActor in
                    await performLoad(forceRefresh: true, trigger: "pull_refresh")
                }.value
            }
            .sheet(isPresented: $showCustomizeSheet) {
                HomeCustomizationSheet()
            }
            .sheet(isPresented: $showSpotifyLogin) {
                WebLoginSheet(
                    platform: .spotify,
                    customStartURL: spotify.inAppPKCEAuthorizationURL(),
                    finishURLPrefixes: [SpotifyConfig.loopbackRedirectURI]
                ) { result in
                    Task {
                        if let code = result.spotifyAuthCode, !code.isEmpty {
                            _ = await spotify.handleInAppPKCECallback(
                                code: code,
                                state: result.spotifyAuthState,
                                capturedCookie: result.cookieHeader
                            )
                        } else {
                            _ = await spotify.applyWebSession(
                                accessToken: result.spotifyAccessToken,
                                clientToken: result.spotifyClientToken,
                                expiresAtMs: result.spotifyExpiresAtMs,
                                spDcCookie: result.cookieHeader
                            )
                        }
                        scheduleLoad(forceRefresh: true, trigger: "spotify_login")
                    }
                }
            }
            .navigationDestination(item: $openedLocalPlaylist) { playlist in
                AppleMusicPlaylistDetailView(
                    playlistID: playlist.id,
                    title: playlist.name,
                    subtitle: playlist.platform.rawValue,
                    artworkURL: playlist.effectiveArtworkURL,
                    initialTracks: playlist.tracks
                )
            }
            .sheet(item: $activeLoginPlatform) { platform in
                WebLoginSheet(platform: platform) { result in
                    if !result.cookieHeader.isEmpty {
                        accountSync.saveCookie(result.cookieHeader, for: platform)
                    }
                    Task {
                        await syncAccountForHomePlatform(platform)
                        scheduleLoad(forceRefresh: true, trigger: "platform_login_\(platform.rawValue)")
                    }
                }
            }
            .sheet(item: $addSheetTrack) { track in
                AddToPlaylistSheet(track: track)
            }
        }
    }

    @ViewBuilder
    private var dedicatedNativePlatformHomeBody: some View {
        switch activeSource {
        case .netease:
            NetEaseNativeHomeView(
                feed: platformHome,
                isSignedIn: accountSync.isNetEaseSignedIn,
                accountName: accountSync.neteaseAccountName,
                onRequestLogin: { activeLoginPlatform = .netease },
                onSyncAccount: {
                    Task { await syncAccountForHomePlatform(.netease) }
                }
            )
        case .youtube:
            YouTubeNativeHomeView(
                feed: platformHome,
                isSignedIn: accountSync.isYouTubeSignedIn,
                isSessionIncomplete: accountSync.isYouTubeSessionIncomplete,
                onRequestLogin: { activeLoginPlatform = .youtube },
                onSyncAccount: {
                    Task { await syncAccountForHomePlatform(.youtube) }
                }
            )
        case .qqMusic:
            QQMusicNativeHomeView(
                feed: platformHome,
                isSignedIn: accountSync.isQQMusicSignedIn,
                accountName: accountSync.qqAccountName,
                onRequestLogin: { activeLoginPlatform = .qqMusic },
                onSyncAccount: {
                    Task { await syncAccountForHomePlatform(.qqMusic) }
                }
            )
        case .qishui:
            QishuiNativeHomeView(
                feed: platformHome,
                isSignedIn: accountSync.isQishuiSignedIn,
                accountName: accountSync.qishuiAccountName,
                onRequestLogin: { activeLoginPlatform = .qishui },
                onSyncAccount: {
                    Task { await syncAccountForHomePlatform(.qishui) }
                }
            )
        case .spotify:
            spotifyNativeHomeBody
        }
    }

    private func syncAccountForHomePlatform(_ platform: LoginPlatform) async {
        let msg: String
        switch platform {
        case .netease:
            msg = await accountSync.syncNetEasePersonalPlaylists(into: library)
        case .youtube:
            msg = await accountSync.syncYouTubeLibrary(into: library)
        case .qqMusic:
            msg = await accountSync.syncQQMusicPersonalPlaylists(into: library)
        case .qishui:
            msg = await accountSync.syncQishuiPlaylists(into: library)
        case .spotify:
            msg = await spotify.syncLikesBothWays(library: library)
        case .bilibili:
            msg = await accountSync.syncBilibiliFavorites(into: library)
        }
        GlassToastCenter.shared.show(
            icon: "arrow.triangle.2.circlepath.circle.fill",
            title: msg,
            tint: activeSource.brandAccentColor
        )
    }

    private func scheduleLoad(forceRefresh: Bool, trigger: String = "manual") {
        // Avoid cancelling an already in-flight fetch for the same platform (e.g. switch_source followed by appear).
        if !forceRefresh && isLoading && loadingSource == activeSource {
            return
        }
        loadTask?.cancel()
        loadTask = Task {
            await performLoad(forceRefresh: forceRefresh, trigger: trigger)
        }
    }

    @ViewBuilder
    private func sectionView(for section: HomeSectionID) -> some View {
        switch section {
        case .quickGrid:
            spotifyQuickGridSection
        case .topPicks:
            topPicksHeroSection
        case .multiPlatformCharts:
            topChartsSection
        case .dailyMix:
            madeForYouSection
        case .similarArtists:
            similarArtistsSection
        case .guessYouLike:
            guessYouLikeSection
        case .recent:
            recentSection
        case .liked:
            likedSection
        }
    }

    // MARK: - Plugin-Driven Top Platform Switcher (Pure-Shell Mode)

    private var visibleHomeSources: [HomeRecommendationSource] {
        extensions.enabledHomePlatforms
    }

    @ViewBuilder
    private var emptyShellHomeView: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    Image(systemName: "puzzlepiece.extension.fill")
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 52, height: 52)
                        .background(Color.appleMusicPink.opacity(0.22), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    VStack(alignment: .leading, spacing: 3) {
                        Text("纯空壳播放器模式")
                            .font(.title3.bold())
                        Text("未内置任何音源或平台入口，按需安装扩展后启用")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                VStack(spacing: 10) {
                    HStack(spacing: 10) {
                        Image(systemName: extensions.hasEnabledAudioExtension ? "checkmark.circle.fill" : "waveform.slash")
                            .foregroundStyle(extensions.hasEnabledAudioExtension ? Color.green : Color.orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("播放音源扩展")
                                .font(.subheadline.weight(.semibold))
                            Text(extensions.hasEnabledAudioExtension
                                 ? "已启用 \(extensions.enabledAudioExtensionCount) 个播放音源扩展"
                                 : "尚未安装：安装音源扩展后方可播放音频")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    Divider()
                    HStack(spacing: 10) {
                        Image(systemName: "rectangle.stack.badge.plus")
                            .foregroundStyle(Color.appleMusicPink)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("平台首页与登录扩展")
                                .font(.subheadline.weight(.semibold))
                            Text("安装网易云、QQ音乐、汽水音乐、Spotify 或 YouTube 扩展后，首页将自动显示对应频道与登录入口")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                }
                .padding(14)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                NavigationLink {
                    PluginsCenterView(initialTab: .extensions)
                } label: {
                    HStack {
                        Image(systemName: "arrow.down.circle.fill")
                        Text("前往扩展中心安装")
                            .font(.subheadline.bold())
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                }
                .buttonStyle(WhitePillButtonStyle())
                .tint(Color.appleMusicPink)
            }
            .padding(20)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .padding(.horizontal, 20)
            .padding(.top, 12)
        }
    }

    private var homeSourceSwitcherBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(visibleHomeSources) { source in
                    let isSel = activeSource == source
                    Button {
                        guard homeLayout.recommendationSource != source else { return }
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        withAnimation(.spring(response: 0.34, dampingFraction: 0.80)) {
                            homeLayout.recommendationSource = source
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(source.brandAccentColor)
                                .frame(width: 6, height: 6)
                                .opacity(isSel ? 1.0 : 0.72)
                            Text(source.shortLabel)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(isSel ? Color.black : Color.white)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background {
                            if isSel {
                                Capsule(style: .continuous)
                                    .fill(Color.white)
                                    .matchedGeometryEffect(id: "activeHomeSourcePill", in: homeSourceNamespace)
                                    .shadow(color: source.brandAccentColor.opacity(0.32), radius: 8, y: 2)
                            } else {
                                Capsule(style: .continuous)
                                    .fill(.ultraThinMaterial)
                                    .overlay(
                                        Capsule(style: .continuous)
                                            .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)
                                    )
                            }
                        }
                    }
                    .buttonStyle(ScalePressButtonStyle(scale: 0.95))
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 2)
        }
        .onAppear {
            if let first = visibleHomeSources.first, !visibleHomeSources.contains(homeLayout.recommendationSource) {
                homeLayout.recommendationSource = first
            }
        }
    }

    // MARK: - Authentic Native Spotify Home (Spotube-style Pathfinder + Spotify Web API)

    private func isPodcastSection(_ section: SpotifyNativeHomeSection) -> Bool {
        let lower = section.title.lowercased()
        let kws = ["播客", "podcast", "episode", "show", "有声书", "单集"]
        return kws.contains { lower.contains($0) }
    }

    @ViewBuilder
    private var spotifyNativeHomeBody: some View {
        let spotifyGreen = HomeRecommendationSource.spotify.brandAccentColor
        let topArtworkURL = spotifyHome.sections.first(where: \.isShortcut)?.items.first?.artworkURL
            ?? spotifyHome.madeForYou.first?.artworkURL
            ?? spotifyHome.playlists.first?.artworkURL
        return ZStack(alignment: .top) {
            // 原版 Spotify 顶部随首卡封面染色的柔和渐变氛围光晕
            ZStack {
                if let topArtworkURL {
                    CachedArtworkImage(url: topArtworkURL)
                        .frame(height: 220)
                        .frame(maxWidth: .infinity)
                        .blur(radius: 56)
                        .opacity(0.28)
                        .clipped()
                }
                LinearGradient(
                    colors: [spotifyGreen.opacity(0.18), Color.clear],
                    startPoint: .topLeading,
                    endPoint: .bottom
                )
            }
            .frame(height: 220)
            .allowsHitTesting(false)

            VStack(alignment: .leading, spacing: 22) {
            // Spotify 原版顶部栏：头像 + 全部 / 音乐 / 播客（Spotify 绿选中态）+ 账号同步微徽章
            HStack(spacing: 8) {
                NavigationLink {
                    SettingsView()
                } label: {
                    let initial = spotify.userProfile?.displayName?.prefix(1).uppercased()
                    Text(initial ?? "S")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.black)
                        .frame(width: 32, height: 32)
                        .background(spotify.isLoggedIn ? spotifyGreen : Color.white.opacity(0.22), in: Circle())
                }
                .buttonStyle(.plain)

                ForEach(SpotifyHomeFilter.allCases) { filter in
                    let isSel = spotifyFilter == filter
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        withAnimation(.spring(response: 0.26, dampingFraction: 0.85)) {
                            spotifyFilter = filter
                        }
                    } label: {
                        Text(filter.rawValue)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(isSel ? Color.black : Color.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(
                                isSel ? spotifyGreen : Color.white.opacity(0.11),
                                in: Capsule()
                            )
                    }
                    .buttonStyle(ScalePressButtonStyle(scale: 0.94))
                }
                Spacer(minLength: 4)
                if spotify.isLoggedIn && !spotify.needsReauthentication {
                    Button {
                        Task {
                            let msg = await spotify.syncLikesBothWays(library: library)
                            GlassToastCenter.shared.show(icon: "checkmark.circle.fill", title: msg, tint: spotifyGreen)
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: spotify.isSyncingPlaylists ? "arrow.triangle.2.circlepath" : "checkmark.seal.fill")
                                .font(.caption2)
                            Text("已同步")
                                .font(.caption2.weight(.semibold))
                        }
                        .foregroundStyle(spotifyGreen)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(spotifyGreen.opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(spotify.isSyncingPlaylists)
                }
            }
            .padding(.horizontal, 20)

            if !spotify.isLoggedIn || spotify.needsReauthentication {
                HStack(spacing: 12) {
                    Image(systemName: spotify.needsReauthentication ? "exclamationmark.triangle.fill" : "music.note.house.fill")
                        .font(.title3)
                        .foregroundStyle(spotify.needsReauthentication ? .orange : .white)
                        .frame(width: 40, height: 40)
                        .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(spotify.needsReauthentication ? "Spotify 授权已过期，请重新登录" : "登录 Spotify 获取专属原生首页")
                            .font(.subheadline.weight(.semibold))
                        Text(spotify.needsReauthentication ? "免配置应用内 PKCE 一键续签，保留已同步歌单与红心" : "应用内免配置登录，同步 Daily Mix、已点赞歌曲、最近播放与个人歌单")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    Button(spotify.needsReauthentication ? "重新登录" : "登录") {
                        showSpotifyLogin = true
                    }
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(Color.white, in: Capsule())
                }
                .padding(14)
                .liquidGlassCard(cornerRadius: 16)
                .padding(.horizontal, 20)
            }

            if isLoading && spotifyHome.isEmpty {
                VStack(spacing: 12) {
                    ProgressView().tint(.white)
                    Text("正在直连 Spotify 原生首页…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 56)
            } else if spotifyFilter == .podcasts {
                let podcastSections = spotifyHome.sections.filter { !$0.isShortcut && isPodcastSection($0) }
                if podcastSections.isEmpty {
                    ContentUnavailableView(
                        "暂无播客推荐",
                        systemImage: "mic.fill",
                        description: Text("当前账号或区域未返回播客内容，切回「全部」或「音乐」浏览歌单。")
                    )
                    .padding(.vertical, 36)
                    .frame(maxWidth: .infinity)
                    .liquidGlassCard(cornerRadius: 16)
                    .padding(.horizontal, 20)
                } else {
                    ForEach(podcastSections) { section in
                        spotifyPathfinderSectionView(section)
                    }
                }
            } else {
                // 1. Native Spotify 2x4 Quick Access Grid (Pathfinder Shortcuts + Liked Songs + Top Playlists)
                spotifyNativeQuickGrid

                // 2. Authentic Spotify Pathfinder Home Sections (filtered when "音乐" is selected)
                let visibleSections = spotifyHome.sections.filter { sec in
                    guard !sec.isShortcut else { return false }
                    return spotifyFilter == .music ? !isPodcastSection(sec) : true
                }
                ForEach(visibleSections) { section in
                    spotifyPathfinderSectionView(section)
                }

                // 3. Made For You (Discover Weekly / Daily Mix / Release Radar)
                if !spotifyHome.madeForYou.isEmpty {
                    spotifyPlaylistShelf(title: "为你打造", playlists: spotifyHome.madeForYou)
                }

                // 4. Your Top Artists
                if !spotifyHome.topArtists.isEmpty {
                    spotifyTopArtistsShelf(spotifyHome.topArtists)
                }

                // 5. Recently Played on Spotify
                if !spotifyHome.recentTracks.isEmpty {
                    spotifyTrackShelf(title: "最近播放", tracks: spotifyHome.recentTracks)
                }

                // 6. New Releases / Saved Albums
                let albumPool = spotifyHome.savedAlbums.isEmpty ? spotifyHome.newReleases : spotifyHome.savedAlbums
                if !albumPool.isEmpty {
                    spotifyAlbumShelf(title: spotifyHome.savedAlbums.isEmpty ? "最新发行" : "收藏的专辑", albums: albumPool)
                }

                // 7. Your Top Tracks
                if !spotifyHome.topTracks.isEmpty {
                    spotifyTrackListSection(title: "单曲循环", tracks: spotifyHome.topTracks)
                }

                if spotifyHome.isEmpty && !isLoading {
                    ContentUnavailableView(
                        "暂未拉取到 Spotify 原生首页",
                        systemImage: "music.note.list",
                        description: Text("请确认网络可访问 open.spotify.com，或登录 Spotify 账号后下拉刷新。")
                    )
                    .padding(.top, 24)
                }
            }
            }
        }
    }

    @ViewBuilder
    private var spotifyNativeQuickGrid: some View {
        let shortcutItems: [SpotifyNativeHomeItem] = {
            var list: [SpotifyNativeHomeItem] = []
            var seen = Set<String>()
            // 1) 原版 Spotify 2×4 快捷网格完整承接 Pathfinder HomeShortsSectionData（歌单 / 专辑 / 艺人）
            for sec in spotifyHome.sections where sec.isShortcut {
                for item in sec.items {
                    let key = "\(item.kind.rawValue):\(item.spotifyID)"
                    if seen.insert(key).inserted {
                        list.append(item)
                    }
                }
            }
            // 2) 不足 8 项时由 Made For You + 个人歌单补齐
            for pl in spotifyHome.madeForYou + spotifyHome.playlists {
                let key = "playlist:\(pl.id)"
                if seen.insert(key).inserted {
                    list.append(SpotifyNativeHomeItem(
                        id: "shortcut:\(pl.id)",
                        spotifyID: pl.id,
                        kind: .playlist,
                        title: pl.name,
                        subtitle: pl.description ?? "",
                        artworkURL: pl.artworkURL
                    ))
                }
            }
            return Array(list.prefix(8))
        }()

        let showLikedCard = !spotifyHome.likedTracks.isEmpty || !library.likedTracks.isEmpty
        if showLikedCard || !shortcutItems.isEmpty {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                if showLikedCard {
                    let likedPool = spotifyHome.likedTracks.isEmpty ? library.likedTracks : spotifyHome.likedTracks
                    NavigationLink {
                        AppleMusicPlaylistDetailView(
                            playlistID: nil,
                            title: "已点赞的歌曲",
                            subtitle: "Spotify 喜爱曲库",
                            artworkURL: likedPool.first?.artworkURL,
                            initialTracks: likedPool
                        )
                    } label: {
                        HStack(spacing: 10) {
                            ZStack {
                                LinearGradient(
                                    colors: [Color(red: 0.27, green: 0.16, blue: 0.90), Color(red: 0.56, green: 0.78, blue: 0.85)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                                Image(systemName: "heart.fill")
                                    .font(.system(size: 20, weight: .bold))
                                    .foregroundStyle(.white)
                            }
                            .frame(width: 56, height: 56)

                            Text("已点赞的歌曲")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                            Spacer(minLength: 4)
                        }
                        .padding(.trailing, 8)
                        .liquidGlassCard(cornerRadius: 8)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(ScalePressButtonStyle())
                }

                ForEach(shortcutItems.prefix(showLikedCard ? 7 : 8)) { item in
                    spotifyShortcutTile(item)
                }
            }
            .padding(.horizontal, 20)
        }
    }

    @ViewBuilder
    private func spotifyShortcutTile(_ item: SpotifyNativeHomeItem) -> some View {
        let isPlayingThis: Bool = {
            guard player.isPlaying, let current = player.currentTrack else { return false }
            return current.displayTitle.localizedCaseInsensitiveContains(item.title)
                || current.displayArtist.localizedCaseInsensitiveContains(item.title)
                || current.album.localizedCaseInsensitiveContains(item.title)
        }()

        let tileLabel = HStack(spacing: 10) {
            if item.kind == .artist {
                ArtworkView(url: item.artworkURL, size: 56, cornerRadius: 28)
                    .clipShape(Circle())
            } else {
                ArtworkView(url: item.artworkURL, size: 56, cornerRadius: 0)
            }
            Text(TextDisplayConverter.display(item.title))
                .font(.caption.weight(.bold))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            Spacer(minLength: 4)
            if isPlayingThis {
                Image(systemName: "waveform")
                    .font(.caption2.bold())
                    .foregroundStyle(HomeRecommendationSource.spotify.brandAccentColor)
            }
        }
        .padding(.trailing, 8)
        .liquidGlassCard(cornerRadius: 8)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

        switch item.kind {
        case .artist:
            NavigationLink {
                ArtistDetailView(artistName: item.title)
            } label: {
                tileLabel
            }
            .buttonStyle(ScalePressButtonStyle())

        case .album:
            NavigationLink {
                AppleMusicAlbumDetailView(album: PublicAlbum(
                    id: abs(item.spotifyID.hashValue),
                    title: item.title,
                    artist: item.subtitle,
                    artworkURL: item.artworkURL,
                    trackCount: 0,
                    releaseYear: nil,
                    spotifyAlbumID: item.spotifyID
                ))
            } label: {
                tileLabel
            }
            .buttonStyle(ScalePressButtonStyle())

        case .playlist, .track:
            NavigationLink {
                SpotifyPlaylistDetailView(
                    playlist: SpotifyPlaylist(
                        id: item.spotifyID,
                        name: item.title,
                        description: item.subtitle.isEmpty ? nil : item.subtitle,
                        images: item.artworkURL.map { [SpotifyImage(url: $0.absoluteString)] }
                    ),
                    subtitleHint: item.subtitle
                )
            } label: {
                tileLabel
            }
            .buttonStyle(ScalePressButtonStyle())
        }
    }

    @ViewBuilder
    private func spotifyPathfinderSectionView(_ section: SpotifyNativeHomeSection) -> some View {
        if section.items.count == 1, let singleItem = section.items.first {
            spotifySpotlightSectionView(title: section.title, item: singleItem)
        } else {
            VStack(alignment: .leading, spacing: 12) {
                Text(TextDisplayConverter.display(section.title))
                    .font(.title3.bold())
                    .padding(.horizontal, 20)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(section.items) { item in
                            spotifyNativeCard(item)
                        }
                    }
                    .padding(.horizontal, 20)
                }
            }
        }
    }

    /// Official Spotify mobile "Picked for you" full-width horizontal Spotlight card for true 1-item sections,
    /// eliminating lonely left-aligned square cards with dead black space on the right.
    @ViewBuilder
    private func spotifySpotlightSectionView(title: String, item: SpotifyNativeHomeItem) -> some View {
        let spotifyGreen = HomeRecommendationSource.spotify.brandAccentColor
        let kindLabel: String = {
            switch item.kind {
            case .playlist: return "歌单"
            case .album: return "专辑"
            case .artist: return "艺人"
            case .track: return "单曲"
            }
        }()

        let cardBody = HStack(alignment: .center, spacing: 14) {
            if item.kind == .artist {
                ArtworkView(url: item.artworkURL, size: 112, cornerRadius: 56)
                    .clipShape(Circle())
                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.6))
            } else {
                ArtworkView(url: item.artworkURL, size: 112, cornerRadius: 8)
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.6))
            }

            VStack(alignment: .leading, spacing: 5) {
                Text(kindLabel)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)

                Text(TextDisplayConverter.display(item.title))
                    .font(.headline.weight(.bold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                if !item.subtitle.isEmpty {
                    Text(TextDisplayConverter.display(item.subtitle))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }

                Spacer(minLength: 4)

                HStack {
                    Spacer(minLength: 0)
                    Image(systemName: "play.fill")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.black)
                        .frame(width: 32, height: 32)
                        .background(spotifyGreen, in: Circle())
                }
            }
            .frame(maxWidth: .infinity, minHeight: 112, alignment: .leading)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(
                colors: [spotifyGreen.opacity(0.08), Color.clear],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .liquidGlassCard(cornerRadius: 12)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, 20)

        VStack(alignment: .leading, spacing: 12) {
            Text(TextDisplayConverter.display(title))
                .font(.title3.bold())
                .padding(.horizontal, 20)

            switch item.kind {
            case .artist:
                NavigationLink {
                    ArtistDetailView(artistName: item.title)
                } label: {
                    cardBody
                }
                .buttonStyle(ScalePressButtonStyle())

            case .album:
                NavigationLink {
                    AppleMusicAlbumDetailView(album: PublicAlbum(
                        id: abs(item.spotifyID.hashValue),
                        title: item.title,
                        artist: item.subtitle,
                        artworkURL: item.artworkURL,
                        trackCount: 0,
                        releaseYear: nil,
                        spotifyAlbumID: item.spotifyID
                    ))
                } label: {
                    cardBody
                }
                .buttonStyle(ScalePressButtonStyle())

            case .playlist, .track:
                NavigationLink {
                    SpotifyPlaylistDetailView(
                        playlist: SpotifyPlaylist(
                            id: item.spotifyID,
                            name: item.title,
                            description: item.subtitle.isEmpty ? nil : item.subtitle,
                            images: item.artworkURL.map { [SpotifyImage(url: $0.absoluteString)] }
                        ),
                        subtitleHint: item.subtitle
                    )
                } label: {
                    cardBody
                }
                .buttonStyle(ScalePressButtonStyle())
            }
        }
    }

    @ViewBuilder
    private func spotifyNativeCard(_ item: SpotifyNativeHomeItem) -> some View {
        switch item.kind {
        case .artist:
            NavigationLink {
                ArtistDetailView(artistName: item.title)
            } label: {
                VStack(spacing: 8) {
                    ArtworkView(url: item.artworkURL, size: 128, cornerRadius: 64)
                        .clipShape(Circle())
                        .overlay(Circle().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.6))
                    Text(TextDisplayConverter.display(item.title))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .frame(width: 128)
                }
            }
            .buttonStyle(ScalePressButtonStyle())

        case .album:
            NavigationLink {
                AppleMusicAlbumDetailView(album: PublicAlbum(
                    id: abs(item.spotifyID.hashValue),
                    title: item.title,
                    artist: item.subtitle,
                    artworkURL: item.artworkURL,
                    trackCount: 0,
                    releaseYear: nil,
                    spotifyAlbumID: item.spotifyID
                ))
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    ArtworkView(url: item.artworkURL, size: 152, cornerRadius: 8)
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.6))
                    Text(TextDisplayConverter.display(item.title))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if !item.subtitle.isEmpty {
                        Text(TextDisplayConverter.display(item.subtitle))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                .frame(width: 152, alignment: .leading)
            }
            .buttonStyle(ScalePressButtonStyle())

        case .playlist, .track:
            NavigationLink {
                SpotifyPlaylistDetailView(
                    playlist: SpotifyPlaylist(
                        id: item.spotifyID,
                        name: item.title,
                        description: item.subtitle.isEmpty ? nil : item.subtitle,
                        images: item.artworkURL.map { [SpotifyImage(url: $0.absoluteString)] }
                    ),
                    subtitleHint: item.subtitle
                )
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    ArtworkView(url: item.artworkURL, size: 152, cornerRadius: 8)
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.6))
                    Text(TextDisplayConverter.display(item.title))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if !item.subtitle.isEmpty {
                        Text(TextDisplayConverter.display(item.subtitle))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                .frame(width: 152, alignment: .leading)
            }
            .buttonStyle(ScalePressButtonStyle())
        }
    }

    private func spotifyPlaylistShelf(title: String, playlists: [SpotifyPlaylist]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.title3.bold())
                .padding(.horizontal, 20)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(playlists) { pl in
                        NavigationLink {
                            SpotifyPlaylistDetailView(playlist: pl)
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                ArtworkView(url: pl.artworkURL, size: 152, cornerRadius: 10)
                                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.6))
                                Text(pl.name)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                            }
                            .frame(width: 152, alignment: .leading)
                        }
                        .buttonStyle(ScalePressButtonStyle())
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }

    private func spotifyTopArtistsShelf(_ artists: [SpotifyArtist]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("你的热门艺人")
                .font(.title3.bold())
                .padding(.horizontal, 20)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 16) {
                    ForEach(artists) { artist in
                        NavigationLink {
                            ArtistDetailView(artistName: artist.name)
                        } label: {
                            VStack(spacing: 8) {
                                ArtworkView(url: artist.artworkURL, size: 96, cornerRadius: 48)
                                    .clipShape(Circle())
                                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.6))
                                Text(artist.name)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                    .frame(width: 96)
                            }
                        }
                        .buttonStyle(ScalePressButtonStyle())
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }

    private func spotifyTrackShelf(title: String, tracks: [Track]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.title3.bold())
                .padding(.horizontal, 20)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(tracks.prefix(14)) { track in
                        Button {
                            Task { await player.play(track: track, in: tracks) }
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                ArtworkView(url: track.artworkURL, size: 132, cornerRadius: 10)
                                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.6))
                                Text(track.displayTitle)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text(track.displayArtist)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            .frame(width: 132, alignment: .leading)
                        }
                        .buttonStyle(ScalePressButtonStyle())
                        .contextMenu { TrackMenuButtons(track: track) { addSheetTrack = track } }
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }

    private func spotifyAlbumShelf(title: String, albums: [SpotifyAlbum]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.title3.bold())
                .padding(.horizontal, 20)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(albums) { album in
                        NavigationLink {
                            AppleMusicAlbumDetailView(album: PublicAlbum(
                                id: abs(album.id.hashValue),
                                title: album.name,
                                artist: album.artistNames,
                                artworkURL: album.artworkURL,
                                trackCount: 0,
                                releaseYear: nil,
                                spotifyAlbumID: album.id
                            ))
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                ArtworkView(url: album.artworkURL, size: 152, cornerRadius: 10)
                                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.6))
                                Text(album.name)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text(album.artistNames)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            .frame(width: 152, alignment: .leading)
                        }
                        .buttonStyle(ScalePressButtonStyle())
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }

    private func spotifyTrackListSection(title: String, tracks: [Track]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title)
                    .font(.title3.bold())
                Spacer()
                Button("播放全部") {
                    if let first = tracks.first {
                        Task { await player.play(track: first, in: tracks) }
                    }
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(activeAccent)
            }
            .padding(.horizontal, 20)

            LazyVStack(spacing: 0) {
                ForEach(tracks.prefix(8)) { track in
                    Button {
                        Task { await player.play(track: track, in: tracks) }
                    } label: {
                        TrackRow(track: track)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 7)
                    }
                    .buttonStyle(.plain)
                    .contextMenu { TrackMenuButtons(track: track) { addSheetTrack = track } }
                    Divider().padding(.leading, 80)
                }
            }
        }
    }

    // MARK: - Unified Native Multi-Platform Home Body (NetEase / QQ / Qishui / Apple / YouTube)

    @ViewBuilder
    private var shelfChipOptions: [String] {
        switch activeSource {
        case .qqMusic, .qishui:
            return ["全部"] + platformHome.shelves.map(\.title)
        case .youtube:
            return ["全部"] + platformHome.shelves.flatMap { $0.cards.map(\.title) }
        default:
            return []
        }
    }

    private var displayedShelves: [NativeHomeShelf] {
        guard shelfChip != "全部", shelfChipOptions.contains(shelfChip) else { return platformHome.shelves }
        switch activeSource {
        case .qqMusic, .qishui:
            return platformHome.shelves.filter { $0.title == shelfChip }
        case .youtube:
            return platformHome.shelves.compactMap { shelf in
                let cards = shelf.cards.filter { $0.title == shelfChip }
                return cards.isEmpty ? nil : NativeHomeShelf(id: shelf.id, title: shelf.title, cards: cards)
            }
        default:
            return platformHome.shelves
        }
    }

    private var secondaryShelfTracks: [Track] {
        let dailyIDs = Set(platformHome.dailyTracks.map(\.id))
        return platformHome.secondaryTracks.filter { !dailyIDs.contains($0.id) }
    }

    private var secondaryShelfTitle: String {
        switch activeSource {
        case .netease: return "新歌速递"
        case .qqMusic: return "新歌首发"
        case .qishui: return "热播流行"
        case .youtube: return "Quick picks"
        case .spotify: return ""
        }
    }

    private var secondaryTrackShelf: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(secondaryShelfTitle)
                    .font(.title3.bold())
                Spacer()
                if let first = secondaryShelfTracks.first {
                    Button {
                        Task { await player.play(track: first, in: secondaryShelfTracks) }
                    } label: {
                        Label("全部播放", systemImage: "play.fill")
                            .font(.caption.bold())
                            .foregroundStyle(activeAccent)
                    }
                }
            }
            .padding(.horizontal, 20)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(secondaryShelfTracks.prefix(12)) { track in
                        Button {
                            Task { await player.play(track: track, in: secondaryShelfTracks) }
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                ArtworkView(url: track.artworkURL, size: 140, cornerRadius: 12)
                                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.6))
                                Text(track.displayTitle)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(player.currentTrack?.id == track.id ? activeAccent : .primary)
                                    .lineLimit(1)
                                    .frame(width: 140, alignment: .leading)
                                Text(track.displayArtist)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .frame(width: 140, alignment: .leading)
                            }
                        }
                        .buttonStyle(ScalePressButtonStyle())
                        .appleMusicTrackContextMenu(track: track, onAddToPlaylist: { addSheetTrack = track })
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }

    private var listenAgainGrid: some View {
        let items = Array(library.recentTracks.prefix(6))
        return VStack(alignment: .leading, spacing: 12) {
            Text(activeSource == .youtube ? "Listen again" : "最近常听")
                .font(.title3.bold())
                .padding(.horizontal, 20)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 14) {
                ForEach(items) { track in
                    Button {
                        Task { await player.play(track: track, in: library.recentTracks) }
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            ArtworkView(url: track.artworkURL, size: 110, cornerRadius: 10)
                                .frame(maxWidth: .infinity)
                                .aspectRatio(1, contentMode: .fit)
                            Text(track.displayTitle)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text(track.displayArtist)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(ScalePressButtonStyle())
                    .appleMusicTrackContextMenu(track: track, onAddToPlaylist: { addSheetTrack = track })
                }
            }
            .padding(.horizontal, 20)
        }
    }

    private var timeGreeting: String {
        switch Calendar.current.component(.hour, from: Date()) {
        case 5..<11: return "早上好"
        case 11..<14: return "中午好"
        case 14..<18: return "下午好"
        case 18..<23: return "晚上好"
        default: return "夜深了"
        }
    }

    private var platformGreetingHeader: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(timeGreeting)
                .font(.title2.bold())
            Text(activeSource.subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
    }

    private var todayShortBadge: String {
        let comps = Calendar.current.dateComponents([.month, .day], from: Date())
        let m = comps.month ?? 1
        let d = comps.day ?? 1
        return "\(m)月\(d)日"
    }

    private func dualHeroFeatureCard(
        badge: String,
        title: String,
        subtitle: String,
        artworkURL: URL?,
        tint: Color,
        systemImage: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            ZStack(alignment: .bottomLeading) {
                if let artworkURL {
                    ArtworkView(url: artworkURL, size: 180, cornerRadius: 16)
                        .frame(maxWidth: .infinity)
                        .frame(height: 112)
                        .clipped()
                } else {
                    LinearGradient(
                        colors: [tint.opacity(0.65), tint.opacity(0.22)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    .frame(maxWidth: .infinity)
                    .frame(height: 112)
                }

                LinearGradient(
                    colors: [Color.black.opacity(0.22), Color.black.opacity(0.55), Color.black.opacity(0.88)],
                    startPoint: .top,
                    endPoint: .bottom
                )

                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 4) {
                        Image(systemName: systemImage)
                            .font(.caption2.bold())
                        Text(badge)
                            .font(.caption2.weight(.semibold))
                    }
                    .foregroundStyle(.white.opacity(0.88))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.black.opacity(0.35), in: Capsule())

                    Spacer(minLength: 6)

                    HStack(alignment: .bottom, spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(title)
                                .font(.subheadline.bold())
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            Text(subtitle)
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.76))
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        Image(systemName: "play.fill")
                            .font(.caption2.bold())
                            .foregroundStyle(.black)
                            .frame(width: 26, height: 26)
                            .background(Color.white, in: Circle())
                    }
                }
                .padding(12)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 112)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.7)
            )
        }
        .buttonStyle(ScalePressButtonStyle(scale: 0.96))
        .accessibilityLabel("\(title)，\(subtitle)")
    }

    private var youtubeQuickPicksTracks: [Track] {
        let primary = secondaryShelfTracks.count >= 4 ? secondaryShelfTracks : platformHome.dailyTracks
        return Array(primary.prefix(16))
    }

    private var youtubeQuickPicksShelf: some View {
        let tracks = youtubeQuickPicksTracks
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Quick picks")
                    .font(.title3.bold())
                Spacer()
                if let first = tracks.first {
                    Button {
                        Task { await player.play(track: first, in: tracks) }
                    } label: {
                        Text("全部播放")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.28), lineWidth: 0.9))
                    }
                    .buttonStyle(ScalePressButtonStyle(scale: 0.95))
                }
            }
            .padding(.horizontal, 20)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHGrid(
                    rows: [
                        GridItem(.fixed(58), spacing: 8),
                        GridItem(.fixed(58), spacing: 8),
                        GridItem(.fixed(58), spacing: 8),
                        GridItem(.fixed(58), spacing: 8)
                    ],
                    spacing: 14
                ) {
                    ForEach(tracks) { track in
                        HStack(spacing: 10) {
                            Button {
                                Task { await player.play(track: track, in: tracks) }
                            } label: {
                                HStack(spacing: 12) {
                                    ArtworkView(url: track.artworkURL, size: 48, cornerRadius: 6)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(track.displayTitle)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(player.currentTrack?.id == track.id ? activeAccent : .primary)
                                            .lineLimit(1)
                                        Text(track.displayArtist)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 4)
                                }
                                .frame(width: 248, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            TrackRowAccessoryMenu(track: track, onAddToPlaylist: { addSheetTrack = track })
                        }
                        .appleMusicTrackContextMenu(track: track, onAddToPlaylist: { addSheetTrack = track })
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }

    private var qishuiModeCards: [NativeHomePlaylistCard] {
        var seen = Set<String>()
        var result: [NativeHomePlaylistCard] = []
        for card in platformHome.shelves.flatMap(\.cards) {
            let key = card.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty, !seen.contains(key) else { continue }
            seen.insert(key)
            result.append(card)
            if result.count == 6 { break }
        }
        return result
    }

    private var qishuiModeGrid: some View {
        let modes = qishuiModeCards
        return VStack(alignment: .leading, spacing: 10) {
            Text("听歌模式")
                .font(.title3.bold())
                .padding(.horizontal, 20)
            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: 10),
                    GridItem(.flexible(), spacing: 10),
                    GridItem(.flexible(), spacing: 10)
                ],
                spacing: 10
            ) {
                ForEach(modes) { card in
                    Button {
                        let pool = card.tracks.isEmpty ? platformHome.dailyTracks : card.tracks
                        if let first = pool.first {
                            player.setShuffle(true)
                            Task { await player.play(track: first, in: pool) }
                        }
                    } label: {
                        HStack(spacing: 8) {
                            ArtworkView(url: card.artworkURL, size: 32, cornerRadius: 8)
                            Text(card.title)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 8)
                        .liquidGlassCard(cornerRadius: 12)
                    }
                    .buttonStyle(ScalePressButtonStyle(scale: 0.96))
                    .accessibilityLabel("播放 \(card.title) 模式")
                }
            }
            .padding(.horizontal, 20)
        }
    }

    private var nativePlatformHomeBody: some View {
        let rankingChartTitles = Set(platformRankingCharts.map {
            $0.title.replacingOccurrences(of: activeSource.shortLabel, with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
        })

        return VStack(alignment: .leading, spacing: 24) {
            platformGreetingHeader

            // 1. 平台专属首屏区（按三源交叉验证标准对齐原版模块权重与顺序）
            switch activeSource {
            case .netease:
                if !platformHome.dailyTracks.isEmpty {
                    HStack(spacing: 12) {
                        if let first = platformHome.dailyTracks.first {
                            dualHeroFeatureCard(
                                badge: todayShortBadge,
                                title: "每日推荐",
                                subtitle: "\(platformHome.dailyTracks.count) 首精选",
                                artworkURL: first.artworkURL,
                                tint: activeAccent,
                                systemImage: "calendar"
                            ) {
                                Task { await player.play(track: first, in: platformHome.dailyTracks) }
                            }
                        }
                        dualHeroFeatureCard(
                            badge: "随心听",
                            title: "私人漫游",
                            subtitle: "智能扩散连播",
                            artworkURL: platformHome.dailyTracks.dropFirst().first?.artworkURL ?? platformHome.dailyTracks.first?.artworkURL,
                            tint: Color(red: 0.18, green: 0.34, blue: 0.62),
                            systemImage: "radio"
                        ) {
                            player.setShuffle(true)
                            let spread = ShuffleEngine.spreadTracks(platformHome.dailyTracks)
                            if let pick = spread.first {
                                Task { await player.play(track: pick, in: spread) }
                            }
                        }
                    }
                    .padding(.horizontal, 20)
                }

            case .qqMusic:
                if !platformHome.dailyTracks.isEmpty {
                    HStack(spacing: 12) {
                        if let first = platformHome.dailyTracks.first {
                            dualHeroFeatureCard(
                                badge: todayShortBadge,
                                title: "每日30首",
                                subtitle: "今日已更新",
                                artworkURL: first.artworkURL,
                                tint: activeAccent,
                                systemImage: "sparkles"
                            ) {
                                Task { await player.play(track: first, in: platformHome.dailyTracks) }
                            }
                        }
                        dualHeroFeatureCard(
                            badge: "雷达电台",
                            title: "猜你喜欢",
                            subtitle: "根据口味即刻开播",
                            artworkURL: platformHome.shelves.first?.cards.first?.artworkURL ?? platformHome.dailyTracks.dropFirst().first?.artworkURL,
                            tint: Color(red: 0.12, green: 0.56, blue: 0.42),
                            systemImage: "dot.radiowaves.left.and.right"
                        ) {
                            if let seed = platformHome.dailyTracks.randomElement() {
                                Task { await player.startRadio(from: seed) }
                            }
                        }
                    }
                    .padding(.horizontal, 20)
                }

            case .qishui:
                if let hero = platformHome.shelves.first?.cards.first {
                    ZStack(alignment: .bottomLeading) {
                        ArtworkView(url: hero.artworkURL, size: 220, cornerRadius: 18)
                            .frame(maxWidth: .infinity)
                            .frame(height: 196)
                            .clipped()
                        LinearGradient(
                            colors: [.clear, Color.black.opacity(0.45), Color.black.opacity(0.88)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        HStack(alignment: .bottom, spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("汽水电台")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.white.opacity(0.76))
                                Text(hero.title)
                                    .font(.title3.bold())
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Button {
                                let pool = hero.tracks.isEmpty ? platformHome.dailyTracks : hero.tracks
                                if let first = pool.first {
                                    player.setShuffle(true)
                                    Task { await player.play(track: first, in: pool) }
                                }
                            } label: {
                                Label("开始连播", systemImage: "play.fill")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.black)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 8)
                                    .background(Color.white, in: Capsule())
                            }
                            .buttonStyle(ScalePressButtonStyle(scale: 0.94))
                        }
                        .padding(16)
                    }
                    .frame(height: 196)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .padding(.horizontal, 20)
                }
                if !qishuiModeCards.isEmpty {
                    qishuiModeGrid
                }

            case .youtube:
                // YouTube Music 原版首屏：情绪 Chips 置顶 → Listen again (3×2) → Quick picks (4行紧凑横滑)
                if shelfChipOptions.count > 2 {
                    HomeChipBar(options: shelfChipOptions, selection: $shelfChip)
                }
                if !library.recentTracks.isEmpty {
                    listenAgainGrid
                }
                if !youtubeQuickPicksTracks.isEmpty {
                    youtubeQuickPicksShelf
                }

            case .spotify:
                EmptyView()
            }

            // 2. 分类胶囊（QQ 歌单广场标签 / 汽水场景电台；YouTube 已在顶部渲染）
            if activeSource != .youtube && shelfChipOptions.count > 2 {
                HomeChipBar(options: shelfChipOptions, selection: $shelfChip)
            }

            // 2. Native Playlist Shelves (exact-title dedup for official chart shelf already shown in 排行榜)
            ForEach(displayedShelves) { shelf in
                let filteredCards = shelf.title.contains("官方榜") || shelf.title.contains("巅峰榜") || shelf.title.contains("排行榜")
                    ? ChartRankHistory.dedupedCards(shelf.cards, excludingTitles: rankingChartTitles)
                    : shelf.cards
                if !filteredCards.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text(shelf.title)
                            .font(.title3.bold())
                        Spacer()
                        if filteredCards.count > 3 {
                            NavigationLink {
                                PlatformShelfGridView(title: shelf.title, cards: filteredCards, accent: activeAccent)
                            } label: {
                                HStack(spacing: 2) {
                                    Text("查看全部")
                                    Image(systemName: "chevron.right")
                                }
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding(.horizontal, 20)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(alignment: .top, spacing: 14) {
                            ForEach(filteredCards) { card in
                                NavigationLink {
                                    AppleMusicPlaylistDetailView(
                                        playlistID: nil,
                                        title: card.title,
                                        subtitle: card.subtitle,
                                        artworkURL: card.artworkURL,
                                        initialTracks: card.tracks,
                                        accentTint: activeAccent
                                    )
                                } label: {
                                    VStack(alignment: .leading, spacing: 6) {
                                        ArtworkView(url: card.artworkURL, size: 152, cornerRadius: 12)
                                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.6))
                                        Text(card.title)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Text("\(card.tracks.count) 首歌曲 · \(card.subtitle)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    .frame(width: 152, alignment: .leading)
                                }
                                .buttonStyle(ScalePressButtonStyle())
                            }
                        }
                        .padding(.horizontal, 20)
                    }
                }
                }
            }

            // 3. Hot Tracks 3-Row Horizontal Grid（YouTube 已在顶部 Quick picks 展示，避免重复）
            if activeSource != .youtube && !platformHome.dailyTracks.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("\(activeSource.shortLabel) 热门单曲")
                            .font(.title3.bold())
                        Spacer()
                        if let first = platformHome.dailyTracks.first {
                            Button {
                                Task { await player.play(track: first, in: platformHome.dailyTracks) }
                            } label: {
                                Label("全部播放", systemImage: "play.fill")
                                    .font(.caption.bold())
                                    .foregroundStyle(activeAccent)
                            }
                        }
                    }
                    .padding(.horizontal, 20)

                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHGrid(rows: [GridItem(.fixed(64)), GridItem(.fixed(64)), GridItem(.fixed(64))], spacing: 12) {
                            ForEach(platformHome.dailyTracks.prefix(15)) { track in
                                HStack(spacing: 10) {
                                    Button {
                                        Task { await player.play(track: track, in: platformHome.dailyTracks) }
                                    } label: {
                                        HStack(spacing: 12) {
                                            ArtworkView(url: track.artworkURL, size: 52, cornerRadius: 8)
                                            VStack(alignment: .leading, spacing: 3) {
                                                Text(track.displayTitle)
                                                    .font(.subheadline.weight(.semibold))
                                                    .foregroundStyle(player.currentTrack?.id == track.id ? activeAccent : .primary)
                                                    .lineLimit(1)
                                                Text(track.displayArtist)
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                            }
                                            Spacer(minLength: 4)
                                        }
                                        .frame(width: 248, alignment: .leading)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    TrackRowAccessoryMenu(track: track, onAddToPlaylist: { addSheetTrack = track })
                                }
                                .appleMusicTrackContextMenu(track: track, onAddToPlaylist: { addSheetTrack = track })
                            }
                        }
                        .padding(.horizontal, 20)
                    }
                }
            }

            // 3.2 新歌/潮流单曲货架（网易云「新歌速递」、QQ「新歌首发」、汽水「热播流行」；YouTube 已并入顶部 Quick picks）
            if activeSource != .youtube && secondaryShelfTracks.count >= 4 {
                secondaryTrackShelf
            }

            // 3.4 排行榜横滑（网易云/QQ/汽水统一置于歌单与新歌之后，YouTube 原版首页无独立榜单横滑）
            if !platformRankingCharts.isEmpty && activeSource != .youtube {
                RankingChartsShelfView(charts: platformRankingCharts)
            }

            // 3.5 最近播放（QQ 对标最近常听 3×2 网格；YouTube 已在首屏 Listen again 渲染）
            if !library.recentTracks.isEmpty && activeSource != .youtube {
                if activeSource == .qqMusic {
                    listenAgainGrid
                } else {
                    recentSection
                }
            }

            // 4. Featured Artists Shelf
            if !platformHome.topArtists.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text("热门艺人")
                        .font(.title3.bold())
                        .padding(.horizontal, 20)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 14) {
                            ForEach(platformHome.topArtists, id: \.self) { artist in
                                let art = (platformHome.dailyTracks + platformHome.secondaryTracks)
                                    .first(where: { ArtistNormalizer.primaryArtist(from: $0.displayArtist) == artist })?
                                    .artworkURL
                                NavigationLink {
                                    ArtistDetailView(artistName: artist)
                                } label: {
                                    VStack(spacing: 8) {
                                        ArtworkView(url: art, size: 92, cornerRadius: 46)
                                            .clipShape(Circle())
                                            .overlay(Circle().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.6))
                                        Text(artist)
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                            .frame(width: 92)
                                    }
                                }
                                .buttonStyle(ScalePressButtonStyle())
                            }
                        }
                        .padding(.horizontal, 20)
                    }
                }
            }
        }
    }

    // MARK: - Platform Quick Access 2x3 Grid (Purely follows active platform switcher)

    private var quickGridTracks: [Track] {
        var seen = Set<String>()
        var result: [Track] = []
        let primaryPool = platformTracks.isEmpty ? (library.recentTracks + library.likedTracks) : platformTracks
        for t in primaryPool {
            if seen.insert(t.id).inserted {
                result.append(t)
                if result.count >= 6 { break }
            }
        }
        return result
    }

    @ViewBuilder
    private var spotifyQuickGridSection: some View {
        let items = quickGridTracks
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    ForEach(items) { track in
                        Button {
                            Task { await player.play(track: track, in: items) }
                        } label: {
                            HStack(spacing: 10) {
                                ArtworkView(url: track.artworkURL, size: 52, cornerRadius: 8)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(track.displayTitle)
                                        .font(.caption.bold())
                                        .foregroundStyle(Color.primary)
                                        .lineLimit(1)
                                    Text(track.displayArtist)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 4)
                            }
                            .padding(.trailing, 8)
                            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .contextMenu { TrackMenuButtons(track: track) { addSheetTrack = track } }
                    }
                }
                .padding(.horizontal)
            }
        }
    }

    // MARK: - 1:1 Apple Music Editorial "为你精选" Hero Cards (Pure Selected Platform)

    private var uniqueHeroTracks: [Track] {
        var seen = Set<String>()
        var result: [Track] = []
        let pool = platformTracks.isEmpty ? (library.recentTracks + library.likedTracks) : platformTracks
        for t in pool {
            if seen.insert(t.id).inserted {
                result.append(t)
                if result.count >= 8 { break }
            }
        }
        return result
    }

    private func heroKicker(for index: Int) -> String {
        switch index {
        case 0: return "\(activeSource.shortLabel) · 今日精选"
        case 1: return "\(activeSource.shortLabel) · 为你推荐"
        case 2: return "\(activeSource.shortLabel) · 人气热播"
        default: return "\(activeSource.shortLabel) · 编辑精选"
        }
    }

    @ViewBuilder
    private var topPicksHeroSection: some View {
        let heroTracks = uniqueHeroTracks
        if !heroTracks.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("为你精选")
                        .font(.title2.bold())
                    Spacer()
                    if isLoading {
                        ProgressView().controlSize(.small)
                    }
                }
                .padding(.horizontal)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 16) {
                        ForEach(Array(heroTracks.enumerated()), id: \.element.id) { idx, track in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(heroKicker(for: idx))
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)

                                Button {
                                    Task { await player.play(track: track, in: heroTracks) }
                                } label: {
                                    ZStack(alignment: .bottomLeading) {
                                        CachedArtworkImage(url: track.artworkURL)
                                            .frame(width: 268, height: 332)
                                            .clipped()

                                        LinearGradient(
                                            stops: [
                                                .init(color: .clear, location: 0.42),
                                                .init(color: .black.opacity(0.32), location: 0.68),
                                                .init(color: .black.opacity(0.84), location: 1.0),
                                            ],
                                            startPoint: .top,
                                            endPoint: .bottom
                                        )

                                        HStack(alignment: .bottom, spacing: 10) {
                                            VStack(alignment: .leading, spacing: 4) {
                                                Text(track.displayTitle)
                                                    .font(.title3.bold())
                                                    .foregroundStyle(Color.white)
                                                    .lineLimit(2)
                                                    .multilineTextAlignment(.leading)
                                                Text(track.displayArtist)
                                                    .font(.subheadline.weight(.medium))
                                                    .foregroundStyle(Color.white.opacity(0.82))
                                                    .lineLimit(1)
                                            }
                                            Spacer(minLength: 4)
                                            Image(systemName: "play.fill")
                                                .font(.system(size: 14, weight: .bold))
                                                .foregroundStyle(Color.white)
                                                .frame(width: 34, height: 34)
                                                .background(.ultraThinMaterial, in: Circle())
                                        }
                                        .padding(16)
                                    }
                                    .frame(width: 268, height: 332)
                                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                                            .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.8)
                                    )
                                    .shadow(color: Color.black.opacity(0.35), radius: 14, x: 0, y: 8)
                                }
                                .buttonStyle(ScalePressButtonStyle())
                                .contextMenu { TrackMenuButtons(track: track) { addSheetTrack = track } }
                            }
                            .frame(width: 268)
                        }
                    }
                    .padding(.horizontal)
                }
            }
        }
    }

    private var dailyMixPlaylists: [LocalPlaylist] {
        let base = platformTracks
        guard !base.isEmpty else { return [] }
        let label = activeSource.shortLabel
        let firstHalf = Array(base.prefix(12))
        let secondHalf = Array(base.dropFirst(12).prefix(12))
        var mixes = [LocalPlaylist(id: "mix:\(activeSource.rawValue):1", name: "\(label) · 每日混音 1", tracks: firstHalf)]
        if !secondHalf.isEmpty {
            mixes.append(LocalPlaylist(id: "mix:\(activeSource.rawValue):2", name: "\(label) · 每日混音 2", tracks: secondHalf))
        }
        if !platformSecondaryTracks.isEmpty {
            mixes.append(LocalPlaylist(id: "mix:\(activeSource.rawValue):3", name: "\(label) · 新歌速递", tracks: Array(platformSecondaryTracks.prefix(15))))
        }
        return mixes
    }

    private var similarArtistGroups: [(artist: String, artwork: URL?, tracks: [Track])] {
        var order: [String] = []
        var map: [String: [Track]] = [:]
        for track in platformTracks where !track.artist.isEmpty && track.artist != "SoundHelix" {
            let primary = ArtistNormalizer.primaryArtist(from: track.artist)
            guard !primary.isEmpty else { continue }
            if map[primary] == nil { order.append(primary) }
            map[primary, default: []].append(track)
        }
        return order.prefix(8).compactMap { artist in
            guard let list = map[artist], !list.isEmpty else { return nil }
            return (artist, list.first?.artworkURL, list)
        }
    }

    private var madeForYouSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("每日混音 · 为你推荐")
                    .font(.title3.bold())
                Spacer()
                if isLoading { ProgressView().controlSize(.small) }
            }
            .padding(.horizontal)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    if activeSource == .spotify {
                        ForEach(madeForYou, id: \.id) { playlist in
                            NavigationLink {
                                SpotifyPlaylistDetailView(playlist: playlist)
                            } label: {
                                VStack(alignment: .leading, spacing: 8) {
                                    ArtworkView(url: playlist.artworkURL, size: 156, cornerRadius: 14)
                                    Text(playlist.name).font(.subheadline.bold()).foregroundStyle(.primary).lineLimit(1).frame(width: 156, alignment: .leading)
                                    Text("Spotify 专属推荐").font(.caption).foregroundStyle(Color.appleMusicPink)
                                }
                            }
                            .buttonStyle(ScalePressButtonStyle())
                        }
                    }
                    ForEach(dailyMixPlaylists) { mix in
                        NavigationLink {
                            AppleMusicPlaylistDetailView(
                                playlistID: nil,
                                title: mix.name,
                                subtitle: "为你定制",
                                artworkURL: mix.effectiveArtworkURL,
                                initialTracks: mix.tracks
                            )
                        } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                ArtworkView(url: mix.tracks.first?.artworkURL, size: 156, cornerRadius: 14)
                                Text(mix.name).font(.subheadline.bold()).foregroundStyle(.primary).lineLimit(1).frame(width: 156, alignment: .leading)
                                Text("\(mix.tracks.count) 首精选").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(ScalePressButtonStyle())
                    }
                }
                .padding(.horizontal)
            }
        }
    }

    private var similarArtistsSection: some View {
        Group {
            if !similarArtistGroups.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text("相似艺人")
                        .font(.title3.bold())
                        .padding(.horizontal)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 16) {
                            ForEach(similarArtistGroups, id: \.artist) { group in
                                NavigationLink {
                                    ArtistDetailView(artistName: ArtistNormalizer.primaryArtist(from: group.artist))
                                } label: {
                                    VStack(spacing: 8) {
                                        ArtworkView(url: group.artwork, size: 88, cornerRadius: 44)
                                            .clipShape(Circle())
                                        Text(group.artist)
                                            .font(.caption.bold())
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                            .frame(width: 88)
                                    }
                                }
                                .buttonStyle(ScalePressButtonStyle())
                            }
                        }
                        .padding(.horizontal)
                    }
                }
            }
        }
    }

    private var guessYouLikeSection: some View {
        Group {
            if !platformTracks.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("猜你喜欢")
                            .font(.title3.bold())
                        Spacer()
                        Button("播放全部") {
                            if let first = platformTracks.first {
                                Task { await player.play(track: first, in: platformTracks) }
                            }
                        }
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(activeAccent)
                    }
                    .padding(.horizontal, 20)
                    LazyVStack(spacing: 0) {
                        ForEach(platformTracks.prefix(6)) { track in
                            Button {
                                Task { await player.play(track: track, in: platformTracks) }
                            } label: {
                                TrackRow(track: track)
                                    .padding(.horizontal, 20)
                                    .padding(.vertical, 7)
                            }
                            .buttonStyle(.plain)
                            .contextMenu { TrackMenuButtons(track: track) { addSheetTrack = track } }
                            Divider().padding(.leading, 80)
                        }
                    }
                }
            }
        }
    }

    private var topChartsSection: some View {
        let displayTracks = platformSecondaryTracks.isEmpty ? platformTracks : platformSecondaryTracks
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("\(activeSource.shortLabel) 热门榜单")
                    .font(.title3.bold())
                Spacer()
                if !displayTracks.isEmpty {
                    Button("播放全部") {
                        if let first = displayTracks.first {
                            Task { await player.play(track: first, in: displayTracks) }
                        }
                    }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(activeAccent)
                }
            }
            .padding(.horizontal, 20)

            if isLoading && displayTracks.isEmpty {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("正在拉取 \(activeSource.shortLabel) 热门榜单…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
            } else if displayTracks.isEmpty {
                Text("暂未拉取到 \(activeSource.shortLabel) 榜单，下拉刷新重试。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 14) {
                        ForEach(Array(displayTracks.prefix(14).enumerated()), id: \.element.id) { _, track in
                            Button {
                                Task { await player.play(track: track, in: displayTracks) }
                            } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    ArtworkView(url: track.artworkURL, size: 144, cornerRadius: 10)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.6)
                                        )
                                    Text(track.displayTitle).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1).frame(width: 144, alignment: .leading)
                                    Text(track.displayArtist).font(.caption).foregroundStyle(.secondary).lineLimit(1).frame(width: 144, alignment: .leading)
                                }
                            }
                            .buttonStyle(ScalePressButtonStyle())
                            .contextMenu { TrackMenuButtons(track: track) { addSheetTrack = track } }
                        }
                    }
                    .padding(.horizontal, 20)
                }
            }
        }
    }

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("最近播放")
                    .font(.headline)
                Spacer()
                if !library.recentTracks.isEmpty {
                    Button("清空") { library.clearRecent() }
                        .font(.subheadline)
                        .foregroundStyle(Color.appleMusicPink)
                }
            }
            .padding(.horizontal)
            if library.recentTracks.isEmpty {
                Text("播过的歌会出现在这里。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(library.recentTracks.prefix(10)) { track in
                            Button {
                                Task { await player.play(track: track, in: library.recentTracks) }
                            } label: {
                                VStack(alignment: .leading, spacing: 8) {
                                    ArtworkView(url: track.artworkURL, size: 140)
                                    Text(track.displayTitle)
                                        .font(.subheadline.bold())
                                        .lineLimit(1)
                                        .frame(width: 140, alignment: .leading)
                                    Text(track.displayArtist)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .frame(width: 140, alignment: .leading)
                                }
                            }
                            .buttonStyle(.plain)
                            .appleMusicTrackContextMenu(track: track, onAddToPlaylist: { addSheetTrack = track })
                        }
                    }
                    .padding(.horizontal)
                }
            }
        }
    }

    private var likedSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("喜欢的歌曲")
                .font(.headline)
                .padding(.horizontal)
            if spotify.isLoggedIn {
                if liked.isEmpty {
                    Text("还没有喜欢的歌曲，或加载失败。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal)
                } else {
                    ForEach(liked.prefix(10)) { track in
                        HStack(spacing: 8) {
                            Button {
                                Task { await player.play(track: track, in: liked) }
                            } label: {
                                TrackRow(track: track)
                            }
                            .buttonStyle(.plain)
                            TrackRowAccessoryMenu(track: track, onAddToPlaylist: { addSheetTrack = track })
                        }
                        .padding(.horizontal)
                        .appleMusicTrackContextMenu(track: track, onAddToPlaylist: { addSheetTrack = track })
                    }
                }
            } else if library.likedTracks.isEmpty {
                Text("在播放器点爱心，或长按一首歌选「喜欢」，喜欢的歌会出现在这里，也会同步进「资料库」。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal)
            } else {
                ForEach(library.likedTracks.prefix(10)) { track in
                    HStack(spacing: 8) {
                        Button {
                            Task { await player.play(track: track, in: library.likedTracks) }
                        } label: {
                            TrackRow(track: track)
                        }
                        .buttonStyle(.plain)
                        TrackRowAccessoryMenu(track: track, onAddToPlaylist: { addSheetTrack = track })
                    }
                    .padding(.horizontal)
                    .appleMusicTrackContextMenu(track: track, onAddToPlaylist: { addSheetTrack = track })
                }
            }
        }
    }

    private func cacheKey(for source: HomeRecommendationSource) -> String {
        "GlassMusic.homePlatformCache.v1.\(source.rawValue)"
    }

    private func hydrateFromCache(for source: HomeRecommendationSource) {
        if source == .spotify {
            if spotifyHome.isEmpty, let cached = SpotifyService.loadCachedHomeFeed(), !cached.isEmpty {
                spotifyHome = cached
                madeForYou = cached.madeForYou
                liked = cached.likedTracks
            }
            return
        }
        if let data = UserDefaults.standard.data(forKey: cacheKey(for: source)),
           let cached = try? JSONDecoder().decode([Track].self, from: data),
           !cached.isEmpty {
            platformTracks = cached
            platformSecondaryTracks = Array(cached.dropFirst(min(6, cached.count)))
        } else {
            platformTracks = []
            platformSecondaryTracks = []
        }
    }

    private func saveCache(_ tracks: [Track], for source: HomeRecommendationSource) {
        guard !tracks.isEmpty else { return }
        if let data = try? JSONEncoder().encode(Array(tracks.prefix(30))) {
            UserDefaults.standard.set(data, forKey: cacheKey(for: source))
        }
    }

    private func platformHomeCacheKey(for source: HomeRecommendationSource) -> String {
        "GlassMusic.nativePlatformHome.\(source.rawValue)"
    }

    private func hydratePlatformHomeCache(for source: HomeRecommendationSource) {
        guard source != .spotify else { return }
        if let data = UserDefaults.standard.data(forKey: platformHomeCacheKey(for: source)),
           let decoded = try? JSONDecoder().decode(PlatformNativeHomeFeed.self, from: data) {
            platformHome = decoded
        } else {
            platformHome = PlatformNativeHomeFeed()
        }
    }

    private func savePlatformHomeCache(_ feed: PlatformNativeHomeFeed, for source: HomeRecommendationSource) {
        guard !feed.isEmpty, source != .spotify else { return }
        if let data = try? JSONEncoder().encode(feed) {
            UserDefaults.standard.set(data, forKey: platformHomeCacheKey(for: source))
        }
    }

    private func performLoad(forceRefresh: Bool, trigger: String = "manual") async {
        let targetSource = activeSource
        guard extensions.isHomePlatformEnabled(targetSource) else {
            return
        }
        let signedIn = isSignedIn(for: targetSource)
        let startedAt = Date()
        if !forceRefresh,
           let last = lastLoadedAt[targetSource],
           Date().timeIntervalSince(last) < 90,
           (targetSource == .spotify ? !spotifyHome.isEmpty : (!platformHome.isEmpty || !platformTracks.isEmpty)) {
            let ageSec = Int(Date().timeIntervalSince(last))
            await AppLogger.shared.log(.home, "Skip load source=\(targetSource.rawValue) trigger=\(trigger) age=\(ageSec)s (<90s cache)")
            return
        }
        await AppLogger.shared.log(.home, "Load start source=\(targetSource.rawValue) trigger=\(trigger) forceRefresh=\(forceRefresh) signedIn=\(signedIn)")
        loadGeneration += 1
        let myGen = loadGeneration
        isLoading = true
        loadingSource = targetSource
        networkWarning = nil
        defer {
            if myGen == loadGeneration {
                isLoading = false
                loadingSource = nil
            }
        }

        if targetSource == .spotify {
            let prevSig = spotifyHome.contentSignature
            let feed = await spotify.fetchNativeHomeFeed(forceRefresh: forceRefresh)
            let elapsedMs = Int(Date().timeIntervalSince(startedAt) * 1000)
            guard myGen == loadGeneration, (forceRefresh || !Task.isCancelled), activeSource == .spotify else {
                await AppLogger.shared.log(.home, "Load discarded source=spotify trigger=\(trigger) superseded=\(myGen != loadGeneration) cancelled=\(Task.isCancelled) activeNow=\(activeSource.rawValue)")
                return
            }
            if !feed.isEmpty {
                let newSig = feed.contentSignature
                await AppLogger.shared.log(.home, "Load ok source=spotify trigger=\(trigger) elapsed=\(elapsedMs)ms sections=\(feed.sections.count) playlists=\(feed.playlists.count) liked=\(feed.likedTracks.count) changed=\(prevSig != newSig)")
                if !feed.likedTracks.isEmpty {
                    _ = library.mergeLikedFromRemote(feed.likedTracks)
                    library.upsertSyncedPlaylist(id: "plugin:spotify:liked", name: "已点赞的歌曲", tracks: feed.likedTracks)
                }
                if let displayName = spotify.userProfile?.displayName, !displayName.isEmpty {
                    accountSync.spotifyAccountName = displayName
                }
                withAnimation(.easeInOut(duration: 0.22)) {
                    spotifyHome = feed
                    madeForYou = feed.madeForYou
                    liked = feed.likedTracks
                }
                lastLoadedAt[.spotify] = Date()
                networkWarning = nil
                if forceRefresh {
                    let toastTitle = feed.likedTracks.isEmpty
                        ? "已刷新 Spotify 首页推荐"
                        : "已刷新 Spotify 首页 · 同步 \(feed.likedTracks.count) 首喜欢"
                    GlassToastCenter.shared.show(
                        icon: "arrow.clockwise",
                        title: toastTitle,
                        tint: .green
                    )
                }
            } else if spotifyHome.isEmpty {
                await AppLogger.shared.log(.home, "Load empty source=spotify trigger=\(trigger) elapsed=\(elapsedMs)ms (no cache)")
                networkWarning = "未能拉取 Spotify 原生首页，请检查网络或代理后重试"
            } else {
                await AppLogger.shared.log(.home, "Load failed source=spotify trigger=\(trigger) elapsed=\(elapsedMs)ms (kept previous cache)")
                GlassToastCenter.shared.show(
                    icon: "wifi.exclamationmark",
                    title: "Spotify 刷新超时，已保留上次内容",
                    tint: .orange
                )
            }
            return
        }

        let prevSig = platformHome.contentSignature
        var primary: [Track] = []
        var secondary: [Track] = []
        var nativeFeed = PlatformNativeHomeFeed()

        switch targetSource {
        case .spotify:
            break

        case .netease:
            nativeFeed = await NetEaseSyncPlugin.fetchNativeHomeFeed(forceRefresh: forceRefresh)
            primary = nativeFeed.dailyTracks
            secondary = nativeFeed.secondaryTracks

        case .qqMusic:
            nativeFeed = await QQMusicSyncPlugin.fetchNativeHomeFeed(forceRefresh: forceRefresh)
            primary = nativeFeed.dailyTracks
            secondary = nativeFeed.secondaryTracks

        case .qishui:
            nativeFeed = await QishuiSyncPlugin.fetchNativeHomeFeed(forceRefresh: forceRefresh)
            primary = nativeFeed.dailyTracks
            secondary = nativeFeed.secondaryTracks

        case .youtube:
            nativeFeed = await YouTubeSyncPlugin.fetchNativeHomeFeed(forceRefresh: forceRefresh)
            primary = nativeFeed.dailyTracks
            secondary = nativeFeed.secondaryTracks
        }

        let elapsedMs = Int(Date().timeIntervalSince(startedAt) * 1000)
        guard (forceRefresh || !Task.isCancelled), activeSource == targetSource else {
            await AppLogger.shared.log(.home, "Load discarded source=\(targetSource.rawValue) trigger=\(trigger) cancelled=\(Task.isCancelled) activeNow=\(activeSource.rawValue)")
            return
        }

        if forceRefresh, !nativeFeed.isEmpty {
            nativeFeed = nativeFeed.refreshedForPull()
            primary = nativeFeed.dailyTracks
            secondary = nativeFeed.secondaryTracks
        }

        if primary.isEmpty && !secondary.isEmpty {
            primary = secondary
        }

        let hasAccountShelf = nativeFeed.shelves.contains { $0.id.contains(":account") }
        let newSig = nativeFeed.contentSignature
        await AppLogger.shared.log(.home, "Load done source=\(targetSource.rawValue) trigger=\(trigger) elapsed=\(elapsedMs)ms signedIn=\(signedIn) accountShelf=\(hasAccountShelf) shelves=\(nativeFeed.shelves.count) daily=\(primary.count) changed=\(prevSig != newSig)")

        if !nativeFeed.isEmpty {
            withAnimation(.easeInOut(duration: 0.22)) {
                platformHome = nativeFeed
            }
            savePlatformHomeCache(nativeFeed, for: targetSource)
        }

        if !primary.isEmpty {
            withAnimation(.easeInOut(duration: 0.22)) {
                platformTracks = primary
                platformSecondaryTracks = secondary.isEmpty ? primary : secondary
            }
            saveCache(primary, for: targetSource)
            lastLoadedAt[targetSource] = Date()
            networkWarning = nil
            if forceRefresh {
                let suffix = hasAccountShelf ? "（含账号专属推荐）" : ""
                GlassToastCenter.shared.show(
                    icon: "arrow.clockwise",
                    title: "已刷新 \(targetSource.shortLabel) 首页\(suffix)",
                    tint: .green
                )
            }
        } else if platformTracks.isEmpty && platformHome.isEmpty {
            networkWarning = "\(targetSource.shortLabel) 当前网络请求受限，请检查网络或代理后重试"
        } else if forceRefresh {
            GlassToastCenter.shared.show(
                icon: "wifi.exclamationmark",
                title: "\(targetSource.shortLabel) 刷新失败，已保留上次内容",
                tint: .orange
            )
        }
    }
}

extension SpotifyPlaylist: Identifiable {}

// MARK: - Home Customization Sheet (Section Visibility, Order, Recommendation Source & Shuffle)

struct HomeCustomizationSheet: View {
    @EnvironmentObject private var homeLayout: HomeLayoutStore
    @EnvironmentObject private var player: AudioPlayerManager
    @ObservedObject private var extensions = GlassExtensionManager.shared
    @Environment(\.dismiss) private var dismiss
    @State private var editMode: EditMode = .active

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if extensions.enabledHomePlatforms.isEmpty {
                        Text("尚未安装任何平台扩展，请先前往扩展中心安装。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(extensions.enabledHomePlatforms) { source in
                            Button {
                                homeLayout.recommendationSource = source
                            } label: {
                                HStack(spacing: 12) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(source.title)
                                            .font(.subheadline.bold())
                                            .foregroundStyle(Color.primary)
                                        Text(source.subtitle)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if homeLayout.recommendationSource == source {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(Color.appleMusicPink)
                                    }
                                }
                            }
                        }
                    }
                } header: {
                    Text("首页推荐主源与风格")
                } footer: {
                    Text("仅显示已安装并启用的平台扩展；播放仍由已安装的独立音源扩展承接。")
                }

                Section {
                    ForEach(homeLayout.sectionOrder) { section in
                        HStack(spacing: 12) {
                            Image(systemName: section.iconName)
                                .font(.body)
                                .foregroundStyle(homeLayout.isVisible(section) ? Color.appleMusicPink : .secondary)
                                .frame(width: 24)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(section.title)
                                    .font(.subheadline.weight(.semibold))
                                Text(section.subtitle)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Toggle("", isOn: Binding(
                                get: { homeLayout.isVisible(section) },
                                set: { homeLayout.setVisible($0, for: section) }
                            ))
                            .labelsHidden()
                            .tint(Color(white: 0.45))
                        }
                    }
                    .onMove { offsets, destination in
                        homeLayout.moveSections(from: offsets, to: destination)
                    }
                } header: {
                    Text("首页展示模块（开关 & 右侧拖动排序）")
                }

                Section {
                    Button("恢复默认首页布局", role: .destructive) {
                        homeLayout.resetToDefault()
                    }
                }
            }
            .environment(\.editMode, $editMode)
            .navigationTitle("自定义首页")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .foregroundStyle(Color.appleMusicPink)
                }
            }
        }
    }
}

// MARK: - 排行榜横滑卡片与完整榜单详情（封面拼图 + 前 3 名预览 + 名次与升降）

struct PlatformRankingChart: Identifiable, Hashable {
    let id: String
    let title: String
    let subtitle: String
    let tracks: [Track]

    var collageURLs: [URL?] {
        let urls = tracks.prefix(4).map(\.artworkURL)
        return Array(urls)
    }
}

private extension HomeView {
    var platformRankingCharts: [PlatformRankingChart] {
        var charts: [PlatformRankingChart] = []
        // 从当前平台的热歌/副榜和带「榜」字的歌单卡片自动组装排行榜横滑卡
        if !platformHome.dailyTracks.isEmpty {
            charts.append(PlatformRankingChart(
                id: "\(activeSource.rawValue):hot",
                title: "\(activeSource.shortLabel) 热歌榜",
                subtitle: "实时热门 · Top \(platformHome.dailyTracks.count)",
                tracks: platformHome.dailyTracks
            ))
        }
        if !platformHome.secondaryTracks.isEmpty {
            charts.append(PlatformRankingChart(
                id: "\(activeSource.rawValue):rising",
                title: "\(activeSource.shortLabel) 飙升榜",
                subtitle: "新晋上升 · Top \(platformHome.secondaryTracks.count)",
                tracks: platformHome.secondaryTracks
            ))
        }
        for shelf in platformHome.shelves {
            for card in shelf.cards where !card.tracks.isEmpty && charts.count < 6 {
                if card.title.contains("榜") || shelf.title.contains("榜") || charts.count < 3 {
                    let cid = "\(activeSource.rawValue):\(card.id)"
                    if !charts.contains(where: { $0.id == cid }) {
                        charts.append(PlatformRankingChart(
                            id: cid,
                            title: TextDisplayConverter.display(card.title),
                            subtitle: card.subtitle.isEmpty ? "\(card.tracks.count) 首曲目" : TextDisplayConverter.display(card.subtitle),
                            tracks: card.tracks
                        ))
                    }
                }
            }
        }
        return charts
    }
}

struct RankingChartsShelfView: View {
    let charts: [PlatformRankingChart]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("排行榜")
                .font(.title3.bold())
                .padding(.horizontal, 20)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(charts) { chart in
                        NavigationLink {
                            RankingChartDetailView(chart: chart)
                        } label: {
                            VStack(alignment: .leading, spacing: 10) {
                                HStack(spacing: 12) {
                                    chartCollage(urls: chart.collageURLs)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(chart.title)
                                            .font(.subheadline.bold())
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Text(chart.subtitle)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 0)
                                    Image(systemName: "chevron.right")
                                        .font(.caption.bold())
                                        .foregroundStyle(.tertiary)
                                }

                                VStack(alignment: .leading, spacing: 5) {
                                    ForEach(Array(chart.tracks.prefix(3).enumerated()), id: \.element.id) { idx, track in
                                        HStack(spacing: 6) {
                                            Text("\(idx + 1)")
                                                .font(.caption.weight(.bold).monospacedDigit())
                                                .foregroundStyle(idx == 0 ? Color.nowPlayingAccent : .secondary)
                                                .frame(width: 14, alignment: .leading)
                                            Text(track.displayTitle)
                                                .font(.caption.weight(.medium))
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                            Text("· \(track.displayArtist)")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                    }
                                }
                            }
                            .padding(14)
                            .frame(width: 268, alignment: .leading)
                            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .liquidGlassCard(cornerRadius: 16)
                        }
                        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .buttonStyle(ScalePressButtonStyle())
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }

    @ViewBuilder
    private func chartCollage(urls: [URL?]) -> some View {
        let padded = (urls + [nil, nil, nil, nil]).prefix(4)
        let arr = Array(padded)
        VStack(spacing: 1.5) {
            HStack(spacing: 1.5) {
                ArtworkView(url: arr[0], size: 24, cornerRadius: 2)
                ArtworkView(url: arr[1], size: 24, cornerRadius: 2)
            }
            HStack(spacing: 1.5) {
                ArtworkView(url: arr[2], size: 24, cornerRadius: 2)
                ArtworkView(url: arr[3], size: 24, cornerRadius: 2)
            }
        }
        .frame(width: 50, height: 50)
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}

enum ChartRankDelta: Equatable, Sendable {
    case none
    case new
    case up(Int)
    case down(Int)
    case unchanged
}

enum ChartRankHistory {
    private static let storagePrefix = "GlassMusic.chartRankHistory.v1."

    static func computeDeltas(currentIDs: [String], previousIDs: [String]?) -> [String: ChartRankDelta] {
        guard let previousIDs, !previousIDs.isEmpty else { return [:] }
        var prevRank: [String: Int] = [:]
        for (idx, id) in previousIDs.enumerated() where prevRank[id] == nil {
            prevRank[id] = idx
        }
        var result: [String: ChartRankDelta] = [:]
        for (idx, id) in currentIDs.enumerated() {
            if let oldIdx = prevRank[id] {
                let diff = oldIdx - idx
                if diff > 0 { result[id] = .up(diff) }
                else if diff < 0 { result[id] = .down(-diff) }
                else { result[id] = .unchanged }
            } else {
                result[id] = .new
            }
        }
        return result
    }

    static func dedupedCards(_ cards: [NativeHomePlaylistCard], excludingTitles: Set<String>) -> [NativeHomePlaylistCard] {
        let normalized = Set(excludingTitles.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty })
        return cards.filter { card in
            !normalized.contains(card.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        }
    }

    static func loadAndUpdate(chartID: String, currentIDs: [String], defaults: UserDefaults = .standard) -> [String: ChartRankDelta] {
        let key = storagePrefix + chartID
        let previous = defaults.stringArray(forKey: key)
        let deltas = computeDeltas(currentIDs: currentIDs, previousIDs: previous)
        if !currentIDs.isEmpty {
            defaults.set(currentIDs, forKey: key)
        }
        return deltas
    }
}

struct RankingChartDetailView: View {
    let chart: PlatformRankingChart
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @State private var addSheetTrack: Track?
    @State private var rankDeltas: [String: ChartRankDelta] = [:]

    private func trendBadge(for trackID: String) -> (text: String, color: Color)? {
        switch rankDeltas[trackID] ?? .none {
        case .new: return ("NEW", Color.nowPlayingAccent)
        case .up(let n): return ("▲\(n)", Color.nowPlayingAccent)
        case .down(let n): return ("▼\(n)", Color.orange)
        case .unchanged: return ("—", Color.secondary)
        case .none: return nil
        }
    }

    var body: some View {
        ScrollViewReader { scrollProxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 14) {
                        ArtworkView(url: chart.tracks.first?.artworkURL, size: 88, cornerRadius: 14)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(chart.title)
                                .font(.title2.bold())
                            Text(chart.subtitle)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            HStack(spacing: 10) {
                                Button {
                                    if let first = chart.tracks.first {
                                        Task { await player.play(track: first, in: chart.tracks) }
                                    }
                                } label: {
                                    Label("播放全部", systemImage: "play.fill")
                                        .font(.caption.bold())
                                        .foregroundStyle(.black)
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 7)
                                        .background(Color.white, in: Capsule())
                                }
                                .buttonStyle(.plain)

                                Button {
                                    library.importPlaylist(name: chart.title, tracks: chart.tracks)
                                    GlassToastCenter.shared.show(icon: "checkmark.circle.fill", title: "已收藏榜单为歌单", subtitle: chart.title)
                                } label: {
                                    Label("收藏榜单", systemImage: "plus")
                                        .font(.caption.bold())
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 7)
                                        .liquidGlassCapsule()
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.top, 2)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 12)

                    LazyVStack(spacing: 0) {
                        ForEach(Array(chart.tracks.enumerated()), id: \.element.id) { index, track in
                            let isActive = player.currentTrack?.id == track.id
                            let trend = trendBadge(for: track.id)
                            HStack(spacing: 12) {
                                VStack(spacing: 2) {
                                    if isActive {
                                        NowPlayingBars(isPlaying: player.isPlaying)
                                    } else {
                                        Text("\(index + 1)")
                                            .font(.subheadline.weight(.bold).monospacedDigit())
                                            .foregroundStyle(index < 3 ? Color.nowPlayingAccent : .secondary)
                                    }
                                    if let trend {
                                        Text(trend.text)
                                            .font(.system(size: 9, weight: .bold))
                                            .foregroundStyle(trend.color)
                                    }
                                }
                                .frame(width: 28)

                                Button {
                                    Task { await player.play(track: track, in: chart.tracks) }
                                } label: {
                                    HStack(spacing: 12) {
                                        ArtworkView(url: track.artworkURL, size: 48, cornerRadius: 8)
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(track.displayTitle)
                                                .font(.body.weight(isActive ? .semibold : .medium))
                                                .foregroundStyle(isActive ? Color.nowPlayingAccent : .primary)
                                                .lineLimit(1)
                                            Text(track.displayArtist)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                        Spacer()
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                Menu {
                                    TrackMenuButtons(track: track) { addSheetTrack = track }
                                } label: {
                                    Image(systemName: "ellipsis")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                        .frame(width: 30, height: 30)
                                }
                            }
                            .padding(.horizontal, 18)
                            .padding(.vertical, 9)
                            .background(isActive ? Color.nowPlayingAccent.opacity(0.14) : Color.clear)
                            .id(track.id)
                            Divider().padding(.leading, 58)
                        }
                    }
                }
                .padding(.bottom, 110)
            }
            .overlay(alignment: .bottomTrailing) {
                LocateNowPlayingButton(tracks: chart.tracks, proxy: scrollProxy)
            }
        }
        .navigationTitle(chart.title)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $addSheetTrack) { track in
            AddToPlaylistSheet(track: track)
        }
        .onAppear {
            guard rankDeltas.isEmpty else { return }
            rankDeltas = ChartRankHistory.loadAndUpdate(
                chartID: chart.id,
                currentIDs: chart.tracks.map(\.id)
            )
        }
    }
}
