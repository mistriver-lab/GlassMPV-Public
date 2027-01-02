import SwiftUI

public struct BookshelfView: View {
    @ObservedObject public var bookshelfStore: BookshelfStore
    @ObservedObject public var settingsStore: ReaderSettingsStore
    @ObservedObject public var configStore: SourceConfigStore
    @ObservedObject private var ttsService = TTSPlayerService.shared
    public var onTapAccount: () -> Void

    @Environment(\.openURL) private var openURL
    @State private var selectedGroup: String = "全部"
    @State private var sortOrder: BookshelfSortOrder = .recentRead
    @State private var shelfSearchText: String = ""
    @State private var showShelfSearch: Bool = false
    @State private var isGridMode: Bool = true
    @State private var isSyncing: Bool = false
    @State private var readerLaunch: ReaderLaunchRoute?
    @Namespace private var bookTransitionNamespace
    @State private var activeSyncTask: Task<Void, Never>?
    @State private var didInitialAutoSync: Bool = false

    // 批量管理状态
    @State private var isSelectionMode: Bool = false
    @State private var selectedBookIds: Set<String> = []
    @State private var showBatchGroupSheet: Bool = false
    @State private var showBatchDeleteConfirm: Bool = false
    @State private var showNewGroupAlert: Bool = false
    @State private var newGroupNameInput: String = ""
    @State private var batchStatusToast: String?
    @State private var isBatchCaching: Bool = false
    @State private var syncWarningBanner: String?

