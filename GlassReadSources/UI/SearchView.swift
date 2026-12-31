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
                Divider()

                if isSearching && results.isEmpty {
                    Spacer()
                    ProgressView("正在搜索「\(query.trimmingCharacters(in: .whitespacesAndNewlines))」...")
                    Spacer()
                } else if let errorMessage, results.isEmpty {
                    Spacer()
                    VStack(spacing: 14) {
                        Image(systemName: "magnifyingglass.circle")
                            .font(.system(size: 40))
                            .foregroundStyle(.secondary)
                        Text(errorMessage)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 28)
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
                                .tint(.orange)
                            }
                        }
                    }
                    Spacer()
                } else if results.isEmpty {
                    emptySearchHome
                } else {
                    List {
                        ForEach(results) { book in
                            NavigationLink(value: book) {
                                HStack(alignment: .top, spacing: 12) {
                                    BookCoverView(
                                        urlString: book.coverUrl,
                                        title: book.cleanDisplayName,
                                        width: 62,
                                        height: 84,
                                        score: book.score
                                    )
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(book.cleanDisplayName)
                                            .font(.headline)
                                            .lineLimit(1)
                                        Text("\(book.author.isEmpty ? "佚名" : book.author) · \(book.source)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        if !book.abstract.isEmpty {
                                            Text(book.abstract)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(2)
                                        }
                                        if !book.lastChapterTitle.isEmpty {
                                            Text("最新：\(book.lastChapterTitle)")
                                                .font(.caption2)
                                                .foregroundStyle(.tertiary)
                                                .lineLimit(1)
                                        }
                                    }
                                }
                                .padding(.vertical, 4)
                            }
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
                                }
                                Spacer()
                            }
                            .padding(.vertical, 10)
                            .onAppear {
                                if !isLoadingMore {
                                    triggerSearch(reset: false)
                                }
                            }
                        }
                    }
                    .listStyle(.plain)
                    .scrollDismissesKeyboard(.interactively)
                }
            }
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

    private var alwaysVisibleSearchBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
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
            .padding(.vertical, 9)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            Button("搜索") {
                isInputFocused = false
                triggerSearch(reset: true)
            }
            .font(.subheadline.weight(.semibold))
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .controlSize(.regular)
            .disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSearching)
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 6)
    }

    private var emptySearchHome: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if !searchHistory.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("搜索历史")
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
                                        .lineLimit(1)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .frame(maxWidth: .infinity)
                                        .background(Color(.secondarySystemGroupedBackground), in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                VStack(spacing: 10) {
                    Image(systemName: "magnifyingglass.circle")
                        .font(.system(size: 42))
                        .foregroundStyle(.secondary)
                    Text("输入书名或作者，点击右侧「搜索」或键盘回车")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text("支持指定书源语法，如：十日终焉@番茄")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, searchHistory.isEmpty ? 70 : 28)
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
                        selectedSource = src
                        if src != "全部" && src != "导入书源" {
                            configStore.account.preferredSource = src
                        }
                        if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            triggerSearch(reset: true)
                        }
                    } label: {
                        Text(src)
                            .font(.caption.weight(selected ? .semibold : .regular))
                            .foregroundStyle(selected ? .white : .primary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(selected ? Color.orange : Color(.secondarySystemGroupedBackground), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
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
