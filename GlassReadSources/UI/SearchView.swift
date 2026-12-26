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

    @State private var query = ""
    @State private var selectedSource = "番茄"
    @State private var results: [BookItem] = []
    @State private var isSearching = false
    @State private var errorMessage: String?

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
                sourcePickerStrip
                if isSearching {
                    Spacer()
                    ProgressView("正在搜索...")
                    Spacer()
                } else if let errorMessage {
                    Spacer()
                    Text(errorMessage)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding()
                    Spacer()
                } else if results.isEmpty {
                    Spacer()
                    VStack(spacing: 10) {
                        Image(systemName: "magnifyingglass.circle")
                            .font(.system(size: 44))
                            .foregroundStyle(.secondary)
                        Text("输入书名或作者开始搜索")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Text("支持快捷语法，如：十日终焉@番茄")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    Spacer()
                } else {
                    List(results) { book in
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
                                    Text("\(book.author) · \(book.source)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Text(book.abstract)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                    .listStyle(.plain)
                    .scrollDismissesKeyboard(.interactively)
                }
            }
            .navigationTitle("搜索")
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
                let preferred = configStore.account.preferredSource
                if sourceOptions.contains(preferred) {
                    selectedSource = preferred
                }
            }
            .onChange(of: configStore.account.preferredSource) { _, newVal in
                if sourceOptions.contains(newVal), selectedSource != "全部" {
                    selectedSource = newVal
                }
            }
            .searchable(text: $query, prompt: "搜索书名 / 作者（当前：\(selectedSource)）")
            .onSubmit(of: .search) {
                Task { await performSearch() }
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

    private var sourcePickerStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(sourceOptions, id: \.self) { src in
                    let selected = selectedSource == src
                    Button {
                        selectedSource = src
                        if src != "全部" {
                            configStore.account.preferredSource = src
                        }
                        if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Task { await performSearch() }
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

    private func performSearch() async {
        var keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return }
        var targetSource = selectedSource
        if keyword.contains("@") {
            let parts = keyword.split(separator: "@", maxSplits: 1)
            keyword = String(parts[0])
            if parts.count > 1 {
                targetSource = String(parts[1])
            }
        }
        isSearching = true
        errorMessage = nil
        do {
            var aggregated: [BookItem] = []
            if targetSource == "导入书源" {
                let enabled = Array(bookSourceStore.enabledSources.prefix(8))
                for src in enabled {
                    let found = await LegadoRuleEngine.shared.search(source: src, keyword: keyword, page: 1)
                    aggregated.append(contentsOf: found)
                }
                ReadLog.info(.source, "导入书源搜索「\(keyword)」命中 \(aggregated.count) 条")
            } else {
                let acc = configStore.account
                let (found, usedHost) = try await DahuilangClient.shared.search(
                    keyword: keyword,
                    source: targetSource,
                    tab: "小说",
                    page: 1,
                    host: acc.effectiveHost,
                    token: acc.qtToken,
                    deviceId: acc.deviceId
                )
                if usedHost != acc.currentHost {
                    configStore.updateHost(usedHost)
                }
                aggregated.append(contentsOf: found)
                if targetSource == "全部" && !bookSourceStore.enabledSources.isEmpty {
                    for src in bookSourceStore.enabledSources.prefix(4) {
                        let extra = await LegadoRuleEngine.shared.search(source: src, keyword: keyword, page: 1)
                        aggregated.append(contentsOf: extra)
                    }
                }
            }
            results = aggregated
            if aggregated.isEmpty {
                errorMessage = "未找到相关书籍，可尝试切换来源为「全部」或在「我的 → 书源管理」导入更多书源"
            }
        } catch {
            errorMessage = error.localizedDescription
            ReadLog.error(.network, "搜索失败：\(keyword)", detail: error.localizedDescription)
        }
        isSearching = false
    }
}