    private let gridColumns = [
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14)
    ]

    public init(
        bookshelfStore: BookshelfStore,
        settingsStore: ReaderSettingsStore,
        configStore: SourceConfigStore,
        onTapAccount: @escaping () -> Void
    ) {
        self.bookshelfStore = bookshelfStore
        self.settingsStore = settingsStore
        self.configStore = configStore
        self.onTapAccount = onTapAccount
    }

    private var displayedItems: [BookshelfEntry] {
        bookshelfStore.sortedEntries(
            for: selectedGroup,
            sortOrder: sortOrder,
            searchQuery: shelfSearchText
        )
    }

    private var selectedEntries: [BookshelfEntry] {
        bookshelfStore.entries.filter { selectedBookIds.contains($0.id) }
    }

    private var allDisplayedSelected: Bool {
        let items = displayedItems
        guard !items.isEmpty else { return false }
        return items.allSatisfy { selectedBookIds.contains($0.id) }
    }

    public var body: some View {
        NavigationStack {
            shelfScrollRoot
                .background(GlassReadPalette.pageBackground.ignoresSafeArea())
                .glassReadProgressiveTopEdgeFade()
                .navigationTitle(isSelectionMode ? "已选 \(selectedBookIds.count) 本" : "书架")
                .navigationBarTitleDisplayMode(isSelectionMode ? .inline : .large)
                .toolbar {
                    if isSelectionMode {
                        ToolbarItem(placement: .topBarLeading) {
                            Button(allDisplayedSelected ? "取消全选" : "全选") {
                                GlassHaptics.selection()
                                let items = displayedItems
                                if allDisplayedSelected {
                                    for item in items { selectedBookIds.remove(item.id) }
                                } else {
                                    for item in items { selectedBookIds.insert(item.id) }
                                }
                            }
                            .fontWeight(.medium)
                        }
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("完成") {
                                exitSelectionMode()
                            }
                            .fontWeight(.semibold)
                        }
                    } else {
                        ToolbarItem(placement: .topBarTrailing) {
                            HStack(spacing: 12) {
                                Button {
                                    withAnimation(.easeInOut(duration: 0.2)) {
                                        showShelfSearch.toggle()
                                        if !showShelfSearch { shelfSearchText = "" }
                                    }
                                } label: {
                                    Image(systemName: showShelfSearch ? "magnifyingglass.circle.fill" : "magnifyingglass")
                                }
                                .accessibilityLabel("书架内搜索")

                                Menu {
                                    Section("云端同步") {
                                        Button {
                                            Task { await triggerSyncDetached() }
                                        } label: {
                                            Label("智能同步云端书架与进度", systemImage: "arrow.triangle.2.circlepath")
                                        }
                                        Button {
                                            Task { await triggerSyncDetached(forceAdoptRemote: true) }
                                        } label: {
                                            Label("强制以云端进度覆盖本地", systemImage: "icloud.and.arrow.down")
                                        }
                                        Button {
                                            Task { await pushAllLocalProgressToCloud() }
                                        } label: {
                                            Label("上传本地阅读进度到云端", systemImage: "icloud.and.arrow.up")
                                        }
                                    }
                                    Section("书架排序") {
                                        ForEach(BookshelfSortOrder.allCases) { order in
                                            Button {
                                                withAnimation(.easeInOut(duration: 0.2)) {
                                                    sortOrder = order
                                                }
                                            } label: {
                                                if sortOrder == order {
                                                    Label(order.displayName, systemImage: "checkmark")
                                                } else {
                                                    Label(order.displayName, systemImage: order.symbolName)
                                                }
                                            }
                                        }
                                    }
                                    Section("视图与管理") {
                                        Button {
                                            withAnimation(.easeInOut(duration: 0.2)) {
                                                isGridMode.toggle()
                                            }
                                        } label: {
                                            Label(isGridMode ? "切换列表视图" : "切换封面网格", systemImage: isGridMode ? "list.bullet" : "square.grid.3x3")
                                        }
                                        Button {
                                            enterSelectionMode()
                                        } label: {
                                            Label("批量管理书架", systemImage: "checkmark.circle")
                                        }
                                        .disabled(bookshelfStore.entries.isEmpty)

                                        Button {
                                            newGroupNameInput = ""
                                            showNewGroupAlert = true
                                        } label: {
                                            Label("新建自定义分组", systemImage: "folder.badge.plus")
                                        }
                                    }
                                } label: {
                                    if isSyncing {
                                        ProgressView()
                                            .controlSize(.small)
                                    } else {
                                        Image(systemName: "ellipsis.circle")
                                    }
                                }

                                if !bookshelfStore.entries.isEmpty {
                                    Button("管理") {
                                        enterSelectionMode()
                                    }
                                    .font(.subheadline.weight(.medium))
                                }
                            }
                        }
                    }
                }
                .safeAreaInset(edge: .bottom) {
                    if isSelectionMode {
                        batchActionDock
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    } else if ttsService.isActive, let playingBook = ttsService.activeBook {
                        miniTTSDock(book: playingBook)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .overlay(alignment: .top) {
                    if let toast = batchStatusToast {
                        Text(toast)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 9)
                            .background(.black.opacity(0.82), in: Capsule())
                            .shadow(color: .black.opacity(0.18), radius: 8, y: 4)
                            .padding(.top, 10)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                }
                .navigationDestination(item: $readerLaunch) { route in
                    ReaderView(
                        book: route.book,
                        bookshelfStore: bookshelfStore,
                        settingsStore: settingsStore,
                        configStore: configStore
                    )
                    .toolbar(.hidden, for: .navigationBar)
                    .toolbar(.hidden, for: .tabBar)
                    .navigationTransition(.zoom(sourceID: route.sourceID, in: bookTransitionNamespace))
                }
                .sheet(isPresented: $showBatchGroupSheet) {
                    batchGroupPickerSheet
                }
                .confirmationDialog(
                    "确认移出选中的 \(selectedBookIds.count) 本书？",
                    isPresented: $showBatchDeleteConfirm,
                    titleVisibility: .visible
                ) {
                    let hasFanqieSelected = configStore.account.isFanqieLoggedIn && selectedEntries.contains(where: { $0.book.source == "番茄" || $0.isFromFanqie })
                    if hasFanqieSelected {
                        Button("移出本地并同步删除番茄书架", role: .destructive) {
                            performBatchDelete(syncToFanqie: true)
                        }
                    }
                    Button("仅移出本地书架", role: .destructive) {
                        performBatchDelete(syncToFanqie: false)
                    }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text("移出后可随时在书城重新加入，或通过云端同步找回。")
                }
                .alert("新建书架分组", isPresented: $showNewGroupAlert) {
                    TextField("例如：追更、完结精品", text: $newGroupNameInput)
                    Button("创建") {
                        let name = newGroupNameInput.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !name.isEmpty {
                            bookshelfStore.createCustomGroup(name)
                            selectedGroup = name
                            showToast("已创建分组「\(name)」")
                        }
                    }
                    Button("取消", role: .cancel) {}
                }
                .task {
                    guard !didInitialAutoSync else { return }
                    didInitialAutoSync = true
                    let acc = configStore.account
                    guard acc.isFanqieLoggedIn || acc.isDahuilangLoggedIn else { return }
                    if let lastDate = bookshelfStore.lastSyncDate,
                       Date().timeIntervalSince(lastDate) < 300 {
                        return
                    }
                    await triggerSyncDetached()
                }
        }
    }

    /// 让 ScrollView 成为 NavigationStack 的直接滚动容器，避免 UIRefreshControl 与 Large Title 冲突产生大块空白。
    @ViewBuilder
    private var shelfScrollRoot: some View {
        let items = displayedItems
        ScrollView {
            VStack(spacing: 14) {
                if showShelfSearch && !isSelectionMode {
                    shelfSearchBar
                }

                if !isSelectionMode {
                    fanqieSyncCard
                }

                if !isSelectionMode,
                   selectedGroup == "全部",
                   shelfSearchText.isEmpty,
                   let heroEntry = bookshelfStore.mostRecentlyReadEntry() {
                    continueReadingHeroCard(heroEntry)
                }

                groupTabsStrip

                if items.isEmpty {
                    emptyShelfPlaceholder
                        .padding(.top, 56)
                } else if isGridMode {
                    LazyVGrid(columns: gridColumns, spacing: 18) {
                        ForEach(items) { entry in
                            gridCell(entry)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, isSelectionMode ? 90 : 24)
                } else {
                    LazyVStack(spacing: 10) {
                        ForEach(items) { entry in
                            listCardRow(entry)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, isSelectionMode ? 90 : 24)
                }
            }
            .padding(.top, 6)
        }
        .refreshable {
            if !isSelectionMode {
                await triggerSyncDetached()
            }
        }
    }

    private var shelfSearchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("筛选书架中的书名、作者或分组", text: $shelfSearchText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if !shelfSearchText.isEmpty {
                Button {
                    shelfSearchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(GlassReadPalette.cardSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(GlassReadPalette.hairlineBorder, lineWidth: 0.75)
        )
        .padding(.horizontal, 16)
    }

    private var fanqieSyncCard: some View {
        let acc = configStore.account
        let hasAnyCloud = acc.isFanqieLoggedIn || acc.isDahuilangLoggedIn
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(hasAnyCloud ? GlassReadPalette.emerald.opacity(0.14) : GlassReadPalette.accentSoft)
                        .frame(width: 34, height: 34)
                    Image(systemName: hasAnyCloud ? "icloud.fill" : "person.crop.circle.badge.plus")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(hasAnyCloud ? GlassReadPalette.emerald : GlassReadPalette.accent)
                }

                VStack(alignment: .leading, spacing: 2) {
                    if hasAnyCloud {
                        let channels: [String] = [
                            acc.isFanqieLoggedIn ? "番茄(\(acc.fanqieUserName.isEmpty ? "已连" : acc.fanqieUserName))" : nil,
                            acc.isDahuilangLoggedIn ? "大灰狼" : nil
                        ].compactMap { $0 }
                        Text(channels.joined(separator: " · "))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(bookshelfStore.lastSyncMessage.isEmpty ? "下拉书架或点右侧按钮拉取最新书架与进度" : bookshelfStore.lastSyncMessage)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    } else {
                        Text("绑定番茄或大灰狼账号")
                            .font(.caption.weight(.semibold))
                        Text("开启多端书架同步、官方阅读进度互通与分组备份")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 6)

                Button {
                    GlassHaptics.light()
                    if hasAnyCloud {
                        Task { await triggerSyncDetached() }
                    } else {
                        onTapAccount()
                    }
                } label: {
                    HStack(spacing: 4) {
                        if isSyncing {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(.white)
                        } else {
                            Image(systemName: hasAnyCloud ? "arrow.triangle.2.circlepath" : "link")
                                .font(.caption2.weight(.bold))
                        }
                        Text(hasAnyCloud ? (isSyncing ? "同步中" : "同步") : "去绑定")
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(GlassReadPalette.heroGradient, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(isSyncing)
            }

            if let warn = syncWarningBanner, !warn.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                    Text(warn)
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .lineLimit(2)
                    Spacer()
                    Button("重登") {
                        onTapAccount()
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(GlassReadPalette.accent)
                }
                .padding(.top, 2)
            }
        }
        .glassCard(cornerRadius: 16, padding: 12)
        .padding(.horizontal, 16)
    }

    private func continueReadingHeroCard(_ entry: BookshelfEntry) -> some View {
        let transitionID = "hero::\(entry.book.id)"
        return Button {
            GlassHaptics.light()
            readerLaunch = ReaderLaunchRoute(book: entry.book, sourceID: transitionID)
        } label: {
            HStack(spacing: 14) {
                BookCoverView(
                    urlString: entry.book.coverUrl,
                    title: entry.book.cleanDisplayName,
                    width: 68,
                    height: 92,
                    progress: entry.progressFraction > 0 ? entry.progressFraction : nil,
                    cornerRadius: 9
                )
                .matchedTransitionSource(id: transitionID, in: bookTransitionNamespace)

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Text("最近在读")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(GlassReadPalette.accent)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(GlassReadPalette.accentSoft, in: Capsule())
                        if entry.isFromFanqie {
                            Text("番茄云端")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if bookshelfStore.todayReadingSeconds >= 60 {
                            Label("今日 \(bookshelfStore.formattedTodayReadingTime)", systemImage: "flame.fill")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.orange)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.orange.opacity(0.12), in: Capsule())
                        }
                    }

                    Text(entry.book.cleanDisplayName)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Text(entry.chapterTitle.isEmpty ? progressLabel(for: entry) : entry.chapterTitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    HStack(spacing: 8) {
                        if entry.totalChapters > 0 {
                            ProgressView(value: entry.progressFraction)
                                .tint(GlassReadPalette.accent)
                            Text("\(Int(round(entry.progressFraction * 100)))%")
                                .font(.caption2.monospacedDigit().weight(.semibold))
                                .foregroundStyle(GlassReadPalette.accent)
                        } else {
                            Text(progressLabel(for: entry))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Spacer()
                        }
                    }
                }

                Image(systemName: "play.circle.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(GlassReadPalette.accent)
            }
            .glassCard(cornerRadius: 18, padding: 14)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
    }

    private var groupTabsStrip: some View {
        let counts = bookshelfStore.groupCounts()
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(bookshelfStore.availableGroupNames, id: \.self) { group in
                    let selected = selectedGroup == group
                    let count = counts[group] ?? 0
                    Button {
                        GlassHaptics.selection()
                        withAnimation(.easeInOut(duration: 0.18)) {
                            selectedGroup = group
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(group)
                            Text("\(count)")
                                .font(.system(size: 10, weight: .semibold, design: .rounded))
                                .opacity(selected ? 0.9 : 0.6)
                        }
                        .font(.caption.weight(selected ? .semibold : .medium))
                        .foregroundStyle(selected ? .white : .primary)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 7)
                        .background(
                            selected
                                ? AnyShapeStyle(GlassReadPalette.heroGradient)
                                : AnyShapeStyle(GlassReadPalette.cardSurface),
                            in: Capsule()
                        )
                        .overlay(
                            Capsule()
                                .strokeBorder(selected ? Color.clear : GlassReadPalette.hairlineBorder, lineWidth: 0.75)
                        )
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        if group != "全部" {
                            Button(role: .destructive) {
                                bookshelfStore.deleteCustomGroup(group)
                                if selectedGroup == group { selectedGroup = "全部" }
                                showToast("已删除分组「\(group)」")
                            } label: {
                                Label("删除此分组", systemImage: "trash")
                            }
                        }
                    }
                }

                Button {
                    newGroupNameInput = ""
                    showNewGroupAlert = true
                } label: {
                    Image(systemName: "plus")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 7)
                        .background(GlassReadPalette.subtleFill, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("新建分组")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 2)
        }
    }

    private var emptyShelfPlaceholder: some View {
        GlassEmptyStateView(
            symbol: shelfSearchText.isEmpty ? "books.vertical" : "magnifyingglass",
            title: shelfSearchText.isEmpty ? "书架空空如也" : "未找到匹配的书籍",
            subtitle: shelfSearchText.isEmpty
                ? "去「书城」挑一本好书，或绑定账号下拉同步你的云端书架与阅读进度"
                : "尝试更换关键词，或切换到「全部」分组查看",
            actionTitle: shelfSearchText.isEmpty && !(configStore.account.isFanqieLoggedIn || configStore.account.isDahuilangLoggedIn) ? "绑定云端账号" : nil,
            onAction: shelfSearchText.isEmpty ? onTapAccount : nil
        )
    }

    private func gridCell(_ entry: BookshelfEntry) -> some View {
        let isSelected = selectedBookIds.contains(entry.id)
        let transitionID = "grid::\(entry.book.id)"
        return Button {
            if isSelectionMode {
                toggleSelection(entry.id)
            } else {
                GlassHaptics.light()
                readerLaunch = ReaderLaunchRoute(book: entry.book, sourceID: transitionID)
            }
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                ZStack(alignment: .topTrailing) {
                    ZStack(alignment: .bottomLeading) {
                        BookCoverView(
                            urlString: entry.book.coverUrl,
                            title: entry.book.cleanDisplayName,
                            width: nil,
                            height: nil,
                            progress: entry.progressFraction > 0 ? entry.progressFraction : nil,
                            cornerRadius: 10
                        )
                        .matchedTransitionSource(id: transitionID, in: bookTransitionNamespace)
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(isSelected ? GlassReadPalette.accent : Color.clear, lineWidth: 2.5)
                        )
                        .scaleEffect(isSelected ? 0.96 : 1.0)
                        .animation(.spring(response: 0.22, dampingFraction: 0.8), value: isSelected)

                        HStack(spacing: 4) {
                            if entry.isPinned {
                                Image(systemName: "pin.fill")
                                    .font(.system(size: 8.5, weight: .bold))
                                    .foregroundStyle(.white)
                                    .padding(4)
                                    .background(GlassReadPalette.accent.opacity(0.92), in: Circle())
                            }
                            if entry.isFromFanqie {
                                Text("番茄")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 2)
                                    .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 4))
                            }
                        }
                        .padding(6)
                    }

                    if isSelectionMode {
                        selectionBadge(isSelected: isSelected)
                            .padding(6)
                    } else if entry.unreadUpdateCount > 0 {
                        Text("+\(min(99, entry.unreadUpdateCount))新")
                            .font(.system(size: 9, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Color.red, in: Capsule())
                            .padding(5)
                    }
                }

                Text(entry.book.cleanDisplayName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .frame(height: 32, alignment: .topLeading)

                Text(progressLabel(for: entry))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            if !isSelectionMode {
                shelfContextMenu(for: entry)
            }
        }
    }

    private func listCardRow(_ entry: BookshelfEntry) -> some View {
        let isSelected = selectedBookIds.contains(entry.id)
        let transitionID = "list::\(entry.book.id)"
        return Button {
            if isSelectionMode {
                toggleSelection(entry.id)
            } else {
                GlassHaptics.light()
                readerLaunch = ReaderLaunchRoute(book: entry.book, sourceID: transitionID)
            }
        } label: {
            HStack(spacing: 12) {
                if isSelectionMode {
                    selectionBadge(isSelected: isSelected)
                }
                BookCoverView(
                    urlString: entry.book.coverUrl,
                    title: entry.book.cleanDisplayName,
                    width: 56,
                    height: 76,
                    progress: entry.progressFraction > 0 ? entry.progressFraction : nil,
                    cornerRadius: 8
                )
                .matchedTransitionSource(id: transitionID, in: bookTransitionNamespace)
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 5) {
                        if entry.isPinned {
                            Image(systemName: "pin.fill")
                                .font(.caption2)
                                .foregroundStyle(GlassReadPalette.accent)
                        }
                        Text(entry.book.cleanDisplayName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                    }
                    HStack(spacing: 6) {
                        Text(entry.book.author.isEmpty ? "佚名" : entry.book.author)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        if entry.groupName != "全部" {
                            Text(entry.groupName)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(GlassReadPalette.subtleFill, in: Capsule())
                        }
                    }
                    Text(entry.chapterTitle.isEmpty ? progressLabel(for: entry) : "读至：\(entry.chapterTitle)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 4) {
                    if entry.unreadUpdateCount > 0 {
                        Text("+\(min(99, entry.unreadUpdateCount))章更新")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.red, in: Capsule())
                    }
                    if entry.isFromFanqie {
                        Text("番茄")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(GlassReadPalette.accent)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(GlassReadPalette.accentSoft, in: Capsule())
                    }
                }
            }
            .glassCard(cornerRadius: 14, padding: 11)
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(isSelected ? GlassReadPalette.accent : Color.clear, lineWidth: 1.8)
            )
        }
        .buttonStyle(.plain)
        .contextMenu {
            if !isSelectionMode {
                shelfContextMenu(for: entry)
            }
        }
    }

    private func selectionBadge(isSelected: Bool) -> some View {
        ZStack {
            Circle()
                .fill(isSelected ? GlassReadPalette.accent : Color.black.opacity(0.35))
                .frame(width: 24, height: 24)
            Circle()
                .strokeBorder(.white, lineWidth: 1.6)
                .frame(width: 24, height: 24)
            if isSelected {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white)
            }
        }
    }

    private func miniTTSDock(book: BookItem) -> some View {
        let transitionID = "tts::\(book.id)"
        return HStack(spacing: 10) {
            Button {
                GlassHaptics.light()
                readerLaunch = ReaderLaunchRoute(book: book, sourceID: transitionID)
            } label: {
                HStack(spacing: 10) {
                    BookCoverView(
                        urlString: book.coverUrl,
                        title: book.cleanDisplayName,
                        width: 30,
                        height: 40,
                        cornerRadius: 6
                    )
                    .matchedTransitionSource(id: transitionID, in: bookTransitionNamespace)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Image(systemName: "waveform")
                                .font(.caption2)
                                .foregroundStyle(GlassReadPalette.accent)
                            Text(book.cleanDisplayName)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                        }
                        Text(ttsService.currentSnippet.isEmpty ? ttsService.activeChapterTitle : ttsService.currentSnippet)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                GlassHaptics.light()
                ttsService.togglePlayPause()
            } label: {
                Image(systemName: ttsService.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .font(.title2)
                    .foregroundStyle(GlassReadPalette.accent)
            }
            .buttonStyle(.plain)

            Button {
                GlassHaptics.light()
                ttsService.stop()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: .capsule)
        .padding(.horizontal, 14)
        .padding(.bottom, 6)
    }

    private var batchActionDock: some View {
        let hasSelection = !selectedBookIds.isEmpty
        let allSelectedPinned = hasSelection && selectedEntries.allSatisfy(\.isPinned)
        return VStack(spacing: 8) {
            if isBatchCaching {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在批量缓存所选书籍目录与后续章节...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 16)
            }
            HStack(spacing: 0) {
                batchDockButton(
                    title: "分组",
                    icon: "folder",
                    enabled: hasSelection
                ) {
                    showBatchGroupSheet = true
                }

                batchDockButton(
                    title: allSelectedPinned ? "取消置顶" : "置顶",
                    icon: allSelectedPinned ? "pin.slash" : "pin",
                    enabled: hasSelection
                ) {
                    GlassHaptics.light()
                    bookshelfStore.setPinned(!allSelectedPinned, for: selectedBookIds)
                    showToast(allSelectedPinned ? "已取消置顶 \(selectedBookIds.count) 本" : "已置顶 \(selectedBookIds.count) 本")
                    exitSelectionMode()
                }

                batchDockButton(
                    title: "缓存",
                    icon: "arrow.down.circle",
                    enabled: hasSelection && !isBatchCaching
                ) {
                    Task { await performBatchOfflineCache() }
                }

                batchDockButton(
                    title: "清缓存",
                    icon: "internaldrive",
                    enabled: hasSelection && !isBatchCaching
                ) {
                    Task { await performBatchClearCache() }
                }

                batchDockButton(
                    title: "移出(\(selectedBookIds.count))",
                    icon: "trash",
                    tint: .red,
                    enabled: hasSelection
                ) {
                    showBatchDeleteConfirm = true
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 10)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(GlassReadPalette.hairlineBorder, lineWidth: 0.8)
            )
            .shadow(color: .black.opacity(0.12), radius: 14, y: 6)
            .padding(.horizontal, 14)
            .padding(.bottom, 6)
        }
    }

    private func batchDockButton(
        title: String,
        icon: String,
        tint: Color = .primary,
        enabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 17, weight: .medium))
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(enabled ? tint : .secondary.opacity(0.45))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }

    private var batchGroupPickerSheet: some View {
        NavigationStack {
            List {
                Section("选择目标分组（共 \(selectedBookIds.count) 本书）") {
                    ForEach(bookshelfStore.availableGroupNames, id: \.self) { group in
                        Button {
                            bookshelfStore.moveBooks(ids: selectedBookIds, toGroup: group)
                            showBatchGroupSheet = false
                            showToast("已将 \(selectedBookIds.count) 本书移入「\(group)」")
                            exitSelectionMode()
                        } label: {
                            HStack {
                                Label(group, systemImage: group == "全部" ? "tray.full" : "folder.fill")
                                    .foregroundStyle(.primary)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                }
                Section("或新建分组并移入") {
                    HStack {
                        TextField("输入新分组名称", text: $newGroupNameInput)
                        Button("创建并移入") {
                            let name = newGroupNameInput.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !name.isEmpty else { return }
                            bookshelfStore.createCustomGroup(name)
                            bookshelfStore.moveBooks(ids: selectedBookIds, toGroup: name)
                            newGroupNameInput = ""
                            showBatchGroupSheet = false
                            showToast("已移入新分组「\(name)」")
                            exitSelectionMode()
                        }
                        .disabled(newGroupNameInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            .navigationTitle("批量移动分组")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { showBatchGroupSheet = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    @ViewBuilder
    private func shelfContextMenu(for entry: BookshelfEntry) -> some View {
        Button {
            enterSelectionMode(initialId: entry.id)
        } label: {
            Label("批量管理 / 多选", systemImage: "checkmark.circle")
        }
        Button {
            bookshelfStore.togglePin(entry.book)
        } label: {
            Label(entry.isPinned ? "取消置顶" : "置顶书籍", systemImage: entry.isPinned ? "pin.slash" : "pin")
        }
        Button {
            selectedBookIds = [entry.id]
            showBatchGroupSheet = true
        } label: {
            Label("移动到分组...", systemImage: "folder")
        }
        if entry.isFromFanqie || entry.book.source == "番茄" {
            Button {
                let urls = FanqieSyncService.fanqieDeepLinkURLs(
                    bookId: entry.book.bookId,
                    itemId: entry.chapterItemId.isEmpty ? nil : entry.chapterItemId
                )
                if let appUrl = urls.first(where: { $0.scheme == "dragon1967" && UIApplication.shared.canOpenURL($0) }) {
                    openURL(appUrl)
                } else if let webUrl = urls.first(where: { $0.scheme == "https" }) {
                    openURL(webUrl)
                }
            } label: {
                Label("转回番茄打开", systemImage: "arrow.up.forward.app")
            }
        }
        Button {
            Task {
                await OfflineChapterCache.shared.clearBook(source: entry.book.source, bookId: entry.book.bookId)
                showToast("已清理《\(entry.book.cleanDisplayName)》缓存")
            }
        } label: {
            Label("清理本书离线缓存", systemImage: "internaldrive")
        }
        Button(role: .destructive) {
            bookshelfStore.removeBook(entry.book)
            let acc = configStore.account
            if acc.experimentalFanqieWriteBack,
               acc.isFanqieLoggedIn,
               (entry.book.source == "番茄" || entry.isFromFanqie) {
                let bookId = entry.book.bookId
                let sid = acc.fanqieSessionId
                let fullCookie = acc.effectiveFanqieCookie
                Task {
                    _ = await FanqieSyncService.shared.removeFromBookshelf(
                        bookId: bookId,
                        sessionId: sid,
                        fullCookie: fullCookie
                    )
                }
            }
        } label: {
            Label("移出书架", systemImage: "trash")
        }
    }

    private func progressLabel(for entry: BookshelfEntry) -> String {
        let hasReadProgress = entry.chapterIndex > 0
            || !entry.chapterItemId.isEmpty
            || entry.charOffset > 0
            || !entry.chapterTitle.isEmpty
        guard hasReadProgress else {
            return "未开始阅读"
        }
        if entry.totalChapters > 0 {
            let currentChap = entry.chapterIndex + 1
            if currentChap >= entry.totalChapters {
                return "已读至最新章 · \(entry.totalChapters)章"
            }
            let unread = max(0, entry.totalChapters - currentChap)
            return "第\(currentChap)/\(entry.totalChapters)章 · 剩\(unread)章"
        }
        if !entry.chapterTitle.isEmpty {
            return "读至 \(entry.chapterTitle)"
        }
        if entry.chapterIndex > 0 {
            return "读至 第\(entry.chapterIndex + 1)章"
        }
        return "已同步云端进度"
    }

    // MARK: - Selection Helpers

    private func enterSelectionMode(initialId: String? = nil) {
        GlassHaptics.light()
        withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
            isSelectionMode = true
            if let initialId {
                selectedBookIds = [initialId]
            } else {
                selectedBookIds = []
            }
        }
    }

    private func exitSelectionMode() {
        withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
            isSelectionMode = false
            selectedBookIds = []
        }
    }

    private func toggleSelection(_ id: String) {
        GlassHaptics.selection()
        if selectedBookIds.contains(id) {
            selectedBookIds.remove(id)
        } else {
            selectedBookIds.insert(id)
        }
    }

    private func performBatchDelete(syncToFanqie: Bool) {
        let targets = selectedEntries
        let idsToDelete = selectedBookIds
        bookshelfStore.removeBooks(ids: idsToDelete)
        exitSelectionMode()
        showToast("已从书架移出 \(targets.count) 本书")

        if syncToFanqie {
            let acc = configStore.account
            let fanqieIds = targets
                .filter { $0.book.source == "番茄" || $0.isFromFanqie }
                .map { $0.book.bookId }
            guard acc.isFanqieLoggedIn, !fanqieIds.isEmpty else { return }
            let sid = acc.fanqieSessionId
            let cookie = acc.effectiveFanqieCookie
            Task {
                let res = await FanqieSyncService.shared.removeBooksFromBookshelf(
                    bookIds: fanqieIds,
                    sessionId: sid,
                    fullCookie: cookie
                )
                await MainActor.run {
                    showToast(res.statusSummary)
                }
            }
        }
    }

    private func performBatchClearCache() async {
        let targets = selectedEntries
        for entry in targets {
            await OfflineChapterCache.shared.clearBook(source: entry.book.source, bookId: entry.book.bookId)
        }
        showToast("已清理 \(targets.count) 本书的离线缓存")
        exitSelectionMode()
    }

    private func performBatchOfflineCache() async {
        let targets = selectedEntries
        guard !targets.isEmpty else { return }
        if OfflineDownloadManager.shared.policy.wifiOnlyBatchDownload && !NetworkPathGuard.shared.isOnWiFiOrUnmetered {
            showToast("已开启「仅 Wi-Fi 批量下载」，请连接 Wi-Fi 后重试")
            return
        }
        isBatchCaching = true
        defer { isBatchCaching = false }
        let acc = configStore.account
        var startedCount = 0
        for entry in targets {
            do {
                var chapters = await OfflineChapterCache.shared.loadCatalog(
                    source: entry.book.source,
                    bookId: entry.book.bookId,
                    maxAgeMinutes: 30
                ) ?? []
                if chapters.isEmpty {
                    let (fetched, _) = try await DahuilangClient.shared.fetchCatalog(
                        bookId: entry.book.bookId,
                        source: entry.book.source,
                        tab: entry.book.tab,
                        host: acc.effectiveHost,
                        token: acc.qtToken,
                        deviceId: acc.deviceId
                    )
                    chapters = fetched
                    await OfflineChapterCache.shared.saveCatalog(chapters, source: entry.book.source, bookId: entry.book.bookId, tier: .permanent)
                }
                let startIdx = max(0, min(entry.chapterIndex, max(0, chapters.count - 1)))
                let started = OfflineDownloadManager.shared.startDownload(
                    book: entry.book,
                    chapters: chapters,
                    fromIndex: startIdx,
                    maxCount: 50,
                    account: acc,
                    showParagraphComments: settingsStore.settings.showParagraphComments,
                    showChapterReview: settingsStore.settings.showChapterReview
                )
                if started { startedCount += 1 }
            } catch {
                ReadLog.warn(.network, "批量缓存跳过《\(entry.book.cleanDisplayName)》", detail: error.localizedDescription)
            }
        }
        GlassHaptics.success()
        showToast("已提交 \(startedCount) 本书至 3 路并发离线下载（每本后续 50 章）")
        exitSelectionMode()
    }

    private func pushAllLocalProgressToCloud() async {
        let acc = configStore.account
        guard acc.isFanqieLoggedIn || acc.isDahuilangLoggedIn else {
            showToast("请先绑定番茄或大灰狼账号")
            return
        }
        isSyncing = true
        defer { isSyncing = false }
        let candidates = bookshelfStore.entries.filter { $0.chapterIndex > 0 || !$0.chapterItemId.isEmpty }
        guard !candidates.isEmpty else {
            showToast("本地暂无可上传的阅读进度")
            return
        }
        var okCount = 0
        for entry in candidates.prefix(30) {
            var syncedOne = false
            if acc.isDahuilangLoggedIn {
                let res = await DahuilangClient.shared.syncBookToDahuilangShelf(
                    book: entry.book,
                    chapterIndex: entry.chapterIndex,
                    chapterItemId: entry.chapterItemId,
                    chapterTitle: entry.chapterTitle,
                    charOffset: entry.charOffset,
                    totalChapters: entry.totalChapters,
                    host: acc.effectiveHost,
                    token: acc.qtToken,
                    deviceId: acc.deviceId
                )
                if res.succeeded { syncedOne = true }
            }
            if acc.isFanqieLoggedIn, (entry.book.source == "番茄" || entry.isFromFanqie), !entry.chapterItemId.isEmpty {
                let res = await FanqieSyncService.shared.attemptWriteBackProgress(
                    bookId: entry.book.bookId,
                    itemId: entry.chapterItemId,
                    chapterIndex: entry.chapterIndex,
                    sessionId: acc.fanqieSessionId,
                    fullCookie: acc.effectiveFanqieCookie
                )
                if res.succeeded { syncedOne = true }
            }
            if syncedOne { okCount += 1 }
        }
        bookshelfStore.lastSyncMessage = "已上传 \(okCount)/\(min(candidates.count, 30)) 本阅读进度至云端"
        showToast(bookshelfStore.lastSyncMessage)
    }

    private func showToast(_ message: String) {
        withAnimation(.easeInOut(duration: 0.2)) {
            batchStatusToast = message
        }
        Task {
            try? await Task.sleep(for: .seconds(2.2))
            withAnimation(.easeInOut(duration: 0.2)) {
                if batchStatusToast == message {
                    batchStatusToast = nil
                }
            }
        }
    }

    // MARK: - Cloud Sync Engine

    /// 独立于 SwiftUI .refreshable 生命周期的防取消同步调度器：
    /// 下拉回弹或父视图更新时绝不会中断网络请求，也不会再误报「已取消」。
    private func triggerSyncDetached(forceAdoptRemote: Bool = false) async {
        if let existing = activeSyncTask {
            await existing.value
            return
        }
        let task = Task { @MainActor in
            await syncFromFanqie(forceAdoptRemote: forceAdoptRemote)
            activeSyncTask = nil
        }
        activeSyncTask = task
        await task.value
    }

    private func isCancellationError(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let urlErr = error as? URLError, urlErr.code == .cancelled { return true }
        let nsErr = error as NSError
        return nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled
    }

    private func syncFromFanqie(forceAdoptRemote: Bool = false) async {
        let acc = configStore.account
        syncWarningBanner = nil
        guard acc.isFanqieLoggedIn || acc.isDahuilangLoggedIn else {
            let icloudUpdated = bookshelfStore.mergeFromICloudSnapshot()
            if icloudUpdated > 0 {
                bookshelfStore.lastSyncMessage = "已通过 iCloud 同步 \(icloudUpdated) 本阅读进度"
            } else {
                bookshelfStore.lastSyncMessage = "未绑定云端账号，点击右侧去绑定"
            }
            return
        }
        isSyncing = true
        defer { isSyncing = false }
        ReadLog.info(.sync, "开始书架全量同步(force=\(forceAdoptRemote))", detail: "host=\(acc.effectiveHost)")

        var summaryParts: [String] = []
        var totalProgressUpdated = 0
        var lastError: String?

        if acc.isFanqieLoggedIn {
            // 第一优先级：番茄官方全量书架协议（274+ 本完整书架、真实 last_operate_time 排序、置顶、分组、官方阅读进度与 multidetail 详情）
            async let officialResultTask = FanqieSyncService.shared.fetchOfficialBookshelfWithDiagnostics(
                sessionId: acc.fanqieSessionId,
                fullCookie: acc.effectiveFanqieCookie
            )
            async let groupsTask = FanqieSyncService.shared.fetchGroups(
                sessionId: acc.fanqieSessionId,
                host: acc.effectiveHost
            )

            let officialResult = await officialResultTask
            let dhlGroups = (try? await groupsTask) ?? []
            let officialProgressMap = officialResult.progressMap
            let officialMetaMap = officialResult.shelfMetaMap

            if officialResult.isAuthExpired {
                syncWarningBanner = officialResult.diagnosticHint
            } else if officialProgressMap.isEmpty && !officialResult.diagnosticHint.isEmpty {
                ReadLog.warn(.sync, "番茄官方进度未命中", detail: officialResult.diagnosticHint)
            }

            // 按有序列表组装书架记录（严禁使用 Dictionary.values 破坏排序！）
            var orderedRecords: [SyncedBookRecord] = []
            var indexByNormKey: [String: Int] = [:]

            for rec in officialResult.books {
                let normKey = FanqieSyncService.resolveFanqieNumericId(rec.book.bookId)
                let key = normKey.isEmpty ? rec.book.bookId : normKey
                guard indexByNormKey[key] == nil else { continue }
                indexByNormKey[key] = orderedRecords.count
                orderedRecords.append(rec)
            }

            // 仅当官方未返回完整书目或存在缺失时，才调用大灰狼 /bookshelf 兜底补缺（节省大量无效分页请求）
            let officialIncomplete = officialResult.orderedShelfBookIds.isEmpty
                || orderedRecords.count < officialResult.orderedShelfBookIds.count
            var fallbackShelfRecords: [SyncedBookRecord] = []
            if officialIncomplete {
                do {
                    fallbackShelfRecords = try await FanqieSyncService.shared.fetchAllBookshelfPages(
                        sessionId: acc.fanqieSessionId,
                        host: acc.effectiveHost
                    )
                } catch {
                    if !isCancellationError(error) && orderedRecords.isEmpty {
                        lastError = "番茄书架拉取失败：\(error.localizedDescription)"
                        ReadLog.error(.sync, "番茄书架同步失败", detail: error.localizedDescription)
                    }
                }
            }

            // 若有官方完整书架 ID 清单，则只补全清单内缺失的书并按官方 last_operate_time 排序；否则直接按大灰狼书架顺序接入
            let officialIdSet = Set(officialResult.orderedShelfBookIds)
            if !fallbackShelfRecords.isEmpty {
                var fallbackByNormKey: [String: SyncedBookRecord] = [:]
                for rec in fallbackShelfRecords {
                    let normKey = FanqieSyncService.resolveFanqieNumericId(rec.book.bookId)
                    let key = normKey.isEmpty ? rec.book.bookId : normKey
                    if fallbackByNormKey[key] == nil {
                        fallbackByNormKey[key] = rec
                    }
                }

                if !officialIdSet.isEmpty {
                    // 按官方排序顺序补齐 multidetail 遗漏的书目，并回填官方时间/置顶/进度
                    var rebuilt: [SyncedBookRecord] = []
                    var rebuiltIndex: [String: Int] = [:]
                    var existingByKey: [String: SyncedBookRecord] = [:]
                    for rec in orderedRecords {
                        let k = FanqieSyncService.resolveFanqieNumericId(rec.book.bookId)
                        let key = k.isEmpty ? rec.book.bookId : k
                        if existingByKey[key] == nil {
                            existingByKey[key] = rec
                        }
                    }
                    for numericId in officialResult.orderedShelfBookIds {
                        guard rebuiltIndex[numericId] == nil else { continue }
                        if let rec = existingByKey[numericId] {
                            rebuiltIndex[numericId] = rebuilt.count
                            rebuilt.append(rec)
                        } else if let fb = fallbackByNormKey[numericId] {
                            let meta = officialMetaMap[numericId]
                            let officialProg = officialProgressMap[numericId]
                            let mergedProg: CloudReadingProgress?
                            if let officialProg {
                                mergedProg = CloudReadingProgress(
                                    bookId: fb.book.bookId,
                                    source: fb.book.source,
                                    chapterIndex: officialProg.chapterIndex,
                                    chapterItemId: officialProg.chapterItemId,
                                    chapterTitle: officialProg.chapterTitle.isEmpty ? (fb.progress?.chapterTitle ?? "") : officialProg.chapterTitle,
                                    charOffset: officialProg.charOffset,
                                    totalChapters: max(officialProg.totalChapters, fb.progress?.totalChapters ?? 0),
                                    updatedAt: officialProg.updatedAt ?? meta?.effectiveActivityTime ?? fb.progress?.updatedAt,
                                    origin: "fanqie_official"
                                )
                            } else {
                                mergedProg = fb.progress
                            }
                            let enriched = SyncedBookRecord(
                                book: fb.book,
                                progress: mergedProg,
                                addedAt: meta?.addShelfTime,
                                lastOperateAt: [mergedProg?.updatedAt, meta?.effectiveActivityTime].compactMap { $0 }.max(),
                                isPinned: meta?.isPinned,
                                officialGroupName: (meta?.groupName.isEmpty == false) ? meta?.groupName : nil
                            )
                            rebuiltIndex[numericId] = rebuilt.count
                            rebuilt.append(enriched)
                        }
                    }
                    orderedRecords = rebuilt
                    indexByNormKey = rebuiltIndex
                } else {
                    // 官方完全未返回书架时，严格按大灰狼返回顺序接入，不打乱顺序
                    for rec in fallbackShelfRecords {
                        let normKey = FanqieSyncService.resolveFanqieNumericId(rec.book.bookId)
                        let key = normKey.isEmpty ? rec.book.bookId : normKey
                        guard indexByNormKey[key] == nil else { continue }
                        let officialProg = officialProgressMap[key]
                        let finalProg: CloudReadingProgress?
                        if let officialProg {
                            finalProg = CloudReadingProgress(
                                bookId: rec.book.bookId,
                                source: rec.book.source,
                                chapterIndex: officialProg.chapterIndex,
                                chapterItemId: officialProg.chapterItemId,
                                chapterTitle: officialProg.chapterTitle.isEmpty ? (rec.progress?.chapterTitle ?? "") : officialProg.chapterTitle,
                                charOffset: officialProg.charOffset,
                                totalChapters: max(officialProg.totalChapters, rec.progress?.totalChapters ?? 0),
                                updatedAt: officialProg.updatedAt ?? rec.progress?.updatedAt,
                                origin: "fanqie_official"
                            )
                        } else {
                            finalProg = rec.progress
                        }
                        indexByNormKey[key] = orderedRecords.count
                        orderedRecords.append(SyncedBookRecord(book: rec.book, progress: finalProg))
                    }
                }
            }

            // 番茄阅读历史仅用于补充【已在书架中的书】的阅读进度，绝不再将非书架历史书混入书架！
            if officialProgressMap.isEmpty && !orderedRecords.isEmpty {
                let historyRecords = (try? await FanqieSyncService.shared.fetchAllHistoryPages(
                    sessionId: acc.fanqieSessionId,
                    host: acc.effectiveHost
                )) ?? []
                for hist in historyRecords {
                    let normKey = FanqieSyncService.resolveFanqieNumericId(hist.book.bookId)
                    let key = normKey.isEmpty ? hist.book.bookId : normKey
                    if let idx = indexByNormKey[key], let histProg = hist.progress, orderedRecords[idx].progress == nil {
                        let existing = orderedRecords[idx]
                        orderedRecords[idx] = SyncedBookRecord(
                            book: existing.book,
                            progress: histProg,
                            addedAt: existing.addedAt,
                            lastOperateAt: [existing.lastOperateAt, histProg.updatedAt].compactMap { $0 }.max(),
                            isPinned: existing.isPinned,
                            officialGroupName: existing.officialGroupName
                        )
                    }
                }
            }

            let combinedGroups = officialResult.officialGroups + dhlGroups
            if !orderedRecords.isEmpty || !combinedGroups.isEmpty {
                let updated = bookshelfStore.mergeCloudRecords(
                    orderedRecords,
                    groups: combinedGroups,
                    markFromFanqie: true,
                    forceAdoptRemote: forceAdoptRemote
                )
                totalProgressUpdated += updated
                if !officialIdSet.isEmpty {
                    let pruned = bookshelfStore.pruneRemovedFanqieShelfEntries(validNumericBookIds: officialIdSet)
                    if pruned > 0 {
                        ReadLog.info(.sync, "已自动清理 \(pruned) 本旧版混入的非书架番茄历史条目")
                    }
                }
                let matchedProgressCount = orderedRecords.filter { $0.progress?.hasMeaningfulProgress == true }.count
                let progTag = matchedProgressCount > 0 ? "/含进度\(matchedProgressCount)" : ""
                summaryParts.append("番茄 \(orderedRecords.count)本\(progTag)")
            }
        }

        if acc.isDahuilangLoggedIn {
            do {
                let dhlRecords = try await DahuilangClient.shared.fetchDahuilangShelf(
                    host: acc.effectiveHost,
                    token: acc.qtToken,
                    deviceId: acc.deviceId
                )
                let updated = bookshelfStore.mergeCloudRecords(
                    dhlRecords,
                    markFromFanqie: false,
                    forceAdoptRemote: forceAdoptRemote
                )
                totalProgressUpdated += updated
                summaryParts.append("大灰狼 \(dhlRecords.count)本")
            } catch {
                if !isCancellationError(error) {
                    ReadLog.warn(.sync, "大灰狼云端书架拉取未返回数据", detail: error.localizedDescription)
                    if lastError == nil {
                        lastError = "大灰狼云端暂未返回书架"
                    }
                }
            }
        }

        let icloudUpdated = bookshelfStore.mergeFromICloudSnapshot()
        totalProgressUpdated += icloudUpdated
        bookshelfStore.lastSyncDate = Date()

        if !summaryParts.isEmpty {
            let progressHint = totalProgressUpdated > 0
                ? " · 更新 \(totalProgressUpdated) 本进度"
                : (syncWarningBanner != nil ? " · 官方进度待重登" : " · 进度已对齐")
            let msg = "已同步 " + summaryParts.joined(separator: " + ") + progressHint
            bookshelfStore.lastSyncMessage = msg
            ReadLog.info(.sync, "书架刷新完成", detail: msg)
            if forceAdoptRemote {
                showToast("已强制对齐云端进度（更新 \(totalProgressUpdated) 本）")
            }
        } else if let lastError {
            bookshelfStore.lastSyncMessage = lastError
        }
    }
}
