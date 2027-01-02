import SwiftUI

struct LocalOfflineVideoItem: Identifiable, Hashable, Sendable {
    var id: String { url.path }
    let url: URL
    let name: String
    let sizeBytes: Int64
    let modifiedAt: Date

    @MainActor
    var formattedSize: String {
        SharedFormatters.byteCount.string(fromByteCount: sizeBytes)
    }
}

@MainActor
struct InfuseHomeShellView<PhotosTile: View>: View {
    @ObservedObject var coordinator: PlayerCoordinator
    @ObservedObject private var mediaSourceStore: MediaSourceStore
    @ObservedObject private var watchHistoryStore: WatchHistoryStore
    @ObservedObject private var preferencesStore: UserPreferencesStore

    @Binding var showURLPrompt: Bool
    @Binding var showAddMediaSourceSheet: Bool
    @Binding var showHistorySheet: Bool
    @Binding var showEnhancementSheet: Bool
    @Binding var showDiagnosticSheet: Bool
    @Binding var showChangelogSheet: Bool
    @ViewBuilder let photosPickerTile: () -> PhotosTile

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var selectedTab: Int = 0
    @State private var offlineFiles: [LocalOfflineVideoItem] = []
    @State private var pendingDeleteOfflineItem: LocalOfflineVideoItem?
    @State private var showClearOfflineConfirm: Bool = false
    @State private var pendingDeleteAccount: MediaSourceAccount?

