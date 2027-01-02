import SwiftUI

public struct SearchView: View {
    @ObservedObject public var bookshelfStore: BookshelfStore
    @ObservedObject public var settingsStore: ReaderSettingsStore
    @ObservedObject public var configStore: SourceConfigStore
    @ObservedObject public var bookSourceStore: BookSourceStore
    public var onTapSourceSettings: (() -> Void)? = nil

    public init(
        bookshelfStore: BookshelfStore,
        settingsStore: ReaderSettingsStore,
        configStore: SourceConfigStore,
        bookSourceStore: BookSourceStore = BookSourceStore(),
        onTapSourceSettings: (() -> Void)? = nil
    ) {
        self.bookshelfStore = bookshelfStore
        self.settingsStore = settingsStore
        self.configStore = configStore
        self.bookSourceStore = bookSourceStore
        self.onTapSourceSettings = onTapSourceSettings
    }

    private let historyStorageKey = "glassread.search.history.v1"
    private let hotKeywords = ["十日终焉", "斩神", "宿命之环", "道诡异仙", "诡秘之主", "深海余烬", "剑来", "凡人修仙传"]

    @FocusState private var isInputFocused: Bool
    @State private var query = ""
    @State private var selectedSource = "番茄"
    @State private var hasInitializedSource = false
    @State private var results: [BookItem] = []
    @State private var searchHistory: [String] = []
    @State private var currentPage = 1
    @State private var canLoadMore = false
    @State private var isSearching = false
    @State private var isLoadingMore = false
    @State private var errorMessage: String?
    @State private var activeSearchTask: Task<Void, Never>?

    private var sourceOptions: [String] {
        var base = GlassReadSourceCatalog.searchSources
        if !bookSourceStore.enabledSources.isEmpty {
            base.append("导入书源")
        }
        return base
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                alwaysVisibleSearchBar
                sourcePickerStrip

                if isSearching && results.isEmpty {
                    Spacer()
                    VStack(spacing: 10) {
                        ProgressView()
                            .tint(GlassReadPalette.accent)
                        Text("正在搜索「\(query.trimmingCharacters(in: .whitespacesAndNewlines))」...")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                } else if let errorMessage, results.isEmpty {
                    Spacer()
                    VStack(spacing: 16) {
                        GlassEmptyStateView(
                            symbol: "magnifyingglass.circle",
                            title: "未找到结果",
                            subtitle: errorMessage
                        )
                        HStack(spacing: 12) {
                            Button("重试") {
                                triggerSearch(reset: true)
                            }
                            .buttonStyle(.bordered)

                            if selectedSource != "全部" {
                                Button("切换全源搜索") {
                                    selectedSource = "全部"
                                    triggerSearch(reset: true)
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(GlassReadPalette.accent)
                            }
                        }
                    }
                    Spacer()
                } else if results.isEmpty {
                    emptySearchHome
                } else {
                    ScrollView {
                        LazyVStack(spacing: 11) {
                            ForEach(results) { book in
                                NavigationLink(value: book) {
                                    searchResultCard(book)
                                }
                                .buttonStyle(.plain)
                            }

                            if canLoadMore {
                                HStack {
                                    Spacer()
                                    if isLoadingMore {
                                        ProgressView().controlSize(.small)
                                        Text("正在加载更多...")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    } else {
                                        Button("加载更多结果") {
                                            triggerSearch(reset: false)
                                        }
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(GlassReadPalette.accent)
                                    }
                                    Spacer()
                                }
                                .padding(.vertical, 12)
                                .onAppear {
                                    if !isLoadingMore {
                                        triggerSearch(reset: false)
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 6)
                        .padding(.bottom, 24)
                    }
                    .scrollDismissesKeyboard(.interactively)
                }
            }
            .background(GlassReadPalette.pageBackground.ignoresSafeArea())
            .glassReadProgressiveTopEdgeFade()
            .navigationTitle("搜索")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if let onTapSourceSettings {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            onTapSourceSettings()
                        } label: {
                            Label("线路与书源", systemImage: "slider.horizontal.3")
                                .font(.caption)
                        }
                    }
                }
            }
            .onAppear {
                loadSearchHistory()
                if !hasInitializedSource {
                    let preferred = configStore.account.preferredSource
                    if sourceOptions.contains(preferred) {
                        selectedSource = preferred
                    }
                    hasInitializedSource = true
                }
            }
            .onChange(of: configStore.account.preferredSource) { _, newVal in
                if sourceOptions.contains(newVal), selectedSource != "全部" {
                    selectedSource = newVal
                }
            }
            .onDisappear {
                activeSearchTask?.cancel()
            }
            .navigationDestination(for: BookItem.self) { book in
                BookDetailView(
                    book: book,
                    bookshelfStore: bookshelfStore,
                    settingsStore: settingsStore,
                    configStore: configStore
                )
            }
        }
    }

