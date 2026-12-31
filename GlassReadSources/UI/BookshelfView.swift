import SwiftUI

public struct BookshelfView: View {
    @ObservedObject public var bookshelfStore: BookshelfStore
    @ObservedObject public var settingsStore: ReaderSettingsStore
    @ObservedObject public var configStore: SourceConfigStore
    public var onTapAccount: () -> Void

    @Environment(\.openURL) private var openURL
    @State private var selectedGroup: String = "全部"
    @State private var isGridMode: Bool = true
    @State private var isSyncing: Bool = false
    @State private var readingBook: BookItem?
    @State private var activeSyncTask: Task<Void, Never>?

    private let gridColumns = [
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14)
    ]

    public var body: some View {
        NavigationStack {
            shelfScrollRoot
                .background(Color(.systemGroupedBackground))
                .navigationTitle("书架")
                .navigationBarTitleDisplayMode(.large)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        HStack(spacing: 14) {
                            Button {
                                Task { await triggerSyncDetached() }
                            } label: {
                                if isSyncing {
                                    ProgressView()
                                } else {
                                    Image(systemName: "arrow.triangle.2.circlepath")
                                }
                            }
                            .disabled(isSyncing)

                            Button {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    isGridMode.toggle()
                                }
                            } label: {
                                Image(systemName: isGridMode ? "list.bullet" : "square.grid.3x3")
                            }
                        }
                    }
                }
                .fullScreenCover(item: $readingBook) { book in
                    ReaderView(
                        book: book,
                        bookshelfStore: bookshelfStore,
                        settingsStore: settingsStore,
                        configStore: configStore
                    )
                }
        }
    }

    /// 让 ScrollView / List 成为 NavigationStack 的直接滚动容器，避免 UIRefreshControl 与 Large Title / 固定头冲突产生大块空白。
    @ViewBuilder
    private var shelfScrollRoot: some View {
        let items = bookshelfStore.sortedEntries(for: selectedGroup)
        if isGridMode || items.isEmpty {
            ScrollView {
                VStack(spacing: 0) {
                    fanqieSyncBanner
                    groupTabs

                    if items.isEmpty {
                        emptyShelfPlaceholder
                            .padding(.top, 90)
                    } else {
                        LazyVGrid(columns: gridColumns, spacing: 18) {
                            ForEach(items) { entry in
                                gridCell(entry)
                            }
                        }
                        .padding(16)
                    }
                }
            }
            .refreshable {
                await triggerSyncDetached()
            }
        } else {
            List {
                Section {
                    EmptyView()
                } header: {
                    VStack(spacing: 0) {
                        fanqieSyncBanner
                        groupTabs
                    }
                    .textCase(nil)
                    .listRowInsets(EdgeInsets())
                }

                Section {
                    ForEach(items) { entry in
                        listRow(entry)
                    }
                }
            }
            .listStyle(.plain)
            .refreshable {
                await triggerSyncDetached()
            }
        }
    }

    private var emptyShelfPlaceholder: some View {
        VStack(spacing: 12) {
            Image(systemName: "books.vertical")
                .font(.system(size: 44))
                .foregroundStyle(.secondary)
            Text("书架空空如也")
                .font(.headline)
            Text("去「书城」挑一本好书，或下拉刷新同步你的云端书架")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 24)
    }

    private var fanqieSyncBanner: some View {
        let acc = configStore.account
        let hasAnyCloud = acc.isFanqieLoggedIn || acc.isDahuilangLoggedIn
        return HStack(spacing: 10) {
            Image(systemName: hasAnyCloud ? "checkmark.icloud.fill" : "person.crop.circle.badge.plus")
                .foregroundStyle(hasAnyCloud ? .green : .orange)
            VStack(alignment: .leading, spacing: 2) {
                if hasAnyCloud {
                    let channels: [String] = [
                        acc.isFanqieLoggedIn ? "番茄(\(acc.fanqieUserName.isEmpty ? "已连" : acc.fanqieUserName))" : nil,
                        acc.isDahuilangLoggedIn ? "大灰狼云端" : nil
                    ].compactMap { $0 }
                    Text("云端同步已就绪：\(channels.joined(separator: " + "))")
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    if !bookshelfStore.lastSyncMessage.isEmpty {
                        Text(bookshelfStore.lastSyncMessage)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else {
                        Text("下拉书架或点右侧按钮拉取最新书架与阅读进度")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                } else {
                    Text("绑定番茄或大灰狼账号，自动同步书架与阅读进度")
                        .font(.caption.weight(.semibold))
                    if !bookshelfStore.lastSyncMessage.isEmpty {
                        Text(bookshelfStore.lastSyncMessage)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Spacer()
            Button(hasAnyCloud ? (isSyncing ? "同步中" : "立即同步") : "去绑定") {
                if hasAnyCloud {
                    Task { await triggerSyncDetached() }
                } else {
                    onTapAccount()
                }
            }
            .font(.caption.weight(.semibold))
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .controlSize(.small)
            .disabled(isSyncing)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(.systemBackground))
    }

    private var groupTabs: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(bookshelfStore.availableGroupNames, id: \.self) { group in
                    let selected = selectedGroup == group
                    Button {
                        selectedGroup = group
                    } label: {
                        Text(group)
                            .font(.caption.weight(selected ? .semibold : .regular))
                            .foregroundStyle(selected ? .white : .primary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(selected ? Color.accentColor : Color(.secondarySystemGroupedBackground), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
        .background(Color(.systemBackground))
    }

    private func gridCell(_ entry: BookshelfEntry) -> some View {
        Button {
            readingBook = entry.book
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                ZStack(alignment: .bottomLeading) {
                    BookCoverView(
                        urlString: entry.book.coverUrl,
                        title: entry.book.cleanDisplayName,
                        width: 102,
                        height: 138
                    )
                    if entry.isFromFanqie {
                        Text("番茄")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Color.orange.opacity(0.9), in: RoundedRectangle(cornerRadius: 4))
                            .padding(5)
                    }
                }
                Text(entry.book.cleanDisplayName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .frame(height: 32, alignment: .topLeading)

                Text(progressLabel(for: entry))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            shelfContextMenu(for: entry)
        }
    }

    private func listRow(_ entry: BookshelfEntry) -> some View {
        Button {
            readingBook = entry.book
        } label: {
            HStack(spacing: 12) {
                BookCoverView(
                    urlString: entry.book.coverUrl,
                    title: entry.book.cleanDisplayName,
                    width: 56,
                    height: 76
                )
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        if entry.isPinned {
                            Image(systemName: "pin.fill")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        }
                        Text(entry.book.cleanDisplayName)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                    }
                    Text(entry.book.author)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(entry.chapterTitle.isEmpty ? progressLabel(for: entry) : "读至：\(entry.chapterTitle)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                if entry.isFromFanqie {
                    Text("番茄")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.12), in: Capsule())
                }
            }
            .padding(.vertical, 4)
        }
        .buttonStyle(.plain)
        .contextMenu {
            shelfContextMenu(for: entry)
        }
    }

    @ViewBuilder
    private func shelfContextMenu(for entry: BookshelfEntry) -> some View {
        Button {
            bookshelfStore.togglePin(entry.book)
        } label: {
            Label(entry.isPinned ? "取消置顶" : "置顶书籍", systemImage: entry.isPinned ? "pin.slash" : "pin")
        }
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
        Button {
            Task {
                await OfflineChapterCache.shared.clearBook(source: entry.book.source, bookId: entry.book.bookId)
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
        if entry.totalChapters > 0 {
            let pct = Int(round(entry.progressFraction * 100))
            return "已读 \(pct)% · 第\(entry.chapterIndex + 1)章"
        }
        if !entry.chapterTitle.isEmpty {
            return "读至 \(entry.chapterTitle)"
        }
        return entry.chapterIndex > 0 ? "第\(entry.chapterIndex + 1)章" : "未开始阅读"
    }

    /// 独立于 SwiftUI .refreshable 生命周期的防取消同步调度器：
    /// 下拉回弹或父视图更新时绝不会中断网络请求，也不会再误报「已取消」。
    private func triggerSyncDetached() async {
        if let existing = activeSyncTask {
            await existing.value
            return
        }
        let task = Task { @MainActor in
            await syncFromFanqie()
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

    private func syncFromFanqie() async {
        let acc = configStore.account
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
        ReadLog.info(.sync, "开始书架下拉刷新/云端同步", detail: "host=\(acc.effectiveHost)")

        var summaryParts: [String] = []
        var totalProgressUpdated = 0
        var lastError: String?

        if acc.isFanqieLoggedIn {
            do {
                async let shelfRecordsTask = FanqieSyncService.shared.fetchBookshelfWithProgress(
                    sessionId: acc.fanqieSessionId,
                    page: 1,
                    host: acc.effectiveHost
                )
                async let groupsTask = FanqieSyncService.shared.fetchGroups(
                    sessionId: acc.fanqieSessionId,
                    host: acc.effectiveHost
                )
                async let historyRecordsTask = FanqieSyncService.shared.fetchHistoryWithProgress(
                    sessionId: acc.fanqieSessionId,
                    page: 1,
                    host: acc.effectiveHost
                )
                async let officialProgressTask = FanqieSyncService.shared.fetchOfficialBookshelfProgress(
                    sessionId: acc.fanqieSessionId,
                    fullCookie: acc.effectiveFanqieCookie
                )
                let shelfRecords = try await shelfRecordsTask
                let fetchedGroups = (try? await groupsTask) ?? []
                let historyRecords = (try? await historyRecordsTask) ?? []
                let officialProgressMap = await officialProgressTask

                // 优先级：番茄官方书架真实进度 > 番茄历史 > 番茄书架
                var mergedMap: [String: SyncedBookRecord] = [:]
                for rec in shelfRecords {
                    mergedMap[rec.book.bookId] = rec
                }
                for hist in historyRecords {
                    if let existing = mergedMap[hist.book.bookId] {
                        let chosenProgress = hist.progress ?? existing.progress
                        mergedMap[hist.book.bookId] = SyncedBookRecord(book: existing.book, progress: chosenProgress)
                    } else {
                        mergedMap[hist.book.bookId] = hist
                    }
                }
                if !officialProgressMap.isEmpty {
                    for (bookIdKey, rec) in mergedMap {
                        let numericId = FanqieSyncService.resolveFanqieNumericId(rec.book.bookId)
                        if let official = officialProgressMap[numericId] {
                            let remapped = CloudReadingProgress(
                                bookId: rec.book.bookId,
                                source: rec.book.source,
                                chapterIndex: official.chapterIndex,
                                chapterItemId: official.chapterItemId,
                                chapterTitle: official.chapterTitle.isEmpty ? (rec.progress?.chapterTitle ?? "") : official.chapterTitle,
                                charOffset: official.charOffset,
                                totalChapters: max(official.totalChapters, rec.progress?.totalChapters ?? 0),
                                updatedAt: official.updatedAt ?? rec.progress?.updatedAt,
                                origin: "fanqie_official"
                            )
                            mergedMap[bookIdKey] = SyncedBookRecord(book: rec.book, progress: remapped)
                        }
                    }
                }
                let updated = bookshelfStore.mergeCloudRecords(
                    Array(mergedMap.values),
                    groups: fetchedGroups,
                    markFromFanqie: true
                )
                totalProgressUpdated += updated
                summaryParts.append("番茄 \(shelfRecords.count) 书架/\(historyRecords.count) 历史")
            } catch {
                if isCancellationError(error) {
                    ReadLog.debug(.sync, "番茄同步请求收到系统取消信号，已静默忽略")
                } else {
                    lastError = "番茄同步失败：\(error.localizedDescription)"
                    ReadLog.error(.sync, "番茄书架同步失败", detail: error.localizedDescription)
                }
            }
        }

        if acc.isDahuilangLoggedIn {
            do {
                let dhlRecords = try await DahuilangClient.shared.fetchDahuilangShelf(
                    host: acc.effectiveHost,
                    token: acc.qtToken,
                    deviceId: acc.deviceId
                )
                let updated = bookshelfStore.mergeCloudRecords(dhlRecords, markFromFanqie: false)
                totalProgressUpdated += updated
                summaryParts.append("大灰狼 \(dhlRecords.count) 本")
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

        if !summaryParts.isEmpty {
            let progressHint = totalProgressUpdated > 0 ? " · 已更新 \(totalProgressUpdated) 本进度" : " · 进度已是最新"
            let msg = "已同步 " + summaryParts.joined(separator: " + ") + progressHint
            bookshelfStore.lastSyncMessage = msg
            ReadLog.info(.sync, "书架刷新完成", detail: msg)
        } else if let lastError {
            bookshelfStore.lastSyncMessage = lastError
        }
    }
}