    init(
        coordinator: PlayerCoordinator,
        showURLPrompt: Binding<Bool>,
        showAddMediaSourceSheet: Binding<Bool>,
        showHistorySheet: Binding<Bool>,
        showEnhancementSheet: Binding<Bool>,
        showDiagnosticSheet: Binding<Bool>,
        showChangelogSheet: Binding<Bool>,
        @ViewBuilder photosPickerTile: @escaping () -> PhotosTile
    ) {
        self.coordinator = coordinator
        self._mediaSourceStore = ObservedObject(wrappedValue: coordinator.mediaSourceStore)
        self._watchHistoryStore = ObservedObject(wrappedValue: coordinator.watchHistoryStore)
        self._preferencesStore = ObservedObject(wrappedValue: coordinator.preferencesStore)
        self._showURLPrompt = showURLPrompt
        self._showAddMediaSourceSheet = showAddMediaSourceSheet
        self._showHistorySheet = showHistorySheet
        self._showEnhancementSheet = showEnhancementSheet
        self._showDiagnosticSheet = showDiagnosticSheet
        self._showChangelogSheet = showChangelogSheet
        self.photosPickerTile = photosPickerTile
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            Tab("首页", systemImage: "house.fill", value: 0) {
                homeTab
            }

            Tab("片源", systemImage: "folder.fill", value: 1) {
                sourcesTab
            }

            Tab("设置", systemImage: "gearshape.fill", value: 2) {
                settingsTab
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .tint(.white)
        .onAppear {
            reloadOfflineFiles()
        }
        .onChange(of: selectedTab) { _, newValue in
            if newValue == 0 {
                reloadOfflineFiles()
            }
        }
        .confirmationDialog(
            "删除离线缓存「\(pendingDeleteOfflineItem?.name ?? "")」？",
            isPresented: Binding(get: { pendingDeleteOfflineItem != nil }, set: { if !$0 { pendingDeleteOfflineItem = nil } }),
            titleVisibility: .visible
        ) {
            Button("确认删除", role: .destructive) {
                if let url = pendingDeleteOfflineItem?.url {
                    try? FileManager.default.removeItem(at: url)
                    reloadOfflineFiles()
                }
                pendingDeleteOfflineItem = nil
            }
        }
        .confirmationDialog("清理全部 \(offlineFiles.count) 部离线缓存影片？", isPresented: $showClearOfflineConfirm, titleVisibility: .visible) {
            Button("确认清理全部", role: .destructive) { clearOfflineCache() }
        }
        .confirmationDialog(
            "移除片源「\(pendingDeleteAccount?.name ?? "")」？",
            isPresented: Binding(get: { pendingDeleteAccount != nil }, set: { if !$0 { pendingDeleteAccount = nil } }),
            titleVisibility: .visible
        ) {
            Button("确认移除", role: .destructive) {
                if let acc = pendingDeleteAccount {
                    preferencesStore.removePins(forAccountID: acc.id)
                    mediaSourceStore.delete(accountID: acc.id)
                }
                pendingDeleteAccount = nil
            }
        }
    }

    // MARK: - Tab 1: 首页

    private var homeTab: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 20) {
                    if coordinator.hasPendingCrashReport {
                        Button {
                            showDiagnosticSheet = true
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.orange)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("检测到上次播放异常闪退（黑匣子已记录）")
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(.primary)
                                    Text(coordinator.pendingCrashSummary.isEmpty ? "点击立即查看 / 一键复制或导出闪退日志" : coordinator.pendingCrashSummary)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                                Spacer(minLength: 4)
                                Image(systemName: "chevron.right")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(12)
                            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.orange.opacity(0.14)))
                            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.orange.opacity(0.45), lineWidth: 0.8))
                        }
                        .buttonStyle(.plain)
                    }

                    if !watchHistoryStore.entries.isEmpty {
                        continueWatchingSection
                    }

                    if !mediaSourceStore.accounts.isEmpty {
                        HomeQuickSourcesStrip(
                            coordinator: coordinator,
                            mediaSourceStore: mediaSourceStore,
                            watchHistoryStore: watchHistoryStore,
                            preferencesStore: preferencesStore
                        )
                    }

                    pinnedFoldersSection

                    quickOpenSection

                    if !offlineFiles.isEmpty {
                        offlineLibrarySection
                    }
                }
                .frame(maxWidth: horizontalSizeClass == .regular ? 1040 : 680)
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.always)
            .refreshable { await Task { @MainActor in await reloadOfflineFilesAsync() }.value }
            .glassMPVProgressiveTopEdgeFade()
            .navigationTitle("首页")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button { showAddMediaSourceSheet = true } label: { Label("添加云端片源", systemImage: "externaldrive.badge.plus") }
                        Button { coordinator.presentLocalVideoPicker() } label: { Label("打开本地文件", systemImage: "folder") }
                        Button { showURLPrompt = true } label: { Label("打开网络串流", systemImage: "link") }
                    } label: {
                        Image(systemName: "plus.circle")
                    }
                }
            }
        }
    }

    private var continueWatchingSection: some View {
        let carouselItems = watchHistoryStore.continueWatchingEntries.isEmpty
            ? Array(watchHistoryStore.entries.prefix(10))
            : watchHistoryStore.continueWatchingEntries

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("继续观看")
                    .font(.title3.bold())
                Spacer()
                Button {
                    showHistorySheet = true
                } label: {
                    HStack(spacing: 3) {
                        Text("全部 (\(watchHistoryStore.entries.count))")
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .bold))
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.white.opacity(0.08), in: Capsule())
                }
                .buttonStyle(.plain)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(carouselItems) { entry in
                        ContinueWatchingCard(
                            entry: entry,
                            thumbnailURL: watchHistoryStore.thumbnailURL(for: entry),
                            onPlay: {
                                coordinator.resumeFromHistory(entry)
                            },
                            onPlayFromBeginning: {
                                coordinator.resumeFromHistory(entry, fromBeginning: true)
                            },
                            onToggleCompleted: {
                                watchHistoryStore.markCompleted(id: entry.id, completed: !entry.isCompleted)
                            },
                            onDelete: {
                                watchHistoryStore.remove(id: entry.id)
                            }
                        )
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    private var pinnedFoldersSection: some View {
        let validPins = preferencesStore.pinnedFolders.filter { pin in
            mediaSourceStore.accounts.contains { $0.id == pin.accountID }
        }
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("收藏夹")
                    .font(.title3.bold())
                Spacer()
                Button {
                    selectedTab = 1
                } label: {
                    Text(mediaSourceStore.accounts.isEmpty ? "添加片源" : "浏览全部片源")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                }
            }

            if validPins.isEmpty {
                Button {
                    if mediaSourceStore.accounts.isEmpty {
                        showAddMediaSourceSheet = true
                    } else {
                        selectedTab = 1
                    }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "star.fill")
                            .font(.title3)
                            .foregroundStyle(.yellow)
                            .frame(width: 40, height: 40)
                            .background(Color.yellow.opacity(0.14), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(mediaSourceStore.accounts.isEmpty ? "添加夸克 / Emby / WebDAV 片源" : "将常用追剧目录钉选到首页")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                            Text(mediaSourceStore.accounts.isEmpty ? "接入网盘或媒体库后即可两步直接看剧" : "前往「片源」打开任意目录，点击右上角 ☆ 或长按文件夹即可固定在此")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(14)
                    .background(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(Color.white.opacity(0.06))
                            .overlay(
                                RoundedRectangle(cornerRadius: 18, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.12), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                            )
                    )
                }
                .buttonStyle(.plain)
            } else {
                let columns = [GridItem(.adaptive(minimum: 165, maximum: 260), spacing: 10)]
                GlassEffectContainer(spacing: 12) {
                    LazyVGrid(columns: columns, spacing: 10) {
                        ForEach(validPins) { pin in
                            if let account = mediaSourceStore.accounts.first(where: { $0.id == pin.accountID }) {
                                NavigationLink {
                                    CloudDirectoryBrowserView(
                                        account: account,
                                        store: mediaSourceStore,
                                        watchHistoryStore: watchHistoryStore,
                                        preferencesStore: preferencesStore,
                                        initialFolderKey: pin.folderKey,
                                        initialFolderTitle: pin.folderTitle,
                                        showsCloseButton: false,
                                        onPlay: { request, seekTo in coordinator.openCloudStream(request, seekTo: seekTo) },
                                        onDownloadLocal: { localURL in coordinator.open(url: localURL, isSecurityScoped: false) }
                                    )
                                } label: {
                                    let accent: Color = .white
                                    HStack(spacing: 10) {
                                        Image(systemName: "folder.fill")
                                            .font(.title3)
                                            .foregroundStyle(accent)
                                            .frame(width: 36, height: 36)
                                            .background(accent.opacity(0.16), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(pin.folderTitle).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                                            Text("\(pin.sourceKind.shortBadge) · \(pin.accountName)").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                        }
                                        Spacer(minLength: 0)
                                    }
                                    .padding(12)
                                    .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 18))
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button(role: .destructive) {
                                        preferencesStore.removePin(id: pin.id)
                                    } label: {
                                        Label("取消首页收藏", systemImage: "star.slash")
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private var quickOpenSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("快速打开")
                .font(.title3.bold())

            GlassEffectContainer(spacing: 12) {
                HStack(spacing: 10) {
                    Button { coordinator.presentLocalVideoPicker() } label: {
                        VStack(spacing: 6) {
                            Image(systemName: "folder.fill").font(.title3).foregroundStyle(.white)
                            Text("本地文件").font(.caption.weight(.semibold)).foregroundStyle(.primary)
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 14)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 18))

                    photosPickerTile()

                    Button { showURLPrompt = true } label: {
                        VStack(spacing: 6) {
                            Image(systemName: "link").font(.title3).foregroundStyle(.white)
                            Text("网络串流").font(.caption.weight(.semibold)).foregroundStyle(.primary)
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 14)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 18))
                }
            }
        }
    }

    private var offlineLibrarySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("本地离线片库").font(.title3.bold())
                Spacer()
                Text("\(offlineFiles.count) 部").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            LazyVStack(spacing: 8) {
                ForEach(offlineFiles) { file in
                    Button { coordinator.open(url: file.url, isSecurityScoped: false) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "internaldrive.fill").font(.callout).foregroundStyle(.white)
                                .frame(width: 34, height: 34)
                                .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(file.name).font(.subheadline.weight(.medium)).foregroundStyle(.primary).lineLimit(1)
                                Text(file.formattedSize).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "play.circle.fill").font(.title3).foregroundStyle(.white)
                        }
                        .padding(11).background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button(role: .destructive) { pendingDeleteOfflineItem = file } label: { Label("删除本地缓存", systemImage: "trash") }
                    }
                }
            }
        }
    }

    // MARK: - Tab 2: 片源

    private var sourcesTab: some View {
        NavigationStack {
            List {
                if mediaSourceStore.accounts.isEmpty {
                    Section {
                        VStack(spacing: 12) {
                            ContentUnavailableView(
                                "尚未添加云端片源",
                                systemImage: "externaldrive.badge.icloud",
                                description: Text("接入夸克网盘、Emby 媒体库或 WebDAV / Alist，即点即播并支持首页目录收藏。")
                            )
                            Button {
                                showAddMediaSourceSheet = true
                            } label: {
                                Label("添加第一个片源", systemImage: "plus.circle.fill")
                                    .font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.white)
                            .foregroundStyle(.black)
                        }
                        .padding(.vertical, 8)
                    }
                } else {
                    Section("已挂载片源") {
                        ForEach(mediaSourceStore.accounts) { account in
                            NavigationLink {
                                CloudDirectoryBrowserView(
                                    account: account,
                                    store: mediaSourceStore,
                                    watchHistoryStore: watchHistoryStore,
                                    preferencesStore: preferencesStore,
                                    showsCloseButton: false,
                                    onPlay: { request, seekTo in
                                        coordinator.openCloudStream(request, seekTo: seekTo)
                                    },
                                    onDownloadLocal: { localURL in
                                        coordinator.open(url: localURL, isSecurityScoped: false)
                                    }
                                )
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: account.kind.iconName)
                                        .font(.title3)
                                        .foregroundStyle(.white)
                                        .frame(width: 38, height: 38)
                                        .background(
                                            Color.white.opacity(0.14),
                                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        )
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(account.name)
                                            .font(.subheadline.weight(.semibold))
                                        Text(account.kind.displayName)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .padding(.vertical, 2)
                            }
                        }
                        .onDelete { offsets in
                            if let idx = offsets.first {
                                pendingDeleteAccount = mediaSourceStore.accounts[idx]
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .glassMPVProgressiveTopEdgeFade(baseColor: Color(.systemGroupedBackground))
            .navigationTitle("片源")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showAddMediaSourceSheet = true
                    } label: {
                        Label("添加", systemImage: "plus")
                    }
                }
            }
        }
    }

    // MARK: - Tab 3: 设置

    private var settingsTab: some View {
        NavigationStack {
            List {
                Section("播放与追剧") {
                    Toggle("连续播放下一集", isOn: Binding(
                        get: { preferencesStore.continuousPlayback },
                        set: { newVal in
                            preferencesStore.continuousPlayback = newVal
                            coordinator.setLooping(!newVal)
                        }
                    )).tint(.green)

                    Toggle("片尾显示「即将播放下一集」倒计时", isOn: $preferencesStore.autoShowUpNextCard).tint(.green)

                    Picker("快进 / 快退步长", selection: $preferencesStore.skipIntervalSeconds) {
                        Text("10 秒").tag(10)
                        Text("15 秒").tag(15)
                        Text("30 秒").tag(30)
                    }

                    Picker("默认跳过片头时长", selection: $preferencesStore.defaultSkipIntroSeconds) {
                        Text("关闭 (0 秒)").tag(0); Text("60 秒").tag(60)
                        Text("85 秒").tag(85); Text("90 秒").tag(90); Text("120 秒").tag(120)
                    }

                    Toggle("默认充满屏幕 (裁边去黑边)", isOn: Binding(
                        get: { preferencesStore.defaultAspectFill },
                        set: { newVal in
                            preferencesStore.defaultAspectFill = newVal
                            coordinator.setAspectFill(newVal)
                        }
                    )).tint(.green)
                }

                Section("手势与画面") {
                    Toggle("启用播放手势（滑动 / 捏合 / 长按倍速）", isOn: $preferencesStore.gesturesEnabled).tint(.green)
                    Toggle("退后台自动开启画中画 (PiP)", isOn: $preferencesStore.autoPictureInPicture).tint(.green)
                    Toggle("默认展开播放器左上角参数面板（可用顶栏 i 切换）", isOn: $preferencesStore.showDeveloperHUD).tint(.green)
                }

                Section("画质增强与 ANE 光流") {
                    Button { showEnhancementSheet = true } label: {
                        HStack {
                            Label("默认光流档位与超分增强", systemImage: "sparkles").foregroundStyle(.primary)
                            Spacer()
                            Text("\(coordinator.currentEnhancementSummary) · \(coordinator.videoEnhancementPreset.shortBadge)").font(.caption).foregroundStyle(.secondary)
                            Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                        }
                    }
                }

                Section("实验室开发功能") {
                    Toggle("开放 60 / 120fps 实验性高帧补帧", isOn: Binding(
                        get: { preferencesStore.labHighFPSTiersEnabled },
                        set: { enabled in
                            preferencesStore.labHighFPSTiersEnabled = enabled
                            if !enabled && coordinator.opticalFlowTargetFPS != .x2 { coordinator.setOpticalFlowTargetFPS(.x2) }
                        }
                    )).tint(.green)
                    Text("默认关闭：主界面专注提供原帧直通与 2× 极致优化补帧；开启后显示 60 / 120fps 实验档位。")
                        .font(.caption2).foregroundStyle(.secondary)
                    if preferencesStore.labHighFPSTiersEnabled {
                        Toggle("强制 60 / 120fps 保持 2× 高清分辨率", isOn: Binding(
                            get: { preferencesStore.labHighFPSLowResFallbackEnabled },
                            set: { coordinator.setLabHighFPSLowResFallbackEnabled($0) }
                        )).tint(.green)
                        Text("默认关闭：60/120fps 优先稳帧分辨率阶梯；开启后云端流优先尝试 1080p/810p，算力超预算时自动降分辨率。")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }

                Section("本地缓存与历史") {
                    let totalBytes = offlineFiles.reduce(Int64(0)) { $0 + $1.sizeBytes }
                    let formattedTotal = SharedFormatters.byteCount.string(fromByteCount: totalBytes)
                    LabeledContent("离线缓存影片", value: "\(offlineFiles.count) 部（\(formattedTotal)）")

                    if !offlineFiles.isEmpty {
                        Button(role: .destructive) {
                            showClearOfflineConfirm = true
                        } label: {
                            Label("清理全部离线缓存影片", systemImage: "trash")
                        }
                    }

                    Button {
                        showHistorySheet = true
                    } label: {
                        Label("管理观看记录 (\(watchHistoryStore.entries.count))", systemImage: "clock.arrow.circlepath")
                    }
                }

                Section("诊断与关于") {
                    Button { showDiagnosticSheet = true } label: {
                        HStack {
                            Label("运行日志与硬件体检", systemImage: "waveform.path.ecg").foregroundStyle(.primary)
                            Spacer()
                            if coordinator.hasPendingCrashReport { Circle().fill(.red).frame(width: 8, height: 8) }
                            Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                        }
                    }
                    Button { showChangelogSheet = true } label: {
                        HStack {
                            Label("版本与更新记录", systemImage: "doc.text").foregroundStyle(.primary)
                            Spacer()
                            Text("v\(AppReleaseInfo.releaseTag)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .glassMPVProgressiveTopEdgeFade(baseColor: Color(.systemGroupedBackground))
            .navigationTitle("设置")
        }
    }

    private func reloadOfflineFiles() { Task { @MainActor in await reloadOfflineFilesAsync() } }

    private func reloadOfflineFilesAsync() async {
        let dir = LocalMediaImporter.importsDirectory
        let items = await Task.detached(priority: .utility) { Self.scanOfflineFiles(in: dir) }.value
        offlineFiles = items
    }

    nonisolated static func scanOfflineFiles(in dir: URL) -> [LocalOfflineVideoItem] {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        let parsed: [LocalOfflineVideoItem] = urls.compactMap { url in
            let ext = url.pathExtension.lowercased()
            guard CloudMediaItem.supportedVideoExtensions.contains(ext) else { return nil }
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            return LocalOfflineVideoItem(
                url: url,
                name: url.lastPathComponent,
                sizeBytes: Int64(values?.fileSize ?? 0),
                modifiedAt: values?.contentModificationDate ?? Date.distantPast
            )
        }
        return parsed.sorted { $0.modifiedAt > $1.modifiedAt }
    }

    private func clearOfflineCache() {
        for item in offlineFiles { try? FileManager.default.removeItem(at: item.url) }
        reloadOfflineFiles()
    }
}