    private func searchResultCard(_ book: BookItem) -> some View {
        let inShelf = bookshelfStore.isInShelf(book)
        return HStack(alignment: .top, spacing: 12) {
            BookCoverView(
                urlString: book.coverUrl,
                title: book.cleanDisplayName,
                width: 64,
                height: 88,
                score: book.score,
                cornerRadius: 8
            )
            VStack(alignment: .leading, spacing: 5) {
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
                            .foregroundStyle(inShelf ? .secondary : GlassReadPalette.accent)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(inShelf ? GlassReadPalette.subtleFill : GlassReadPalette.accentSoft, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }

                HStack(spacing: 6) {
                    Text(book.author.isEmpty ? "佚名" : book.author)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text(book.source)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(GlassReadPalette.accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(GlassReadPalette.accentSoft, in: Capsule())
                }

                if !book.abstract.isEmpty {
                    Text(book.abstract)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .lineSpacing(1.5)
                }

                if !book.lastChapterTitle.isEmpty {
                    Text("最新：\(book.lastChapterTitle)")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
        }
        .glassCard(cornerRadius: 15, padding: 12)
    }

    private var alwaysVisibleSearchBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(GlassReadPalette.accent)
                TextField("搜索书名 / 作者（当前：\(selectedSource)）", text: $query)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .focused($isInputFocused)
                    .onSubmit {
                        triggerSearch(reset: true)
                    }
                if !query.isEmpty {
                    Button {
                        query = ""
                        results = []
                        errorMessage = nil
                        canLoadMore = false
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(GlassReadPalette.cardSurface, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(GlassReadPalette.hairlineBorder, lineWidth: 0.75)
            )

            Button {
                isInputFocused = false
                triggerSearch(reset: true)
            } label: {
                Text("搜索")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(GlassReadPalette.heroGradient, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSearching)
            .opacity(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.5 : 1)
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 6)
    }

    private var emptySearchHome: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if !searchHistory.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Label("搜索历史", systemImage: "clock.arrow.circlepath")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            Button("清空") {
                                searchHistory = []
                                UserDefaults.standard.removeObject(forKey: historyStorageKey)
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 8)], alignment: .leading, spacing: 8) {
                            ForEach(searchHistory, id: \.self) { item in
                                Button {
                                    query = item
                                    isInputFocused = false
                                    triggerSearch(reset: true)
                                } label: {
                                    Text(item)
                                        .font(.caption)
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 7)
                                        .frame(maxWidth: .infinity)
                                        .background(GlassReadPalette.subtleFill, in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .glassCard(cornerRadius: 16, padding: 14)
                }

                VStack(alignment: .leading, spacing: 10) {
                    Label("热门书单直达", systemImage: "flame.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(GlassReadPalette.accent)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 88), spacing: 8)], alignment: .leading, spacing: 8) {
                        ForEach(hotKeywords, id: \.self) { kw in
                            Button {
                                GlassHaptics.selection()
                                query = kw
                                isInputFocused = false
                                triggerSearch(reset: true)
                            } label: {
                                Text(kw)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .frame(maxWidth: .infinity)
                                    .background(GlassReadPalette.subtleFill, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .glassCard(cornerRadius: 16, padding: 14)

                HStack(spacing: 8) {
                    Image(systemName: "lightbulb.fill")
                        .foregroundStyle(GlassReadPalette.gold)
                    Text("进阶技巧：输入「书名@来源」（如 十日终焉@番茄）可直接定向检索指定书源")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 6)
            }
            .padding(16)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private var sourcePickerStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(sourceOptions, id: \.self) { src in
                    let selected = selectedSource == src
                    Button {
                        GlassHaptics.selection()
                        selectedSource = src
                        if src != "全部" && src != "导入书源" {
                            configStore.account.preferredSource = src
                        }
                        if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            triggerSearch(reset: true)
                        }
                    } label: {
                        Text(src)
                            .font(.caption.weight(selected ? .semibold : .medium))
                            .foregroundStyle(selected ? .white : .primary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(
                                selected
                                    ? AnyShapeStyle(GlassReadPalette.heroGradient)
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

    private func triggerSearch(reset: Bool) {
        activeSearchTask?.cancel()
        activeSearchTask = Task {
            await performSearch(reset: reset)
        }
    }

    private func performSearch(reset: Bool) async {
        let rawQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawQuery.isEmpty else { return }

        var keyword = rawQuery
        var targetSource = selectedSource
        if keyword.contains("@") {
            let parts = keyword.split(separator: "@", maxSplits: 1)
            keyword = String(parts[0]).trimmingCharacters(in: .whitespacesAndNewlines)
            if parts.count > 1 {
                let explicitSource = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !explicitSource.isEmpty {
                    targetSource = explicitSource
                }
            }
        }
        guard !keyword.isEmpty else { return }

        let targetPage = reset ? 1 : (currentPage + 1)
        if reset {
            saveSearchHistory(rawQuery)
            isSearching = true
            errorMessage = nil
            currentPage = 1
            canLoadMore = false
        } else {
            guard !isLoadingMore else { return }
            isLoadingMore = true
        }
        defer {
            if reset { isSearching = false }
            isLoadingMore = false
        }

        do {
            var aggregated: [BookItem] = []
            if targetSource == "导入书源" {
                let enabled = Array(bookSourceStore.enabledSources.prefix(8))
                aggregated = await searchImportedSourcesConcurrently(sources: enabled, keyword: keyword, page: targetPage)
                ReadLog.info(.source, "导入书源搜索「\(keyword)」命中 \(aggregated.count) 条")
            } else {
                let acc = configStore.account
                let (found, usedHost) = try await DahuilangClient.shared.search(
                    keyword: keyword,
                    source: targetSource,
                    tab: "小说",
                    page: targetPage,
                    host: acc.effectiveHost,
                    token: acc.qtToken,
                    deviceId: acc.deviceId
                )
                guard !Task.isCancelled else { return }
                if usedHost != acc.currentHost {
                    configStore.updateHost(usedHost)
                }
                aggregated.append(contentsOf: found)
                if reset && targetSource == "全部" && !bookSourceStore.enabledSources.isEmpty {
                    let extraSources = Array(bookSourceStore.enabledSources.prefix(4))
                    let extra = await searchImportedSourcesConcurrently(sources: extraSources, keyword: keyword, page: 1)
                    aggregated.append(contentsOf: extra)
                }
            }

            guard !Task.isCancelled else { return }

            if reset {
                results = Self.deduplicatedBooks(aggregated)
            } else {
                results = Self.deduplicatedBooks(results + aggregated)
            }
            currentPage = targetPage
            canLoadMore = targetSource != "导入书源" && aggregated.count >= 8

            if results.isEmpty {
                errorMessage = "未在「\(targetSource)」找到「\(keyword)」，可尝试切换全源搜索或在「我的 → 线路测速」优选线路"
            }
        } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled {
                return
            }
            if reset {
                results = []
                errorMessage = "搜索失败：\(error.localizedDescription)"
            }
            ReadLog.error(.network, "搜索失败：\(keyword)", detail: error.localizedDescription)
        }
    }

    private func searchImportedSourcesConcurrently(
        sources: [LegadoBookSource],
        keyword: String,
        page: Int
    ) async -> [BookItem] {
        guard !sources.isEmpty else { return [] }
        return await withTaskGroup(of: [BookItem].self, returning: [BookItem].self) { group in
            for src in sources {
                group.addTask {
                    await LegadoRuleEngine.shared.search(source: src, keyword: keyword, page: page)
                }
            }
            var combined: [BookItem] = []
            for await items in group {
                combined.append(contentsOf: items)
            }
            return combined
        }
    }

    private static func deduplicatedBooks(_ books: [BookItem]) -> [BookItem] {
        var seen: Set<String> = []
        var unique: [BookItem] = []
        for book in books {
            if seen.insert(book.id).inserted {
                unique.append(book)
            }
        }
        return unique
    }

    private func loadSearchHistory() {
        searchHistory = UserDefaults.standard.stringArray(forKey: historyStorageKey) ?? []
    }

    private func saveSearchHistory(_ term: String) {
        var updated = searchHistory.filter { $0 != term }
        updated.insert(term, at: 0)
        if updated.count > 12 {
            updated = Array(updated.prefix(12))
        }
        searchHistory = updated
        UserDefaults.standard.set(updated, forKey: historyStorageKey)
    }
}
