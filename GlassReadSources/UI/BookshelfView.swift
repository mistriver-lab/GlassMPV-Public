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

    private let gridColumns = [
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14)
    ]

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                fanqieSyncBanner
                groupTabs
                shelfContent
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("书架")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 14) {
                        Button {
                            Task { await syncFromFanqie() }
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

    private var fanqieSyncBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: configStore.account.isFanqieLoggedIn ? "checkmark.circle.fill" : "person.crop.circle.badge.plus")
                .foregroundStyle(configStore.account.isFanqieLoggedIn ? .green : .orange)
            VStack(alignment: .leading, spacing: 2) {
                if configStore.account.isFanqieLoggedIn {
                    Text("已绑定番茄账号：\(configStore.account.fanqieUserName.isEmpty ? "已登录" : configStore.account.fanqieUserName)")
                        .font(.caption.weight(.semibold))
                    if !bookshelfStore.lastSyncMessage.isEmpty {
                        Text(bookshelfStore.lastSyncMessage)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text("绑定番茄账号，一键同步书架与分组")
                        .font(.caption.weight(.semibold))
                }
            }
            Spacer()
            Button(configStore.account.isFanqieLoggedIn ? "立即同步" : "去绑定") {
                if configStore.account.isFanqieLoggedIn {
                    Task { await syncFromFanqie() }
                } else {
                    onTapAccount()
                }
            }
            .font(.caption.weight(.semibold))
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .controlSize(.small)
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

    private var shelfContent: some View {
        let items = bookshelfStore.sortedEntries(for: selectedGroup)
        return Group {
            if items.isEmpty {
                VStack(spacing: 12) {
                    Spacer()
                    Image(systemName: "books.vertical")
                        .font(.system(size: 44))
                        .foregroundStyle(.secondary)
                    Text("书架空空如也")
                        .font(.headline)
                    Text("去「书城」挑一本好书，或点击上方同步你的番茄书架")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            } else if isGridMode {
                ScrollView {
                    LazyVGrid(columns: gridColumns, spacing: 18) {
                        ForEach(items) { entry in
                            gridCell(entry)
                        }
                    }
                    .padding(16)
                }
                .refreshable {
                    await syncFromFanqie()
                }
            } else {
                List {
                    ForEach(items) { entry in
                        listRow(entry)
                    }
                }
                .listStyle(.plain)
                .refreshable {
                    await syncFromFanqie()
                }
            }
        }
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
        Button(role: .destructive) {
            bookshelfStore.removeBook(entry.book)
        } label: {
            Label("移出书架", systemImage: "trash")
        }
    }

    private func progressLabel(for entry: BookshelfEntry) -> String {
        if entry.totalChapters > 0 {
            let pct = Int(round(entry.progressFraction * 100))
            return "已读 \(pct)% · 第\(entry.chapterIndex + 1)章"
        }
        return entry.chapterIndex > 0 ? "第\(entry.chapterIndex + 1)章" : "未开始阅读"
    }

    private func syncFromFanqie() async {
        let acc = configStore.account
        guard acc.isFanqieLoggedIn else {
            onTapAccount()
            return
        }
        isSyncing = true
        defer { isSyncing = false }

        do {
            async let shelfBooks = FanqieSyncService.shared.fetchBookshelf(
                sessionId: acc.fanqieSessionId,
                page: 1,
                host: acc.effectiveHost
            )
            async let groups = FanqieSyncService.shared.fetchGroups(
                sessionId: acc.fanqieSessionId,
                host: acc.effectiveHost
            )
            async let history = FanqieSyncService.shared.fetchHistory(
                sessionId: acc.fanqieSessionId,
                page: 1,
                host: acc.effectiveHost
            )
            let fetchedBooks = try await shelfBooks
            let fetchedGroups = (try? await groups) ?? []
            let fetchedHistory = (try? await history) ?? []
            var combined = fetchedBooks
            let existingIds = Set(combined.map(\.bookId))
            combined.append(contentsOf: fetchedHistory.filter { !existingIds.contains($0.bookId) })
            bookshelfStore.mergeFanqieSync(books: combined, groups: fetchedGroups)
            bookshelfStore.lastSyncMessage = "已同步 \(fetchedBooks.count) 本书架 + \(fetchedHistory.count) 本历史"
        } catch {
            bookshelfStore.lastSyncMessage = "同步失败：\(error.localizedDescription)"
        }
    }
}
