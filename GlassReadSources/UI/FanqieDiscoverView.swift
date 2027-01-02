import SwiftUI

public enum FanqieHomeChannel: String, CaseIterable, Identifiable, Sendable {
    case recommend = "推荐"
    case male = "男频"
    case female = "女频"
    case ranking = "排行榜"
    case finished = "完结"

    public var id: String { rawValue }
}

/// Source-aware presentation & filtering profile so every supported bookstore
/// (番茄 / 七猫 / 书旗 / 塔读 / QQ阅读 / 69书吧) gets tailored channels, accent palette, and grouping.
public struct DiscoverStoreProfile: Sendable {
    public let source: String
    public let tagline: String
    public let accentColor: Color
    public let secondaryColor: Color
    public let channels: [FanqieHomeChannel]
    public let supportsFanqieFilter: Bool

    public var gradient: LinearGradient {
        LinearGradient(
            colors: [accentColor, secondaryColor],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    public static func profile(for rawSource: String) -> DiscoverStoreProfile {
        let src = GlassReadSourceCatalog.normalizedDiscoverSource(rawSource)
        switch src {
        case "七猫":
            return DiscoverStoreProfile(
                source: "七猫",
                tagline: "七猫热门分类与出版图书",
                accentColor: Color(red: 0.92, green: 0.62, blue: 0.14),
                secondaryColor: Color(red: 0.80, green: 0.44, blue: 0.08),
                channels: [.male, .female],
                supportsFanqieFilter: false
            )
        case "书旗":
            return DiscoverStoreProfile(
                source: "书旗",
                tagline: "书旗五大榜单 · 男女频精选",
                accentColor: Color(red: 0.12, green: 0.68, blue: 0.56),
                secondaryColor: Color(red: 0.08, green: 0.52, blue: 0.48),
                channels: [.ranking, .finished, .male, .female],
                supportsFanqieFilter: false
            )
        case "塔读":
            return DiscoverStoreProfile(
                source: "塔读",
                tagline: "塔读全站热书 · 题材分类",
                accentColor: Color(red: 0.18, green: 0.62, blue: 0.44),
                secondaryColor: Color(red: 0.10, green: 0.46, blue: 0.34),
                channels: [.male, .female, .ranking],
                supportsFanqieFilter: false
            )
        case "QQ阅读":
            return DiscoverStoreProfile(
                source: "QQ阅读",
                tagline: "阅文精选榜单 · 今日必读",
                accentColor: Color(red: 0.16, green: 0.52, blue: 0.92),
                secondaryColor: Color(red: 0.10, green: 0.36, blue: 0.78),
                channels: [.recommend, .male, .female, .ranking, .finished],
                supportsFanqieFilter: false
            )
        case "69书吧":
            return DiscoverStoreProfile(
                source: "69书吧",
                tagline: "69书吧连载与完结分类",
                accentColor: Color(red: 0.48, green: 0.36, blue: 0.86),
                secondaryColor: Color(red: 0.34, green: 0.24, blue: 0.72),
                channels: [.recommend, .male, .female, .finished],
                supportsFanqieFilter: false
            )
        default:
            return DiscoverStoreProfile(
                source: "番茄",
                tagline: "番茄精选 · 榜单与精准筛选",
                accentColor: Color(red: 0.95, green: 0.40, blue: 0.24),
                secondaryColor: Color(red: 0.85, green: 0.28, blue: 0.20),
                channels: [.recommend, .male, .female, .ranking, .finished],
                supportsFanqieFilter: true
            )
        }
    }

    public func resolvedChannel(_ current: FanqieHomeChannel) -> FanqieHomeChannel {
        channels.contains(current) ? current : (channels.first ?? .male)
    }

    /// Filters raw `/discovestyle` categories according to both the active bookstore and channel,
    /// using preserved `section` metadata so bookstores like 书旗 / QQ阅读 / 69书吧 route accurately.
    public static func filterCategories(
        _ categories: [DiscoverCategory],
        source: String,
        channel: FanqieHomeChannel
    ) -> [DiscoverCategory] {
        guard !categories.isEmpty else { return [] }
        switch channel {
        case .ranking:
            let ranked = categories.filter { cat in
                cat.section.contains("榜")
                    || cat.title.contains("榜")
                    || cat.url.contains("is_ranking=1")
                    || cat.url.contains("bdtype=")
                    || cat.url.contains("rankId=")
            }
            return ranked.isEmpty ? categories : ranked
        case .finished:
            if source == "番茄" {
                return categories
            }
            let finished = categories.filter { cat in
                cat.section.contains("完结")
                    || cat.section.contains("完本")
                    || cat.title.contains("完结")
                    || cat.title.contains("完本")
            }
            return finished.isEmpty ? categories : finished
        case .recommend:
            if source == "QQ阅读" {
                let featured = categories.filter { cat in
                    cat.section.isEmpty || cat.title.contains("必读") || cat.title.contains("榜")
                }
                return featured.isEmpty ? categories : featured
            }
            return categories
        case .male, .female:
            if source == "QQ阅读" {
                let genreOnly = categories.filter { !$0.section.isEmpty && !$0.title.contains("榜") && !$0.title.contains("必读") }
                return genreOnly.isEmpty ? categories : genreOnly
            }
            return categories
        }
    }

    /// Extracts ordered unique section titles from filtered categories.
    public static func orderedSections(from categories: [DiscoverCategory]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for cat in categories {
            let name = cat.section.isEmpty ? "精选" : cat.section
            if seen.insert(name).inserted {
                result.append(name)
            }
        }
        return result
    }
}

public struct FanqieDiscoverView: View {
    @ObservedObject public var bookshelfStore: BookshelfStore
    @ObservedObject public var settingsStore: ReaderSettingsStore
    @ObservedObject public var configStore: SourceConfigStore
    public var onTapSearch: () -> Void

    @State private var selectedChannel: FanqieHomeChannel = .recommend
    @State private var categories: [DiscoverCategory] = []
    @State private var selectedSection: String = ""
    @State private var selectedCategory: DiscoverCategory?
    @State private var filter = FanqieFilterState()
    @State private var books: [BookItem] = []
    @State private var currentPage = 1
    @State private var isLoading = false
    @State private var isLoadingMore = false
    @State private var hasMore = true
    @State private var errorMessage: String?
    @State private var activeLoadTask: Task<Void, Never>?
    @State private var categoriesCache: [String: (savedAt: Date, items: [DiscoverCategory])] = [:]
    @State private var booksCache: [String: (savedAt: Date, items: [BookItem])] = [:]
    private let discoverCacheTTL: TimeInterval = 180

    private var activeDiscoverSource: String {
        GlassReadSourceCatalog.normalizedDiscoverSource(configStore.account.preferredSource)
    }

    private var storeProfile: DiscoverStoreProfile {
        DiscoverStoreProfile.profile(for: activeDiscoverSource)
    }

    private var availableSections: [String] {
        DiscoverStoreProfile.orderedSections(from: categories)
    }

    private var visibleCategories: [DiscoverCategory] {
        let sections = availableSections
        guard sections.count > 1 else { return categories }
        let activeSec = sections.contains(selectedSection) ? selectedSection : (sections.first ?? "")
        return categories.filter { ($0.section.isEmpty ? "精选" : $0.section) == activeSec }
    }

    public init(
        bookshelfStore: BookshelfStore,
        settingsStore: ReaderSettingsStore,
        configStore: SourceConfigStore,
        onTapSearch: @escaping () -> Void
    ) {
        self.bookshelfStore = bookshelfStore
        self.settingsStore = settingsStore
        self.configStore = configStore
        self.onTapSearch = onTapSearch
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                discoverTopBar
                sourceQuickSwitcherStrip
                channelTabBar
                if availableSections.count > 1 {
                    sectionStrip
                }
                if !visibleCategories.isEmpty {
                    categoryStrip
                }
                if storeProfile.supportsFanqieFilter && (selectedChannel == .male || selectedChannel == .female) {
                    filterBar
                }
                feedContent
                    .overlay(alignment: .top) {
                        GlassReadHeaderSeamFade()
                    }
            }
            .background(GlassReadPalette.pageBackground.ignoresSafeArea())
            .navigationDestination(for: BookItem.self) { book in
                BookDetailView(
                    book: book,
                    bookshelfStore: bookshelfStore,
                    settingsStore: settingsStore,
                    configStore: configStore
                )
            }
        }
        .onChange(of: activeDiscoverSource) { _, newSource in
            let nextProfile = DiscoverStoreProfile.profile(for: newSource)
            let resolved = nextProfile.resolvedChannel(selectedChannel)
            if selectedChannel != resolved {
                selectedChannel = resolved
            }
            selectedSection = ""
            selectedCategory = nil
        }
        .task(id: "\(activeDiscoverSource)::\(selectedChannel.rawValue)") {
            await reloadChannel()
        }
    }

