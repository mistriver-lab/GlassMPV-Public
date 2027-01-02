import SwiftUI

// MARK: - Plugin Center View (Spotube-style Modular Sync & Provider Hub)

struct PluginsCenterView: View {
    enum CenterTab: String, CaseIterable, Identifiable {
        case accounts = "账号"
        case extensions = "扩展"
        case cloud = "云同步"
        var id: String { rawValue }

        var navigationTitle: String {
            switch self {
            case .accounts: return "账号与喜欢同步"
            case .extensions: return "播放音源与扩展"
            case .cloud: return "云同步与缓存维护"
            }
        }
    }

    let initialTab: CenterTab?

    init(initialTab: CenterTab? = nil) {
        self.initialTab = initialTab
        _selectedTab = State(initialValue: initialTab ?? .accounts)
    }

    @EnvironmentObject private var plugins: PluginManager
    @EnvironmentObject private var spotify: SpotifyService
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: AudioPlayerManager
    @ObservedObject private var accounts = AccountSyncManager.shared
    @ObservedObject private var extensions = GlassExtensionManager.shared
    @ObservedObject private var storageBudget = StorageBudgetManager.shared
    @Environment(\.openURL) private var openURL

    @State private var selectedTab: CenterTab = .accounts
    @State private var didSelectInitialTab = false
    @State private var loginPlatform: LoginPlatform?
    @State private var repoURLInput: String = ""
    @State private var pinnedCount: Int = PinnedSourceStore.allPinned().count
    @State private var statusBanner: String?
    @State private var navigateToExtensions = false
    @State private var navigateToAccounts = false

    private var activeStatusMessage: String? {
        switch selectedTab {
        case .accounts:
            return statusBanner ?? accounts.syncStatusMessage ?? plugins.syncStatusMessage
        case .extensions:
            return statusBanner ?? extensions.statusMessage
        case .cloud:
            return statusBanner
        }
    }

