import SwiftUI
import UIKit

@main
struct GlassMusicApp: App {
    @StateObject private var player = AudioPlayerManager()
    @StateObject private var spotify = SpotifyService()
    @StateObject private var library = LibraryStore()
    @StateObject private var downloads = DownloadManager()
    @StateObject private var plugins = PluginManager()
    @StateObject private var homeLayout = HomeLayoutStore()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(player)
                .environmentObject(spotify)
                .environmentObject(library)
                .environmentObject(downloads)
                .environmentObject(plugins)
                .environmentObject(homeLayout)
                .tint(Color.white)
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
    @State private var selectedTab = 0
    @State private var showFullPlayer = false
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
            Tab("设置", systemImage: "gearshape.fill", value: 3) {
                SettingsView()
            }
        }
        .tint(Color.white)
        .tabBarMinimizeBehavior(.onScrollDown)
        .tabViewBottomAccessory {
            MiniPlayerView(namespace: playerNamespace) {
                guard player.currentTrack != nil, !showFullPlayer else { return }
                withAnimation(.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.30)) {
                    showFullPlayer = true
                }
            }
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
            // Spotify 红心双向同步：本地新增红心实时推送；启动后延迟拉取并回写。
            library.onLikeAdded = { track in
                Task { await spotify.pushLikedTracksToSpotify([track]) }
            }
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if spotify.isLoggedIn {
                await spotify.syncLikesBothWays(library: library)
            }
        }
        .overlay {
            if showFullPlayer {
                FullPlayerView(namespace: playerNamespace) {
                    // FullPlayerView already drove its own single-pass 120Hz slide-out animation;
                    // unmount immediately without stacking a second competing transition.
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        showFullPlayer = false
                    }
                }
                .transition(.move(edge: .bottom))
                .zIndex(100)
            }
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
    @Environment(\.openURL) private var openURL
    @AppStorage(CustomResolverConfig.baseURLKey) private var customResolverURL = ""
    @AppStorage(CustomResolverConfig.tokenKey) private var customResolverToken = ""
    @State private var diagnostics = AudioDiagnosticsStore.Snapshot()
    @State private var logEntries: [AppLogger.Entry] = []
    @State private var exportedLogText = ""
    @State private var showLogSheet = false

    var body: some View {
        NavigationStack {
            List {
                Section("账号、音源与同步中心") {
                    NavigationLink {
                        PluginsCenterView()
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "person.crop.circle.badge.checkmark")
                                .font(.title3)
                                .foregroundStyle(Color.black)
                                .frame(width: 34, height: 34)
                                .background(Color.white, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            VStack(alignment: .leading, spacing: 2) {
                                Text("账号登录与播放音源管理")
                                    .font(.headline)
                                Text("Spotify / 汽水音乐 / B站 / 网易云 / QQ 登录、音源排序与云同步")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                Section("播放与随机算法") {
                    Picker("随机播放算法", selection: $player.shuffleAlgorithm) {
                        ForEach(ShuffleAlgorithm.allCases) { algo in
                            Text(algo.title).tag(algo)
                        }
                    }
                    Text(player.shuffleAlgorithm.subtitle)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("播放音源状态") {
                    HStack {
                        Text("当前优先级")
                        Spacer()
                        Text(AudioSourcePriorityStore.currentOrder().map(\.label).joined(separator: " → "))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    HStack {
                        Text("当前这首在用")
                        Spacer()
                        Text(player.resolvedProviderDetail ?? player.resolvedSource?.label ?? "尚未播放")
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Text("首页推荐平台与播放音源完全解耦：无论首页切到 Spotify 还是其他平台，播放始终优先使用最优可用音源（默认 B站优先）。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("自建解析器（可选）") {
                    TextField("服务地址，如 http://192.168.1.10:8787", text: $customResolverURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    SecureField("访问令牌（可选，Bearer Token）", text: $customResolverToken)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if !customResolverURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Button("清除自建解析器", role: .destructive) {
                            customResolverURL = ""
                            customResolverToken = ""
                        }
                    }
                    Text("接口约定：GET /resolve?v={videoID}&q={query}，返回 JSON {url, format, headers, provider}。配置后将作为最高优先级真音源。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("真实音源诊断") {
                    HStack {
                        Text("Piped 实例")
                        Spacer()
                        Text(diagnostics.lastInstanceUsed?.replacingOccurrences(of: "https://", with: "") ?? "尚未使用")
                            .foregroundStyle(.secondary)
                    }
                    if let detail = diagnostics.lastProviderDetail {
                        HStack {
                            Text("最近成功音源")
                            Spacer()
                            Text(detail)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    if let lastError = diagnostics.lastResolveError {
                        Text("上次失败：\(lastError)")
                            .font(.footnote)
                            .foregroundStyle(Color.appleMusicPink)
                    }
                    ForEach(diagnostics.recentFailures.dropFirst().prefix(3), id: \.self) { item in
                        Text(item)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    HStack {
                        Button("刷新诊断") {
                            Task { diagnostics = await AudioDiagnosticsStore.shared.snapshot() }
                        }
                        .foregroundStyle(Color.appleMusicPink)
                        Spacer()
                        if !diagnostics.recentFailures.isEmpty {
                            Button("清空记录") {
                                Task {
                                    await AudioDiagnosticsStore.shared.clearErrors()
                                    diagnostics = await AudioDiagnosticsStore.shared.snapshot()
                                }
                            }
                            .foregroundStyle(.secondary)
                        }
                    }
                }
                Section("实时诊断日志") {
                    HStack {
                        Text("已记录日志")
                        Spacer()
                        Text("\(logEntries.count) 条")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(logEntries.prefix(3)) { entry in
                        Text(entry.formatted)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Button {
                        showLogSheet = true
                    } label: {
                        Label("查看实时日志", systemImage: "doc.text.magnifyingglass")
                            .foregroundStyle(Color.appleMusicPink)
                    }
                    Button {
                        Task {
                            if let fileURL = await AppLogger.shared.writeExportFile() {
                                GlassMusicSharePresenter.present(fileURL: fileURL)
                            }
                        }
                    } label: {
                        Label("分享日志 .txt 文件（支持微信 / 隔空投送）", systemImage: "square.and.arrow.up")
                            .foregroundStyle(Color.appleMusicPink)
                    }
                    Button {
                        UIPasteboard.general.string = exportedLogText
                    } label: {
                        Label("复制日志文本到剪贴板", systemImage: "doc.on.doc")
                            .foregroundStyle(.secondary)
                    }
                    if !logEntries.isEmpty {
                        Button("清空诊断日志", role: .destructive) {
                            Task {
                                await AppLogger.shared.clear()
                                await refreshLogs()
                            }
                        }
                    }
                }
                Section("黑名单") {
                    if library.blacklistedTrackIDs.isEmpty && library.blacklistedArtists.isEmpty {
                        Text("黑名单是空的。长按一首歌选「加入黑名单」，自动切歌时会跳过它；也可以拉黑整个艺人。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(library.blacklistedTrackIDs, id: \.self) { id in
                            HStack {
                                Text(id)
                                    .lineLimit(1)
                                Spacer()
                                Button("移出") {
                                    library.removeBlacklistedTrack(id: id)
                                }
                                .foregroundStyle(Color.appleMusicPink)
                            }
                        }
                        ForEach(library.blacklistedArtists, id: \.self) { artist in
                            HStack {
                                Text("艺人：\(artist)")
                                    .lineLimit(1)
                                Spacer()
                                Button("移出") {
                                    library.removeBlacklistedArtist(artist)
                                }
                                .foregroundStyle(Color.appleMusicPink)
                            }
                        }
                    }
                }
                Section("演示模式") {
                    Text("内置 9 首演示歌曲，无需登录即可播放。打开「首页」，点任意一首演示歌曲即可。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("歌词") {
                    HStack {
                        Text("同步偏移")
                        Spacer()
                        Button("−0.5s") { player.adjustLyricsOffset(by: -0.5) }
                        Text(String(format: "%+.1fs", player.lyricsOffset))
                            .monospacedDigit()
                            .frame(minWidth: 56)
                        Button("+0.5s") { player.adjustLyricsOffset(by: 0.5) }
                    }
                    Text("歌词高亮的句子如果总是偏早或偏晚，在这里调整。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("关于") {
                    Text("GlassMusic 0.5.0——苹果音乐风格原生播放器。支持自定义首页展示模块、Spotify 均衡/智能随机算法、Apple Music 逐字流光歌词与多平台音源自动故障转移。未上架应用商店，仅可侧载安装（AltStore / Sideloadly / TrollStore）。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("设置")
            .task {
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
        }
    }

    private func refreshLogs() async {
        logEntries = await AppLogger.shared.recentEntries()
        exportedLogText = await AppLogger.shared.exportText()
    }
}

private struct LogViewerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [AppLogger.Entry] = []
    @State private var exportText = ""
    @State private var filter: AppLogger.Category? = nil

    private var filteredEntries: [AppLogger.Entry] {
        guard let filter else { return entries }
        return entries.filter { $0.category == filter }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        filterChip(title: "全部", category: nil)
                        ForEach([AppLogger.Category.audio, .player, .lyrics, .metadata, .spotify], id: \.rawValue) { cat in
                            filterChip(title: cat.rawValue, category: cat)
                        }
                    }
                    .padding(.horizontal)
                }
                List(filteredEntries) { entry in
                    Text(entry.formatted)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                }
                .listStyle(.plain)
            }
            .navigationTitle("实时日志")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                ToolbarItemGroup(placement: .topBarTrailing) {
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