    private var discoverTopBar: some View {
        HStack(spacing: 10) {
            Button(action: onTapSearch) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(storeProfile.accentColor)
                    Text("搜索\(activeDiscoverSource)好书、作者或书名@来源")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(GlassReadPalette.cardSurface, in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(GlassReadPalette.hairlineBorder, lineWidth: 0.75)
                )
                .shadow(color: GlassReadPalette.cardShadow, radius: 6, y: 2)
            }
            .buttonStyle(.plain)

            Menu {
                Section("切换书城书源") {
                    ForEach(GlassReadSourceCatalog.discoverSources, id: \.self) { src in
                        Button {
                            GlassHaptics.selection()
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
                        .fixedSize(horizontal: true, vertical: false)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .bold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(storeProfile.gradient, in: Capsule())
                .shadow(color: storeProfile.accentColor.opacity(0.25), radius: 6, y: 2)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 6)
    }

    private var sourceQuickSwitcherStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(GlassReadSourceCatalog.discoverSources, id: \.self) { src in
                    let selected = src == activeDiscoverSource
                    let profile = DiscoverStoreProfile.profile(for: src)
                    Button {
                        guard !selected else { return }
                        GlassHaptics.selection()
                        configStore.account.preferredSource = src
                    } label: {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(selected ? Color.white : profile.accentColor)
                                .frame(width: 6, height: 6)
                            Text(src)
                                .font(.caption.weight(selected ? .semibold : .medium))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .foregroundStyle(selected ? .white : .primary)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 5.5)
                        .background(
                            selected
                                ? AnyShapeStyle(profile.gradient)
                                : AnyShapeStyle(GlassReadPalette.cardSurface),
                            in: Capsule()
                        )
                        .overlay(
                            Capsule()
                                .strokeBorder(selected ? Color.clear : GlassReadPalette.hairlineBorder, lineWidth: 0.7)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 4)
        }
    }

    private var channelTabBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 22) {
                ForEach(storeProfile.channels) { channel in
                    let isSelected = channel == selectedChannel
                    Button {
                        GlassHaptics.selection()
                        withAnimation(.easeInOut(duration: 0.18)) {
                            selectedChannel = channel
                        }
                    } label: {
                        VStack(spacing: 6) {
                            Text(channel.rawValue)
                                .font(.system(size: isSelected ? 17 : 15, weight: isSelected ? .bold : .medium))
                                .foregroundStyle(isSelected ? storeProfile.accentColor : .secondary)
                            Capsule()
                                .fill(isSelected ? storeProfile.accentColor : Color.clear)
                                .frame(width: 22, height: 3)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 4)
        }
    }

    private var sectionStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(availableSections, id: \.self) { sec in
                    let activeSec = availableSections.contains(selectedSection) ? selectedSection : (availableSections.first ?? "")
                    let selected = sec == activeSec
                    Button {
                        GlassHaptics.selection()
                        selectedSection = sec
                        let nextCats = categories.filter { ($0.section.isEmpty ? "精选" : $0.section) == sec }
                        selectedCategory = nextCats.first
                        scheduleBooksLoad(reset: true)
                    } label: {
                        Text(sec)
                            .font(.caption.weight(selected ? .bold : .medium))
                            .foregroundStyle(selected ? storeProfile.accentColor : .secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4.5)
                            .background(
                                selected ? storeProfile.accentColor.opacity(0.14) : Color.clear,
                                in: Capsule()
                            )
                            .overlay(
                                Capsule()
                                    .strokeBorder(selected ? storeProfile.accentColor.opacity(0.32) : GlassReadPalette.hairlineBorder, lineWidth: 0.7)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 2)
        }
    }

    private var categoryStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(visibleCategories) { cat in
                    let selected = cat.id == selectedCategory?.id
                    Button {
                        GlassHaptics.selection()
                        selectedCategory = cat
                        scheduleBooksLoad(reset: true)
                    } label: {
                        Text(cat.title)
                            .font(.caption.weight(selected ? .semibold : .medium))
                            .foregroundStyle(selected ? .white : .primary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(
                                selected
                                    ? AnyShapeStyle(storeProfile.gradient)
                                    : AnyShapeStyle(GlassReadPalette.cardSurface),
                                in: Capsule()
                            )
                            .overlay(
                                Capsule()
                                    .strokeBorder(selected ? Color.clear : GlassReadPalette.hairlineBorder, lineWidth: 0.7)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 7)
        }
    }

    private var filterBar: some View {
        HStack(spacing: 8) {
            filterMenu(title: "字数", current: filter.wordFilter, options: FanqieFilterState.wordOptions) { val in
                filter.wordFilter = val
                scheduleChannelReload(forceRefresh: true)
            }
            filterMenu(title: "状态", current: filter.statusFilter, options: FanqieFilterState.statusOptions) { val in
                filter.statusFilter = val
                scheduleChannelReload(forceRefresh: true)
            }
            filterMenu(title: "排序", current: filter.sortFilter, options: FanqieFilterState.sortOptions) { val in
                filter.sortFilter = val
                scheduleChannelReload(forceRefresh: true)
            }
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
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
            .foregroundStyle(current == "不限" ? .secondary : storeProfile.accentColor)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(GlassReadPalette.cardSurface, in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(current == "不限" ? GlassReadPalette.hairlineBorder : storeProfile.accentColor.opacity(0.35), lineWidth: 0.75)
            )
        }
    }

    private var feedContent: some View {
        Group {
            if isLoading && books.isEmpty {
                VStack(spacing: 12) {
                    Spacer()
                    ProgressView()
                        .tint(storeProfile.accentColor)
                    Text("正在拉取\(activeDiscoverSource)书城精选...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            } else if let errorMessage, books.isEmpty {
                VStack(spacing: 16) {
                    Spacer()
                    GlassEmptyStateView(
                        symbol: "wifi.exclamationmark",
                        title: "\(activeDiscoverSource)书城暂不可用",
                        subtitle: errorMessage,
                        actionTitle: "重新加载"
                    ) {
                        Task { await reloadChannel() }
                    }
                    fallbackStoreQuickSwitchRow
                    Spacer()
                }
            } else if books.isEmpty {
                VStack(spacing: 16) {
                    Spacer()
                    GlassEmptyStateView(
                        symbol: "books.vertical",
                        title: "\(activeDiscoverSource)当前分类暂无书目",
                        subtitle: "该书源上游接口暂时返回为空，可一键切换至可用书城或直接使用全源搜索。",
                        actionTitle: "重新加载"
                    ) {
                        Task { await reloadChannel() }
                    }
                    fallbackStoreQuickSwitchRow
                    Spacer()
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        if selectedChannel != .ranking && books.count >= 4 {
                            featuredCarousel(Array(books.prefix(4)))
                        }

                        let listBooks = (selectedChannel != .ranking && books.count >= 4)
                            ? Array(books.dropFirst(4))
                            : books

                        ForEach(Array(listBooks.enumerated()), id: \.element.id) { idx, book in
                            NavigationLink(value: book) {
                                fanqieBookCard(book, rank: selectedChannel == .ranking ? idx + 1 : nil)
                            }
                            .buttonStyle(.plain)
                        }

                        if !books.isEmpty {
                            if hasMore {
                                Button {
                                    Task { await loadBooks(reset: false) }
                                } label: {
                                    HStack(spacing: 8) {
                                        if isLoadingMore || isLoading {
                                            ProgressView().controlSize(.small)
                                        } else {
                                            Text("加载更多推荐")
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(storeProfile.accentColor)
                                        }
                                    }
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 13)
                                }
                                .disabled(isLoadingMore || isLoading)
                                .glassCard(cornerRadius: 14, padding: 0)
                            } else {
                                Text("— 已显示全部推荐 —")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 14)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 24)
                }
                .refreshable {
                    await reloadChannel(forceRefresh: true)
                }
            }
        }
    }

    private var fallbackStoreQuickSwitchRow: some View {
        let alternatives = GlassReadSourceCatalog.healthyFallbackDiscoverSources.filter { $0 != activeDiscoverSource }
        return VStack(spacing: 10) {
            if !alternatives.isEmpty {
                Text("一键切换至稳定可用书城")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    ForEach(alternatives, id: \.self) { src in
                        let altProfile = DiscoverStoreProfile.profile(for: src)
                        Button {
                            GlassHaptics.selection()
                            configStore.account.preferredSource = src
                        } label: {
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(altProfile.accentColor)
                                    .frame(width: 6, height: 6)
                                Text(src)
                                    .font(.caption.weight(.semibold))
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(GlassReadPalette.cardSurface, in: Capsule())
                            .overlay(
                                Capsule()
                                    .strokeBorder(GlassReadPalette.hairlineBorder, lineWidth: 0.75)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Button {
                GlassHaptics.light()
                onTapSearch()
            } label: {
                Label("去搜索页全源查找书籍", systemImage: "magnifyingglass")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(storeProfile.accentColor)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(storeProfile.accentColor.opacity(0.12), in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
    }

    private func featuredCarousel(_ featured: [BookItem]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("\(activeDiscoverSource)主编精选")
                    .font(.subheadline.weight(.bold))
                Spacer()
                Text(selectedCategory?.title ?? selectedChannel.rawValue)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(featured) { book in
                        NavigationLink(value: book) {
                            VStack(alignment: .leading, spacing: 7) {
                                BookCoverView(
                                    urlString: book.coverUrl,
                                    title: book.cleanDisplayName,
                                    width: 104,
                                    height: 140,
                                    score: book.score,
                                    cornerRadius: 10
                                )
                                Text(book.cleanDisplayName)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text(book.author.isEmpty ? "精选推荐" : book.author)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            .frame(width: 104)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 2)
            }
        }
        .glassCard(cornerRadius: 16, padding: 14)
    }

    private func fanqieBookCard(_ book: BookItem, rank: Int?) -> some View {
        let inShelf = bookshelfStore.isInShelf(book)
        return HStack(alignment: .top, spacing: 12) {
            ZStack(alignment: .topLeading) {
                BookCoverView(
                    urlString: book.coverUrl,
                    title: book.cleanDisplayName,
                    width: 76,
                    height: 102,
                    score: book.score,
                    cornerRadius: 9
                )
                if let rank {
                    rankBadge(rank)
                        .offset(x: -4, y: -4)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top, spacing: 6) {
                    Text(book.cleanDisplayName)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button {
                        GlassHaptics.light()
                        if inShelf {
                            bookshelfStore.removeBook(book)
                        } else {
                            bookshelfStore.addOrUpdateBook(book, isFromFanqie: book.source == "番茄")
                        }
                    } label: {
                        Text(inShelf ? "已在书架" : "+ 书架")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(inShelf ? .secondary : storeProfile.accentColor)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(inShelf ? GlassReadPalette.subtleFill : storeProfile.accentColor.opacity(0.12), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }

                Text(book.abstract.isEmpty ? "暂无简介" : book.abstract)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .lineSpacing(2)

                Spacer(minLength: 2)

                HStack(spacing: 6) {
                    Text(book.author.isEmpty ? "佚名" : book.author)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                    ForEach(book.tagList.prefix(2), id: \.self) { tag in
                        Text(tag)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(storeProfile.accentColor)
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 2)
                            .background(storeProfile.accentColor.opacity(0.12), in: Capsule())
                    }
                }
            }
        }
        .glassCard(cornerRadius: 15, padding: 12)
    }

    private func rankBadge(_ rank: Int) -> some View {
        let color: Color = {
            switch rank {
            case 1: return Color(red: 0.94, green: 0.65, blue: 0.14)
            case 2: return Color(red: 0.56, green: 0.60, blue: 0.66)
            case 3: return Color(red: 0.76, green: 0.46, blue: 0.25)
            default: return Color.black.opacity(0.62)
            }
        }()
        return Text("\(rank)")
            .font(.system(size: 11, weight: .heavy, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: 22, height: 22)
            .background(color, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .shadow(color: color.opacity(0.35), radius: 3, y: 1)
    }

    // MARK: - Data Loading

    private func scheduleChannelReload(forceRefresh: Bool = false) {
        activeLoadTask?.cancel()
        activeLoadTask = Task {
            await reloadChannel(forceRefresh: forceRefresh)
        }
    }

    private func scheduleBooksLoad(reset: Bool, forceRefresh: Bool = false) {
        activeLoadTask?.cancel()
        activeLoadTask = Task {
            await loadBooks(reset: reset, forceRefresh: forceRefresh)
        }
    }

    private func reloadChannel(forceRefresh: Bool = false) async {
        isLoading = true
        isLoadingMore = false
        hasMore = true
        errorMessage = nil
        currentPage = 1
        let acc = configStore.account
        let currentSource = activeDiscoverSource
        let profile = DiscoverStoreProfile.profile(for: currentSource)
        let activeChannel = profile.resolvedChannel(selectedChannel)
        if activeChannel != selectedChannel {
            selectedChannel = activeChannel
        }

        do {
            if currentSource == "番茄" && activeChannel == .recommend && acc.isFanqieLoggedIn {
                let recKey = "fanqie-rec::\(acc.fanqieSessionId.prefix(8))"
                if !forceRefresh,
                   let hit = booksCache[recKey],
                   Date().timeIntervalSince(hit.savedAt) < discoverCacheTTL {
                    categories = []
                    selectedSection = ""
                    selectedCategory = nil
                    books = hit.items
                    hasMore = hit.items.count >= 8
                    isLoading = false
                    return
                }
                let rec = try await FanqieSyncService.shared.fetchRecommendations(
                    sessionId: acc.fanqieSessionId,
                    page: 1,
                    host: acc.effectiveHost
                )
                guard !Task.isCancelled else { return }
                if !rec.isEmpty {
                    booksCache[recKey] = (Date(), rec)
                    categories = []
                    selectedSection = ""
                    selectedCategory = nil
                    books = rec
                    hasMore = rec.count >= 8
                    isLoading = false
                    return
                }
            }

            let channelType = (activeChannel == .female) ? "女频" : "男频"
            var activeFilter = filter
            if activeChannel == .finished {
                activeFilter.statusFilter = "完结"
            }

            let catCacheKey = "\(currentSource)::\(channelType)::\(activeChannel.rawValue)::\(activeFilter.wordFilter)::\(activeFilter.statusFilter)::\(activeFilter.sortFilter)"
            let cats: [DiscoverCategory]
            if !forceRefresh,
               let cachedCats = categoriesCache[catCacheKey],
               Date().timeIntervalSince(cachedCats.savedAt) < discoverCacheTTL {
                cats = cachedCats.items
            } else {
                let (fetchedCats, usedHost) = try await DahuilangClient.shared.fetchDiscoverStyles(
                    source: currentSource,
                    sourceType: channelType,
                    tab: "小说",
                    filter: profile.supportsFanqieFilter ? activeFilter : FanqieFilterState(),
                    host: acc.effectiveHost
                )
                guard !Task.isCancelled else { return }
                if usedHost != acc.currentHost {
                    configStore.updateHost(usedHost)
                }
                cats = fetchedCats
                categoriesCache[catCacheKey] = (Date(), fetchedCats)
            }

            let filteredCats = DiscoverStoreProfile.filterCategories(cats, source: currentSource, channel: activeChannel)
            categories = filteredCats
            let sections = DiscoverStoreProfile.orderedSections(from: filteredCats)
            if !sections.contains(selectedSection) {
                selectedSection = sections.first ?? ""
            }
            let sectionCats: [DiscoverCategory]
            if sections.count > 1, !selectedSection.isEmpty {
                sectionCats = filteredCats.filter { ($0.section.isEmpty ? "精选" : $0.section) == selectedSection }
            } else {
                sectionCats = filteredCats
            }
            selectedCategory = sectionCats.first ?? filteredCats.first
            await loadBooks(reset: true, forceRefresh: forceRefresh)
            // If the default category returned empty without an upstream error, probe up to 2 sibling categories
            // so transient empty buckets never leave the home screen blank when other genres are populated.
            if books.isEmpty && errorMessage == nil && sectionCats.count > 1 {
                for fallbackCat in sectionCats.dropFirst().prefix(2) {
                    guard !Task.isCancelled else { break }
                    selectedCategory = fallbackCat
                    await loadBooks(reset: true, forceRefresh: forceRefresh)
                    if !books.isEmpty || errorMessage != nil {
                        break
                    }
                }
            }
        } catch {
            if !Task.isCancelled {
                errorMessage = error.localizedDescription
                books = []
                isLoading = false
            }
        }
    }

    private func loadBooks(reset: Bool, forceRefresh: Bool = false) async {
        if reset {
            isLoading = true
            isLoadingMore = false
            hasMore = true
            errorMessage = nil
        } else {
            guard !isLoadingMore, !isLoading, hasMore else { return }
            isLoadingMore = true
        }
        let nextPage = reset ? 1 : currentPage + 1
        let acc = configStore.account
        let currentSource = activeDiscoverSource
        let catKey = selectedCategory?.url ?? "rec"
        let pageCacheKey = "\(currentSource)::\(catKey)::p\(nextPage)"

        if reset && !forceRefresh,
           let cached = booksCache[pageCacheKey],
           Date().timeIntervalSince(cached.savedAt) < discoverCacheTTL {
            books = cached.items
            currentPage = 1
            hasMore = cached.items.count >= 6
            isLoading = false
            return
        }

        do {
            let fetched: [BookItem]
            if currentSource == "番茄" && selectedChannel == .recommend && selectedCategory == nil && acc.isFanqieLoggedIn {
                fetched = try await FanqieSyncService.shared.fetchRecommendations(
                    sessionId: acc.fanqieSessionId,
                    page: nextPage,
                    host: acc.effectiveHost
                )
            } else if let cat = selectedCategory {
                fetched = try await DahuilangClient.shared.fetchDiscoverBooks(
                    categoryUrl: cat.url,
                    page: nextPage,
                    source: currentSource,
                    tab: "小说",
                    host: acc.effectiveHost
                )
            } else {
                fetched = []
            }
            guard !Task.isCancelled else { return }
            if reset {
                books = fetched
                if !fetched.isEmpty {
                    booksCache[pageCacheKey] = (Date(), fetched)
                }
                hasMore = fetched.count >= 6
            } else {
                let existing = Set(books.map(\.id))
                let uniqueNew = fetched.filter { !existing.contains($0.id) }
                books.append(contentsOf: uniqueNew)
                hasMore = !uniqueNew.isEmpty
            }
            currentPage = nextPage
            isLoading = false
            isLoadingMore = false
        } catch {
            if !Task.isCancelled {
                errorMessage = error.localizedDescription
                if reset {
                    books = []
                }
                isLoading = false
                isLoadingMore = false
            }
        }
    }
}
