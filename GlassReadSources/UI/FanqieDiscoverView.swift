import SwiftUI

public enum FanqieHomeChannel: String, CaseIterable, Identifiable {
    case recommend = "推荐"
    case male = "男频"
    case female = "女频"
    case ranking = "排行榜"
    case finished = "完结"

    public var id: String { rawValue }
}

public struct FanqieDiscoverView: View {
    @ObservedObject public var bookshelfStore: BookshelfStore
    @ObservedObject public var settingsStore: ReaderSettingsStore
    @ObservedObject public var configStore: SourceConfigStore
    public var onTapSearch: () -> Void

    @State private var selectedChannel: FanqieHomeChannel = .recommend
    @State private var categories: [DiscoverCategory] = []
    @State private var selectedCategory: DiscoverCategory?
    @State private var filter = FanqieFilterState()
    @State private var books: [BookItem] = []
    @State private var currentPage = 1
    @State private var isLoading = false
    @State private var errorMessage: String?

    private let fanqieOrange = Color(red: 0.98, green: 0.37, blue: 0.22)

    private var activeDiscoverSource: String {
        GlassReadSourceCatalog.normalizedDiscoverSource(configStore.account.preferredSource)
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                fanqieTopHeader
                channelTabBar
                if !(selectedChannel == .recommend && activeDiscoverSource == "番茄" && categories.isEmpty) && !categories.isEmpty {
                    categoryStrip
                }
                if activeDiscoverSource == "番茄" && (selectedChannel == .male || selectedChannel == .female) {
                    filterBar
                }
                feedContent
            }
            .background(Color(.systemGroupedBackground))
            .navigationDestination(for: BookItem.self) { book in
                BookDetailView(
                    book: book,
                    bookshelfStore: bookshelfStore,
                    settingsStore: settingsStore,
                    configStore: configStore
                )
            }
        }
        .task(id: "\(activeDiscoverSource)::\(selectedChannel.rawValue)") {
            await reloadChannel()
        }
    }

    private var fanqieTopHeader: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Button(action: onTapSearch) {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                        Text("搜索\(activeDiscoverSource)好书、作者或书名@来源")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(Color(.systemBackground), in: Capsule())
                }
                .buttonStyle(.plain)

                Menu {
                    Section("切换书城书源") {
                        ForEach(GlassReadSourceCatalog.discoverSources, id: \.self) { src in
                            Button {
                                configStore.account.preferredSource = src
                            } label: {
                                if src == activeDiscoverSource {
                                    Label(src, systemImage: "checkmark")
                                } else {
                                    Text(src)
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "square.stack.3d.up.fill")
                            .font(.caption2)
                        Text(activeDiscoverSource)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .bold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(.white.opacity(0.22), in: Capsule())
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 10)
        }
        .background(
            LinearGradient(
                colors: [fanqieOrange, fanqieOrange.opacity(0.86)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
    }

    private var channelTabBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 22) {
                ForEach(FanqieHomeChannel.allCases) { channel in
                    let isSelected = channel == selectedChannel
                    Button {
                        selectedChannel = channel
                    } label: {
                        VStack(spacing: 5) {
                            Text(channel.rawValue)
                                .font(.system(size: isSelected ? 17 : 15, weight: isSelected ? .bold : .medium))
                                .foregroundStyle(isSelected ? fanqieOrange : .primary)
                            Capsule()
                                .fill(isSelected ? fanqieOrange : Color.clear)
                                .frame(width: 22, height: 3)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 6)
        }
        .background(Color(.systemBackground))
    }

    private var categoryStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(categories) { cat in
                    let selected = cat.id == selectedCategory?.id
                    Button {
                        selectedCategory = cat
                        Task { await loadBooks(reset: true) }
                    } label: {
                        Text(cat.title)
                            .font(.caption.weight(selected ? .semibold : .regular))
                            .foregroundStyle(selected ? .white : .primary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(
                                selected ? fanqieOrange : Color(.secondarySystemGroupedBackground),
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .background(Color(.systemBackground))
    }

    private var filterBar: some View {
        HStack(spacing: 10) {
            filterMenu(title: "字数", current: filter.wordFilter, options: FanqieFilterState.wordOptions) { val in
                filter.wordFilter = val
                Task { await reloadChannel() }
            }
            filterMenu(title: "状态", current: filter.statusFilter, options: FanqieFilterState.statusOptions) { val in
                filter.statusFilter = val
                Task { await reloadChannel() }
            }
            filterMenu(title: "排序", current: filter.sortFilter, options: FanqieFilterState.sortOptions) { val in
                filter.sortFilter = val
                Task { await reloadChannel() }
            }
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(Color(.systemBackground))
    }

    private func filterMenu(
        title: String,
        current: String,
        options: [String],
        onSelect: @escaping (String) -> Void
    ) -> some View {
        Menu {
            ForEach(options, id: \.self) { opt in
                Button {
                    onSelect(opt)
                } label: {
                    if opt == current {
                        Label(opt, systemImage: "checkmark")
                    } else {
                        Text(opt)
                    }
                }
            }
        } label: {
            HStack(spacing: 3) {
                Text(current == "不限" ? title : current)
                    .font(.caption.weight(.medium))
                Image(systemName: "chevron.down")
                    .font(.system(size: 9))
            }
            .foregroundStyle(current == "不限" ? .secondary : fanqieOrange)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color(.secondarySystemGroupedBackground), in: Capsule())
        }
    }

    private var feedContent: some View {
        Group {
            if isLoading && books.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    ProgressView()
                    Text("正在拉取\(activeDiscoverSource)书城...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            } else if let errorMessage, books.isEmpty {
                VStack(spacing: 12) {
                    Spacer()
                    Image(systemName: "wifi.exclamationmark")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text(errorMessage)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)
                    Button("重新加载") {
                        Task { await reloadChannel() }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(fanqieOrange)
                    Spacer()
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(books) { book in
                            NavigationLink(value: book) {
                                fanqieBookCard(book)
                            }
                            .buttonStyle(.plain)
                        }

                        if !books.isEmpty {
                            Button {
                                Task { await loadBooks(reset: false) }
                            } label: {
                                if isLoading {
                                    ProgressView()
                                        .padding(.vertical, 12)
                                } else {
                                    Text("加载更多推荐")
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(fanqieOrange)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 12)
                                }
                            }
                            .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 12))
                        }
                    }
                    .padding(14)
                }
                .refreshable {
                    await reloadChannel()
                }
            }
        }
    }

    private func fanqieBookCard(_ book: BookItem) -> some View {
        HStack(alignment: .top, spacing: 12) {
            BookCoverView(
                urlString: book.coverUrl,
                title: book.cleanDisplayName,
                width: 78,
                height: 104,
                score: book.score
            )
            VStack(alignment: .leading, spacing: 6) {
                Text(book.cleanDisplayName)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text(book.abstract.isEmpty ? "暂无简介" : book.abstract)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)

                Spacer(minLength: 2)

                HStack(spacing: 6) {
                    Text(book.author)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                    ForEach(book.tagList.prefix(2), id: \.self) { tag in
                        Text(tag)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(fanqieOrange)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(fanqieOrange.opacity(0.10), in: Capsule())
                    }
                }
            }
        }
        .padding(12)
        .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: - Data Loading

    private func reloadChannel() async {
        isLoading = true
        errorMessage = nil
        currentPage = 1
        let acc = configStore.account
        let currentSource = activeDiscoverSource

        do {
            if currentSource == "番茄" && selectedChannel == .recommend && acc.isFanqieLoggedIn {
                let rec = try await FanqieSyncService.shared.fetchRecommendations(
                    sessionId: acc.fanqieSessionId,
                    page: 1,
                    host: acc.effectiveHost
                )
                if !rec.isEmpty {
                    categories = []
                    selectedCategory = nil
                    books = rec
                    isLoading = false
                    return
                }
            }

            let channelType = (selectedChannel == .female) ? "女频" : "男频"
            var activeFilter = filter
            if selectedChannel == .finished {
                activeFilter.statusFilter = "完结"
            }

            let (cats, usedHost) = try await DahuilangClient.shared.fetchDiscoverStyles(
                source: currentSource,
                sourceType: channelType,
                tab: "小说",
                filter: currentSource == "番茄" ? activeFilter : FanqieFilterState(),
                host: acc.effectiveHost
            )
            if usedHost != acc.currentHost {
                configStore.updateHost(usedHost)
            }

            let filteredCats: [DiscoverCategory]
            if selectedChannel == .ranking {
                let rankOnly = cats.filter { $0.title.contains("榜") || $0.url.contains("is_ranking=1") || $0.url.contains("bdtype=") }
                filteredCats = rankOnly.isEmpty ? cats : rankOnly
            } else {
                filteredCats = cats
            }
            categories = filteredCats
            selectedCategory = filteredCats.first
            await loadBooks(reset: true)
        } catch {
            errorMessage = error.localizedDescription
            isLoading = false
        }
    }

    private func loadBooks(reset: Bool) async {
        isLoading = true
        let nextPage = reset ? 1 : currentPage + 1
        let acc = configStore.account

        do {
            let fetched: [BookItem]
            if selectedChannel == .recommend && selectedCategory == nil && acc.isFanqieLoggedIn {
                fetched = try await FanqieSyncService.shared.fetchRecommendations(
                    sessionId: acc.fanqieSessionId,
                    page: nextPage,
                    host: acc.effectiveHost
                )
            } else if let cat = selectedCategory {
                fetched = try await DahuilangClient.shared.fetchDiscoverBooks(
                    categoryUrl: cat.url,
                    page: nextPage,
                    host: acc.effectiveHost
                )
            } else {
                fetched = []
            }
            if reset {
                books = fetched
            } else {
                let existing = Set(books.map(\.id))
                books.append(contentsOf: fetched.filter { !existing.contains($0.id) })
            }
            currentPage = nextPage
            isLoading = false
        } catch {
            errorMessage = error.localizedDescription
            isLoading = false
        }
    }
}