    var body: some View {
        List {
            if let msg = activeStatusMessage {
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

            switch selectedTab {
            case .accounts:
                accountsTabSections
            case .extensions:
                extensionsTabSections
            case .cloud:
                cloudTabSections
            }
        }
        .progressiveTopEdgeFade(.groupedBackground)
        .navigationTitle(selectedTab.navigationTitle)
        .navigationDestination(isPresented: $navigateToExtensions) {
            PluginsCenterView(initialTab: .extensions)
        }
        .navigationDestination(isPresented: $navigateToAccounts) {
            PluginsCenterView(initialTab: .accounts)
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
                } else if platform == .qishui {
                    statusBanner = "汽水音乐凭证已保存，正在校验账号资料…"
                    Task {
                        let ok = await accounts.verifyQishuiSession()
                        if ok {
                            statusBanner = "汽水音乐登录成功：\(accounts.qishuiAccountName ?? "已连接")"
                        } else {
                            statusBanner = "已保存汽水音乐会话 Cookie（如需拉取完整个人歌单，请确保在汽水网页登录完成）"
                        }
                    }
                } else {
                    statusBanner = "\(platform.title) 登录成功，凭证已安全保存至 Keychain"
                }
            }
        }
        .onAppear {
            accounts.refreshAuthStates()
            pinnedCount = PinnedSourceStore.allPinned().count
            if selectedTab == .cloud {
                Task { _ = await storageBudget.refreshUsage() }
            }
            if !didSelectInitialTab {
                didSelectInitialTab = true
                if let explicit = initialTab {
                    selectedTab = explicit
                } else {
                    // 空壳首次进入若未装任何平台或音源扩展，直接落到「扩展」Tab 引导安装
                    selectedTab = (extensions.enabledLoginPlatforms.isEmpty || extensions.audioSourceExtensions.isEmpty)
                        ? .extensions
                        : .accounts
                }
            }
        }
    }

    // MARK: - Tab 1: 账号管理（Coda 风格清晰账号卡片 + 聚合喜欢同步）

    @ViewBuilder
    private var accountsTabSections: some View {
        Section {
            HStack(spacing: 12) {
                ProfileIconBadge(systemName: "heart.fill", tint: Color.appleMusicPink)
                VStack(alignment: .leading, spacing: 2) {
                    Text("跨平台聚合喜欢同步")
                        .font(.subheadline.weight(.semibold))
                    Text("本地已收藏 \(library.likedTracks.count) 首 · 同步 Spotify 双向红心及网易云/QQ/汽水「我喜欢」")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 6)
                Button(accounts.isSyncing ? "同步中" : "立即同步") {
                    Task {
                        statusBanner = await accounts.syncAllPlatformLikes(library: library, spotify: spotify)
                    }
                }
                .buttonStyle(WhitePillButtonStyle())
                .controlSize(.small)
                .tint(Color.appleMusicPink)
                .disabled(accounts.isSyncing)
            }
            .padding(.vertical, 2)
        } header: {
            Text("喜欢与收藏聚合")
        }

        Section {
            if extensions.enabledLoginPlatforms.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        Image(systemName: "puzzlepiece.extension")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("尚未安装平台扩展")
                                .font(.subheadline.weight(.semibold))
                            Text("纯空壳模式下，请先前往「播放音源与扩展」安装对应平台扩展（网易云、QQ音乐、汽水音乐、Spotify、YouTube、Bilibili），再在此登录管理账号。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Button {
                        navigateToExtensions = true
                    } label: {
                        Label("前往扩展中心安装平台扩展", systemImage: "arrow.right.circle.fill")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.appleMusicPink)
                    .controlSize(.small)
                }
                .padding(.vertical, 4)
            } else {
                ForEach(extensions.enabledLoginPlatforms) { platform in
                    accountCardRow(for: platform)
                }
            }
        } header: {
            HStack {
                Text("已启用平台账号（\(extensions.enabledLoginPlatforms.count)）")
                Spacer()
                Button("管理平台扩展") {
                    navigateToExtensions = true
                }
                .font(.caption.weight(.semibold))
                .textCase(nil)
            }
        } footer: {
            Text("仅显示已安装并启用的平台扩展对应的账号；凭证加密保存于 iOS Keychain，歌单同步与红心聚合互不干扰。")
        }

        Section {
            Button(role: .destructive) {
                KeychainStore.clearAllCredentials()
                spotify.signOut()
                accounts.refreshAuthStates()
                statusBanner = "已清除所有平台的本地 Keychain 登录凭证"
            } label: {
                Label("一键清除全部平台登录凭证（Keychain）", systemImage: "trash.slash.fill")
                    .font(.subheadline.weight(.medium))
            }
        } footer: {
            Text("卸载重装 App 后系统 Keychain 会保留历史凭证；如需彻底重置所有平台登录态，可点击上方按钮一键清空。")
        }
    }

    private func platformAuthMethodTag(_ platform: LoginPlatform) -> String {
        switch platform {
        case .netease: return "扫码 / 网页 / Cookie"
        case .qqMusic: return "QQ·微信扫码 / 网页"
        case .spotify: return "网页会话 / OAuth"
        case .bilibili: return "B站扫码 / 网页"
        case .youtube: return "Google 网页会话"
        case .qishui: return "抖音·汽水扫码 / 短信"
        }
    }

    private func platformBrandGradient(_ platform: LoginPlatform) -> [Color] {
        switch platform {
        case .netease:
            return [Color(red: 0.78, green: 0.12, blue: 0.16), Color(red: 0.42, green: 0.06, blue: 0.10)]
        case .qqMusic:
            return [Color(red: 0.14, green: 0.68, blue: 0.40), Color(red: 0.07, green: 0.34, blue: 0.22)]
        case .spotify:
            return [Color(red: 0.10, green: 0.68, blue: 0.32), Color(red: 0.05, green: 0.28, blue: 0.15)]
        case .bilibili:
            return [Color(red: 0.94, green: 0.40, blue: 0.56), Color(red: 0.22, green: 0.52, blue: 0.80)]
        case .youtube:
            return [Color(red: 0.85, green: 0.14, blue: 0.16), Color(red: 0.36, green: 0.06, blue: 0.08)]
        case .qishui:
            return [Color(red: 0.10, green: 0.72, blue: 0.70), Color(red: 0.12, green: 0.30, blue: 0.46)]
        }
    }

    @ViewBuilder
    private func accountCardRow(for platform: LoginPlatform) -> some View {
        let signedIn = isSignedIn(platform)
        let accent = platformColor(platform)
        let grad = platformBrandGradient(platform)
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 12) {
                Image(systemName: platform.iconName)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 42, height: 42)
                    .background(
                        LinearGradient(colors: grad, startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.8)
                    )

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(platform.title)
                            .font(.headline)
                        Text(signedIn ? "已连接" : "未登录")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(signedIn ? Color.green : accent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background((signedIn ? Color.green : accent).opacity(0.16), in: Capsule())
                    }
                    Text(signedIn ? accountSubtitle(platform) : platformAuthMethodTag(platform))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                if !signedIn {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        loginPlatform = platform
                    } label: {
                        Text("登录")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(
                                LinearGradient(colors: grad, startPoint: .leading, endPoint: .trailing),
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                }
            }

            if signedIn {
                HStack(spacing: 8) {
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
                                    statusBanner = "YouTube 完整会话已就绪（含 LOGIN_INFO + SAPISID）"
                                case .qqMusic:
                                    statusBanner = await accounts.syncQQMusicPersonalPlaylists(into: library)
                                case .qishui:
                                    statusBanner = await accounts.syncQishuiPlaylists(into: library)
                                }
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .tint(accent)
                    }

                    if platform == .qishui {
                        Button("校验登录态") {
                            Task {
                                let ok = await accounts.verifyQishuiSession()
                                statusBanner = ok
                                    ? "汽水音乐会话有效：\(accounts.qishuiAccountName ?? "已连接")"
                                    : "汽水音乐会话已过期或未生效，请重新登录"
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    Spacer()

                    Button("切换账号") {
                        loginPlatform = platform
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                    Button("退出", role: .destructive) {
                        accounts.signOut(platform)
                        if platform == .spotify {
                            spotify.signOut()
                        }
                        statusBanner = "已退出 \(platform.title)"
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                }
            }
        }
        .padding(12)
        .background(
            LinearGradient(
                colors: [grad[0].opacity(signedIn ? 0.14 : 0.10), Color(.secondarySystemGroupedBackground).opacity(0.65)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(accent.opacity(signedIn ? 0.34 : 0.18), lineWidth: 0.9)
        )
        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
        .listRowBackground(Color.clear)
    }

    // MARK: - Tab 2: 扩展中心（保留纯空壳特色 · 音源 / 平台 / 订阅源三层分明）

    @ViewBuilder
    private var extensionsTabSections: some View {
        // 2.1 播放音源扩展
        Section {
            if !extensions.hasRecommendedAudioInstalled {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("快捷安装：推荐主力音源（B站 + YouTube）")
                            .font(.subheadline.weight(.semibold))
                        Text("纯空壳模式无内置音源，一键安装原生增强引擎即可畅播全平台曲目")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("一键安装") {
                        Task {
                            do {
                                _ = try await extensions.installRecommendedAudioSources()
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
            }

            if extensions.hasOverlappingAggregatorAndNativeAudio {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("检测到重叠音源（聚合音源与原生音源同时启用）")
                            .font(.caption.weight(.semibold))
                        Text("聚合音源与 B站/YouTube 原生增强音源功能重叠，建议停用聚合音源避免重复解析。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("停用聚合") {
                        extensions.setAudioEnabled(false, for: GlassExtensionManager.officialAggregatorExtensionID)
                        player.reloadCurrentTrackWithNewPriority()
                        statusBanner = "已停用轻量聚合音源，优先使用原生增强引擎"
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .tint(.orange)
                }
                .padding(.vertical, 2)
            }

            if extensions.audioSourceExtensions.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "waveform.slash")
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("未安装播放音源扩展")
                            .font(.subheadline.weight(.semibold))
                        Text("装包默认零内置音源，安装音源扩展后方可播放。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 2)
            } else {
                ForEach(Array(extensions.audioSourceExtensions.enumerated()), id: \.element.id) { idx, ext in
                    let total = extensions.audioSourceExtensions.count
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text("\(idx + 1). \(ext.manifest.displayName)")
                                    .font(.subheadline.weight(.semibold))
                                Text(ext.manifest.isStandaloneAudioSource ? "纯音源·免登录" : "音源轨道")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(Color.contrastOnAccent)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.appleMusicPink, in: Capsule())
                            }
                            Text("v\(ext.manifest.version)\(ext.manifest.author.map { " · \($0)" } ?? "")")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if total > 1 {
                            HStack(spacing: 4) {
                                Button {
                                    extensions.moveAudioExtension(id: ext.id, offset: -1)
                                    player.reloadCurrentTrackWithNewPriority()
                                } label: {
                                    Image(systemName: "arrow.up")
                                        .font(.caption.weight(.bold))
                                        .frame(width: 24, height: 24)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                                .disabled(idx == 0)
                                .accessibilityLabel("上移优先级")

                                Button {
                                    extensions.moveAudioExtension(id: ext.id, offset: 1)
                                    player.reloadCurrentTrackWithNewPriority()
                                } label: {
                                    Image(systemName: "arrow.down")
                                        .font(.caption.weight(.bold))
                                        .frame(width: 24, height: 24)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                                .disabled(idx >= total - 1)
                                .accessibilityLabel("下移优先级")
                            }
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
                .onMove { source, destination in
                    extensions.moveAudioExtensions(from: source, to: destination)
                    player.reloadCurrentTrackWithNewPriority()
                }
            }
        } header: {
            Text("播放音源优先级（从上到下依次解析）")
        } footer: {
            Text("排在最上方的已启用音源会优先解析播放；使用 ↑ / ↓ 或拖拽即可调整先后顺序，调整后立即对当前歌曲生效。")
                .font(.caption)
        }

        // 2.1.5 聚合音源内部通道顺序（仅在聚合音源启用时展示）
        if extensions.audioSourceExtensions.contains(where: { $0.id == GlassExtensionManager.officialAggregatorExtensionID && $0.isAudioEnabled }) {
            Section {
                ForEach(Array(extensions.aggregatorChannels.enumerated()), id: \.element.id) { idx, item in
                    let total = extensions.aggregatorChannels.count
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(idx + 1). \(item.channel.displayName)")
                                .font(.subheadline.weight(.semibold))
                            Text(item.channel.subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        HStack(spacing: 4) {
                            Button {
                                extensions.moveAggregatorChannel(id: item.id, offset: -1)
                                player.reloadCurrentTrackWithNewPriority()
                            } label: {
                                Image(systemName: "arrow.up")
                                    .font(.caption.weight(.bold))
                                    .frame(width: 24, height: 24)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                            .disabled(idx == 0)
                            .accessibilityLabel("上移内部通道优先级")

                            Button {
                                extensions.moveAggregatorChannel(id: item.id, offset: 1)
                                player.reloadCurrentTrackWithNewPriority()
                            } label: {
                                Image(systemName: "arrow.down")
                                    .font(.caption.weight(.bold))
                                    .frame(width: 24, height: 24)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                            .disabled(idx >= total - 1)
                            .accessibilityLabel("下移内部通道优先级")
                        }
                        Toggle("", isOn: Binding(
                            get: { item.isEnabled },
                            set: {
                                extensions.setAggregatorChannelEnabled($0, for: item.id)
                                player.reloadCurrentTrackWithNewPriority()
                            }
                        ))
                        .labelsHidden()
                        .tint(Color.appleMusicPink)
                    }
                }
                .onMove { source, destination in
                    extensions.moveAggregatorChannels(from: source, to: destination)
                    player.reloadCurrentTrackWithNewPriority()
                }
            } header: {
                Text("聚合音源内部通道顺序（B 站 / YouTube）")
            } footer: {
                Text("控制 GlassMusic 聚合音源内部 Bilibili 与 YouTube 的解析先后顺序；首个通道无流或超时将自动回退至下一通道。")
                    .font(.caption)
            }
        }

        // 2.2 平台与首页扩展
        Section {
            if extensions.catalogExtensions.isEmpty {
                Text("暂未安装平台扩展，可在下方官方扩展源中按需安装。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(extensions.catalogExtensions) { ext in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(ext.manifest.displayName)
                                    .font(.subheadline.weight(.semibold))
                                Text("平台频道")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.indigo, in: Capsule())
                            }
                            Text("v\(ext.manifest.version) · 控制该平台首页频道与账号入口")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let rawPlatform = ext.manifest.resolvedPlatformID,
                           let platform = LoginPlatform(rawValue: rawPlatform),
                           ext.isCatalogEnabled {
                            Button(isSignedIn(platform) ? "已登录" : "去登录") {
                                if isSignedIn(platform) {
                                    navigateToAccounts = true
                                } else {
                                    loginPlatform = platform
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                            .tint(isSignedIn(platform) ? .green : Color.appleMusicPink)
                        }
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
        } header: {
            Text("平台与首页扩展（决定首页频道与登录入口）")
        }

        // 2.3 扩展源与市场
        Section {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("GlassMusic 官方扩展源")
                        .font(.subheadline.weight(.semibold))
                    Text(extensions.repositories.contains { $0.url == GlassExtensionManager.officialRepositoryURL }
                         ? "已订阅官方源，可展开下方目录按需安装或更新"
                         : "一键订阅官方源，获取免登录聚合音源与各平台扩展")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(extensions.repositories.contains { $0.url == GlassExtensionManager.officialRepositoryURL } ? "刷新源" : "订阅官方源") {
                    Task {
                        do {
                            _ = try await extensions.syncOfficialRepository()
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
                TextField("粘贴第三方扩展源 index.json 地址", text: $repoURLInput)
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

            ForEach(extensions.repositories) { repo in
                let audioEntries = repo.entries.filter { $0.isAudioCategory }
                let platformEntries = repo.entries.filter { !$0.isAudioCategory && $0.isPlatformCategory }
                let otherEntries = repo.entries.filter { !$0.isAudioCategory && !$0.isPlatformCategory }

                DisclosureGroup("\(repo.name)（\(audioEntries.count) 音源 · \(platformEntries.count) 平台）") {
                    if !audioEntries.isEmpty {
                        Text("播放音源扩展")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(Color.appleMusicPink)
                            .padding(.top, 2)
                        ForEach(audioEntries) { entry in
                            repoEntryRow(entry: entry, repoURL: repo.url)
                        }
                    }
                    if !platformEntries.isEmpty {
                        Text("平台与首页扩展")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.indigo)
                            .padding(.top, 6)
                        ForEach(platformEntries) { entry in
                            repoEntryRow(entry: entry, repoURL: repo.url)
                        }
                    }
                    if !otherEntries.isEmpty {
                        Text("其他扩展")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.secondary)
                            .padding(.top, 6)
                        ForEach(otherEntries) { entry in
                            repoEntryRow(entry: entry, repoURL: repo.url)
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
                    .padding(.top, 4)
                }
            }
        } header: {
            Text("扩展源与市场")
        } footer: {
            Text("音源与平台彻底解耦：安装音源扩展解锁全网播放，安装平台扩展解锁该平台首页频道与账号登录。")
        }
    }

    @ViewBuilder
    private func repoEntryRow(entry: GlassExtensionRepoEntry, repoURL: String) -> some View {
        let installedExt = extensions.installed.first { $0.id == entry.id }
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("\(entry.name) v\(entry.version)")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(entry.isDeprecated ? .secondary : .primary)
                    if let tag = entry.tag, !tag.isEmpty {
                        Text(tag)
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(entry.isRecommended ? Color.contrastOnAccent : (entry.isDeprecated ? Color.orange : Color.secondary))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(
                                entry.isRecommended
                                    ? Color.appleMusicPink
                                    : (entry.isDeprecated ? Color.orange.opacity(0.18) : Color.primary.opacity(0.08)),
                                in: Capsule()
                            )
                    }
                }
                if let desc = entry.description, !desc.isEmpty {
                    Text(desc)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer()
            Button(installedExt == nil ? "安装" : (installedExt?.manifest.version == entry.version ? "已安装" : "更新")) {
                Task {
                    do {
                        _ = try await extensions.install(entry: entry, from: repoURL)
                        statusBanner = extensions.statusMessage
                    } catch {
                        statusBanner = error.localizedDescription
                    }
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .tint(installedExt == nil ? Color.appleMusicPink : (installedExt?.manifest.version == entry.version ? .green : .orange))
            .disabled(extensions.isWorking)
        }
    }

    // MARK: - Tab 3: 云同步与缓存维护

    @ViewBuilder
    private var cloudTabSections: some View {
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

        Section {
            storageCapacitySummaryRow

            Picker("自动缓存上限", selection: $storageBudget.cacheBudgetMB) {
                ForEach(StorageBudgetManager.budgetOptionsMB, id: \.self) { mb in
                    Text(mb == 0 ? "不限制" : (mb >= 1024 ? "\(mb / 1024) GB" : "\(mb) MB"))
                        .tag(mb)
                }
            }
            .onChange(of: storageBudget.cacheBudgetMB) { _, _ in
                Task {
                    let reclaimed = await storageBudget.enforceBudgetIfNeeded()
                    if reclaimed > 0 {
                        statusBanner = "已按新预算自动清理 \(StorageLimitPlanner.formatBytes(reclaimed))"
                    }
                }
            }

            Button(role: .destructive) {
                Task {
                    let reclaimed = await storageBudget.clearEvictableCaches()
                    statusBanner = reclaimed > 0
                        ? "已清理封面、网络与日志缓存，释放 \(StorageLimitPlanner.formatBytes(reclaimed))"
                        : "当前无需清理（可清理缓存为 0）"
                }
            } label: {
                HStack {
                    Label("一键清理可回收缓存（保留离线下载）", systemImage: "trash")
                    Spacer()
                    Text(StorageLimitPlanner.formatBytes(storageBudget.snapshot.evictableBytes))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(storageBudget.isBusy || storageBudget.snapshot.evictableBytes == 0)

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
            } else {
                Text("暂无单曲换源记忆")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("存储预算与缓存维护")
        } footer: {
            Text("超出缓存上限时会自动按最久未用（LRU）淘汰封面与网络缓存；手动下载的离线歌曲永久受保护，不会被自动清理。")
        }
    }

    @ViewBuilder
    private var storageCapacitySummaryRow: some View {
        let snap = storageBudget.snapshot
        let denom = max(Double(snap.totalBytes), Double(max(storageBudget.limitBytes, 1)))
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("本地空间占用")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(StorageLimitPlanner.formatBytes(snap.totalBytes))
                    .font(.subheadline.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.secondary)
            }

            GeometryReader { geo in
                let w = max(geo.size.width, 1)
                let artW = CGFloat(Double(snap.artworkBytes) / denom) * w
                let netW = CGFloat(Double(snap.urlCacheBytes + snap.logBytes) / denom) * w
                let dlW = CGFloat(Double(snap.downloadBytes) / denom) * w
                HStack(spacing: 2) {
                    if artW > 0 {
                        Rectangle().fill(Color.pink).frame(width: max(4, artW))
                    }
                    if netW > 0 {
                        Rectangle().fill(Color.blue).frame(width: max(4, netW))
                    }
                    if dlW > 0 {
                        Rectangle().fill(Color.green).frame(width: max(4, dlW))
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.08))
                .clipShape(Capsule())
            }
            .frame(height: 8)

            HStack(spacing: 12) {
                storageLegendDot(color: .pink, title: "封面", bytes: snap.artworkBytes)
                storageLegendDot(color: .blue, title: "网络/日志", bytes: snap.urlCacheBytes + snap.logBytes)
                storageLegendDot(color: .green, title: "下载", bytes: snap.downloadBytes)
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }

    private func storageLegendDot(color: Color, title: String, bytes: Int64) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text("\(title) \(StorageLimitPlanner.formatBytes(bytes))")
                .monospacedDigit()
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
        case .kuwo: return "酷我 320K 官方 CDN 直链 · 免登录零 Cookie，强拦截 6 秒试听占位，专补 B 站缺失的华语独立与氛围电子原唱"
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
