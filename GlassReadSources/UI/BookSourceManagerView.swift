import SwiftUI
import UniformTypeIdentifiers

/// 书源管理中心（对标 Legado / 轻阅读：网络导入、本地文件导入、剪贴板粘贴、分组筛选、批量验源与单源调试）
public struct BookSourceManagerView: View {
    @ObservedObject public var bookSourceStore: BookSourceStore

    @State private var selectedGroup: String = "全部"
    @State private var searchText: String = ""
    @State private var showURLImportSheet = false
    @State private var showPasteImportSheet = false
    @State private var showFileImporter = false
    @State private var importURLInput = ""
    @State private var pasteJSONInput = ""
    @State private var importPreview: BookSourceImportPreview?
    @State private var isImporting = false
    @State private var isBatchChecking = false
    @State private var batchProgressText = ""
    @State private var statusBanner = ""
    @State private var debuggingSource: LegadoBookSource?

    public init(bookSourceStore: BookSourceStore) {
        self.bookSourceStore = bookSourceStore
    }

    public var body: some View {
        let filtered = bookSourceStore.filteredSources(group: selectedGroup, keyword: searchText)
        VStack(spacing: 0) {
            if !statusBanner.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle.fill")
                        .foregroundStyle(.orange)
                    Text(statusBanner)
                        .font(.caption)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    Spacer()
                    Button {
                        statusBanner = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color.orange.opacity(0.1))
            }

            if isBatchChecking {
                HStack(spacing: 10) {
                    ProgressView()
                    Text(batchProgressText.isEmpty ? "正在并发校验书源..." : batchProgressText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color(.secondarySystemGroupedBackground))
            }

            groupStrip

            if filtered.isEmpty {
                emptyState
            } else {
                List {
                    ForEach(filtered) { source in
                        sourceRow(source)
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(role: .destructive) {
                                    bookSourceStore.deleteSources(urls: [source.bookSourceUrl])
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                            .swipeActions(edge: .leading, allowsFullSwipe: false) {
                                Button {
                                    debuggingSource = source
                                } label: {
                                    Label("调试", systemImage: "ladybug")
                                }
                                .tint(.blue)
                            }
                    }
                }
                .listStyle(.plain)
                .scrollDismissesKeyboard(.interactively)
            }
        }
        .glassReadProgressiveTopEdgeFade(baseColor: Color(.systemBackground))
        .navigationTitle("书源管理 (\(bookSourceStore.enabledSources.count)/\(bookSourceStore.sources.count))")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, prompt: "搜索书源名称、分组或域名")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Section("导入 Legado 书源") {
                        Button {
                            importURLInput = ""
                            showURLImportSheet = true
                        } label: {
                            Label("网络 URL 导入", systemImage: "globe")
                        }
                        Button {
                            showFileImporter = true
                        } label: {
                            Label("本地 JSON 文件导入", systemImage: "doc.badge.plus")
                        }
                        Button {
                            pasteJSONInput = UIPasteboard.general.string ?? ""
                            showPasteImportSheet = true
                        } label: {
                            Label("剪贴板 / 文本粘贴导入", systemImage: "doc.on.clipboard")
                        }
                    }

                    Section("校验与维护") {
                        Button {
                            Task { await batchVerifyEnabledSources() }
                        } label: {
                            Label("一键批量验源", systemImage: "checkmark.shield")
                        }
                        .disabled(isBatchChecking || bookSourceStore.enabledSources.isEmpty)

                        Button {
                            let n = bookSourceStore.disableFailedSources()
                            statusBanner = n > 0 ? "已禁用 \(n) 条失效书源" : "当前没有已启用的失效书源"
                        } label: {
                            Label("禁用失效源", systemImage: "eye.slash")
                        }

                        Button(role: .destructive) {
                            let n = bookSourceStore.removeFailedSources()
                            statusBanner = n > 0 ? "已清理 \(n) 条失效书源" : "当前没有标记为失效的书源"
                        } label: {
                            Label("删除失效源", systemImage: "trash")
                        }
                    }

                    Section("导出") {
                        Button {
                            if let json = bookSourceStore.exportJSON() {
                                UIPasteboard.general.string = json
                                statusBanner = "已复制全部 \(bookSourceStore.sources.count) 条书源 JSON 到剪贴板"
                            }
                        } label: {
                            Label("复制全部书源 JSON", systemImage: "square.and.arrow.up")
                        }
                        .disabled(bookSourceStore.sources.isEmpty)
                    }
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .font(.title3)
                }
            }
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.json, .plainText],
            allowsMultipleSelection: false
        ) { result in
            handleFileImport(result)
        }
        .sheet(isPresented: $showURLImportSheet) {
            urlImportSheet
        }
        .sheet(isPresented: $showPasteImportSheet) {
            pasteImportSheet
        }
        .sheet(item: $debuggingSource) { source in
            BookSourceDebugSheet(source: source, bookSourceStore: bookSourceStore)
        }
        .sheet(isPresented: Binding(
            get: { importPreview != nil },
            set: { if !$0 { importPreview = nil } }
        )) {
            if let preview = importPreview {
                importPreviewSheet(preview)
            }
        }
    }

    private var groupStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(bookSourceStore.availableGroups, id: \.self) { group in
                    let selected = selectedGroup == group
                    Button {
                        selectedGroup = group
                    } label: {
                        Text(group)
                            .font(.caption.weight(selected ? .semibold : .regular))
                            .foregroundStyle(selected ? .white : .primary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(selected ? Color.orange : Color(.secondarySystemGroupedBackground), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
        .background(Color(.systemBackground))
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "tray.and.arrow.down")
                .font(.system(size: 44))
                .foregroundStyle(.secondary)
            Text(bookSourceStore.sources.isEmpty ? "尚未导入外部 Legado 书源" : "当前筛选下无匹配书源")
                .font(.headline)
            Text("点击右上角「+」支持网络 URL 导入、本地 .json 文件导入或直接粘贴 Legado 3.0 书源 JSON，也可在「订阅中心」添加书源仓库一键自动更新。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)
            if bookSourceStore.sources.isEmpty {
                HStack(spacing: 12) {
                    Button("网络导入") {
                        importURLInput = ""
                        showURLImportSheet = true
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)

                    Button("本地文件") {
                        showFileImporter = true
                    }
                    .buttonStyle(.bordered)
                }
            }
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private func sourceRow(_ source: LegadoBookSource) -> some View {
        HStack(spacing: 12) {
            Button {
                debuggingSource = source
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(healthColor(source.healthStatus))
                            .frame(width: 8, height: 8)
                        Text(source.bookSourceName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(source.displayGroup)
                            .font(.caption2)
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.orange.opacity(0.12), in: Capsule())
                    }
                    Text(source.bookSourceUrl)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if let msg = source.lastCheckMessage, !msg.isEmpty {
                        Text(msg)
                            .font(.caption2)
                            .foregroundStyle(source.healthStatus == .failed ? .red : .secondary)
                            .lineLimit(1)
                    }
                }
            }
            .buttonStyle(.plain)

            Spacer()

            Toggle("", isOn: Binding(
                get: { source.enabled },
                set: { _ in bookSourceStore.toggleEnabled(url: source.bookSourceUrl) }
            ))
            .labelsHidden()
        }
        .padding(.vertical, 3)
    }

    private func healthColor(_ status: BookSourceHealthStatus) -> Color {
        switch status {
        case .healthy: return .green
        case .warning: return .orange
        case .failed: return .red
        case .unknown: return .gray.opacity(0.5)
        }
    }

    // MARK: - 导入弹窗

    private var urlImportSheet: some View {
        NavigationStack {
            Form {
                Section("输入 Legado 书源 JSON 直链") {
                    TextField("https://example.com/bookSources.json", text: $importURLInput)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.go)
                        .onSubmit {
                            Task { await runURLImport() }
                        }
                }
                Section {
                    Button {
                        if let clip = UIPasteboard.general.string {
                            importURLInput = clip.trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                    } label: {
                        Label("从剪贴板粘贴链接", systemImage: "doc.on.clipboard")
                    }
                } footer: {
                    Text("兼容开源阅读（Legado 3.0）及轻阅读格式的 JSON 数组或单条书源直链，将按 bookSourceUrl 自动去重。")
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("网络导入书源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { showURLImportSheet = false }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if isImporting {
                        ProgressView()
                    } else {
                        Button("解析") {
                            Task { await runURLImport() }
                        }
                        .fontWeight(.semibold)
                        .disabled(importURLInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") { dismissKeyboard() }
                }
            }
        }
        .presentationDetents([.medium])
    }

    private var pasteImportSheet: some View {
        NavigationStack {
            VStack(spacing: 12) {
                Text("支持直接粘贴 Legado 3.0 书源 JSON（单条或数组）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal)
                TextEditor(text: $pasteJSONInput)
                    .font(.system(.caption, design: .monospaced))
                    .padding(8)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
                    .padding(.horizontal)
            }
            .padding(.top, 10)
            .navigationTitle("粘贴 JSON 导入")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { showPasteImportSheet = false }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("解析预览") {
                        parseTextAndPreview(pasteJSONInput)
                        showPasteImportSheet = false
                    }
                    .fontWeight(.semibold)
                    .disabled(pasteJSONInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") { dismissKeyboard() }
                }
            }
        }
    }

    private func importPreviewSheet(_ preview: BookSourceImportPreview) -> some View {
        NavigationStack {
            List {
                Section("导入摘要") {
                    LabeledContent("识别有效书源", value: "\(preview.sources.count) 条")
                    LabeledContent("全新书源", value: "\(preview.newCount) 条")
                    LabeledContent("覆盖更新已有书源", value: "\(preview.updateCount) 条")
                    if preview.skippedCount > 0 {
                        LabeledContent("跳过无效项", value: "\(preview.skippedCount) 条")
                    }
                }

                Section("书源列表预览（前 30 条）") {
                    ForEach(preview.sources.prefix(30)) { src in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(src.bookSourceName)
                                .font(.subheadline.weight(.medium))
                            Text("\(src.displayGroup) · \(src.bookSourceUrl)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
            }
            .navigationTitle("确认导入书源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { importPreview = nil }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("确认导入") {
                        let res = bookSourceStore.importSources(preview.sources, keepEnabledState: true)
                        statusBanner = "导入成功：新增 \(res.added) 条，更新 \(res.updated) 条"
                        importPreview = nil
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }

    // MARK: - Actions

    private func runURLImport() async {
        let urlStr = importURLInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !urlStr.isEmpty else { return }
        dismissKeyboard()
        isImporting = true
        defer { isImporting = false }
        do {
            let (sources, warnings) = try await LegadoRuleEngine.shared.fetchBookSources(from: urlStr)
            showURLImportSheet = false
            importPreview = bookSourceStore.previewImport(sources, warnings: warnings)
        } catch {
            statusBanner = "网络导入失败：\(error.localizedDescription)"
            showURLImportSheet = false
        }
    }

    private func handleFileImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let data = try Data(contentsOf: url)
                let (sources, warnings) = try LegadoBookSourceParser.parse(data: data)
                importPreview = bookSourceStore.previewImport(sources, warnings: warnings)
            } catch {
                statusBanner = "本地文件导入失败：\(error.localizedDescription)"
                ReadLog.error(.source, "本地书源文件解析失败", detail: error.localizedDescription)
            }
        case .failure(let error):
            statusBanner = "选择文件失败：\(error.localizedDescription)"
        }
    }

    private func parseTextAndPreview(_ text: String) {
        do {
            let (sources, warnings) = try LegadoBookSourceParser.parse(text: text)
            importPreview = bookSourceStore.previewImport(sources, warnings: warnings)
        } catch {
            statusBanner = "粘贴解析失败：\(error.localizedDescription)"
            ReadLog.error(.source, "剪贴板书源解析失败", detail: error.localizedDescription)
        }
    }

    private func batchVerifyEnabledSources() async {
        let targets = bookSourceStore.enabledSources
        guard !targets.isEmpty else { return }
        isBatchChecking = true
        defer {
            isBatchChecking = false
            batchProgressText = ""
        }
        ReadLog.info(.source, "开始批量验源：共 \(targets.count) 条")
        var healthy = 0
        var failed = 0
        for (idx, src) in targets.enumerated() {
            batchProgressText = "正在校验 (\(idx + 1)/\(targets.count))：\(src.bookSourceName)"
            let report = await LegadoRuleEngine.shared.debugSource(src, keyword: "系统")
            bookSourceStore.updateHealth(
                url: src.bookSourceUrl,
                status: report.status,
                respondTimeMs: report.elapsedMs,
                message: report.summary
            )
            if report.status == .healthy || report.status == .warning {
                healthy += 1
            } else {
                failed += 1
            }
        }
        statusBanner = "批量验源完成：可达 \(healthy) 条，失效 \(failed) 条"
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}

/// 单书源调试与日志测试页（对标 Legado 调试源）
private struct BookSourceDebugSheet: View {
    let source: LegadoBookSource
    @ObservedObject var bookSourceStore: BookSourceStore
    @Environment(\.dismiss) private var dismiss

    @State private var keyword = "系统"
    @State private var isRunning = false
    @State private var report: BookSourceDebugReport?

    var body: some View {
        NavigationStack {
            List {
                Section("书源信息") {
                    LabeledContent("名称", value: source.bookSourceName)
                    LabeledContent("分组", value: source.displayGroup)
                    LabeledContent("域名", value: source.bookSourceUrl)
                    if let searchUrl = source.searchUrl, !searchUrl.isEmpty {
                        Text("搜索规则：\(searchUrl)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("调试关键词") {
                    HStack {
                        TextField("输入测试书名，如：系统", text: $keyword)
                            .submitLabel(.search)
                            .onSubmit { Task { await runDebug() } }
                        Button(isRunning ? "调试中..." : "开始调试") {
                            Task { await runDebug() }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                        .disabled(isRunning || keyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }

                if let report {
                    Section("调试结果") {
                        LabeledContent("结论", value: report.summary)
                        LabeledContent("HTTP 状态", value: report.statusCode == 0 ? "无响应" : "\(report.statusCode)")
                        LabeledContent("响应耗时", value: "\(report.elapsedMs) ms")
                        LabeledContent("匹配书目", value: "\(report.matchedCount) 本")
                    }

                    if !report.sampleTitles.isEmpty {
                        Section("命中预览") {
                            ForEach(report.sampleTitles, id: \.self) { title in
                                Text(title)
                                    .font(.subheadline)
                            }
                        }
                    }

                    Section("详细调试日志") {
                        ForEach(Array(report.logs.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.system(.caption2, design: .monospaced))
                                .textSelection(.enabled)
                        }
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("调试书源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") {
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    }
                }
            }
        }
    }

    private func runDebug() async {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        isRunning = true
        defer { isRunning = false }
        let res = await LegadoRuleEngine.shared.debugSource(source, keyword: keyword)
        report = res
        bookSourceStore.updateHealth(
            url: source.bookSourceUrl,
            status: res.status,
            respondTimeMs: res.elapsedMs,
            message: res.summary
        )
    }
}
