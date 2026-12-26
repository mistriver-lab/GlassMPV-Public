import SwiftUI

/// 内置日志检测与 Bug 诊断中心（支持一键健康巡检、分级过滤、详情查看、复制与文件导出）
public struct DiagnosticsLogView: View {
    @ObservedObject public var configStore: SourceConfigStore
    @ObservedObject public var bookshelfStore: BookshelfStore
    @ObservedObject public var bookSourceStore: BookSourceStore

    @State private var entries: [ReadDiagnosticsLogger.Entry] = []
    @State private var selectedLevel: ReadDiagnosticsLogger.Level? = nil
    @State private var selectedCategory: ReadDiagnosticsLogger.Category? = nil
    @State private var keyword: String = ""
    @State private var isRunningSelfCheck = false
    @State private var selfCheckReport: [SelfCheckItem] = []
    @State private var toastMessage: String = ""

    public struct SelfCheckItem: Identifiable {
        public let id = UUID()
        public let title: String
        public let detail: String
        public let passed: Bool
    }

    public init(
        configStore: SourceConfigStore,
        bookshelfStore: BookshelfStore,
        bookSourceStore: BookSourceStore
    ) {
        self.configStore = configStore
        self.bookshelfStore = bookshelfStore
        self.bookSourceStore = bookSourceStore
    }

    public var body: some View {
        List {
            Section {
                Button {
                    Task { await runBugSelfCheck() }
                } label: {
                    HStack {
                        Label("一键运行 Bug 与链路自检", systemImage: "stethoscope")
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        if isRunningSelfCheck {
                            ProgressView()
                        } else {
                            Image(systemName: "play.circle.fill")
                                .foregroundStyle(.orange)
                        }
                    }
                }
                .disabled(isRunningSelfCheck)

                ForEach(selfCheckReport) { item in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: item.passed ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(item.passed ? .green : .orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title)
                                .font(.caption.weight(.semibold))
                            Text(item.detail)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                Text("系统健康自检")
            }

            Section {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        filterPill(title: "全部级别", active: selectedLevel == nil) {
                            selectedLevel = nil
                            Task { await reloadLogs() }
                        }
                        ForEach(ReadDiagnosticsLogger.Level.allCases, id: \.self) { level in
                            filterPill(title: level.rawValue, active: selectedLevel == level) {
                                selectedLevel = level
                                Task { await reloadLogs() }
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        filterPill(title: "全部模块", active: selectedCategory == nil) {
                            selectedCategory = nil
                            Task { await reloadLogs() }
                        }
                        ForEach(ReadDiagnosticsLogger.Category.allCases, id: \.self) { cat in
                            filterPill(title: cat.rawValue, active: selectedCategory == cat) {
                                selectedCategory = cat
                                Task { await reloadLogs() }
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            } header: {
                Text("日志筛选 (\(entries.count) 条)")
            }

            Section("实时诊断日志") {
                if entries.isEmpty {
                    Text("当前筛选条件下暂无日志记录")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(entries) { entry in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(entry.level.rawValue)
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 2)
                                    .background(levelColor(entry.level), in: RoundedRectangle(cornerRadius: 4))
                                Text(entry.category.rawValue)
                                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text(entry.timestamp)
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(.tertiary)
                            }
                            Text(entry.message)
                                .font(.caption)
                                .foregroundStyle(.primary)
                                .textSelection(.enabled)
                            if let detail = entry.detail, !detail.isEmpty {
                                Text(detail)
                                    .font(.system(.caption2, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                        }
                        .padding(.vertical, 2)
                        .contextMenu {
                            Button {
                                UIPasteboard.general.string = entry.formatted
                                toastMessage = "已复制该条日志"
                            } label: {
                                Label("复制此条日志", systemImage: "doc.on.doc")
                            }
                        }
                    }
                }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("日志与 Bug 检测")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $keyword, prompt: "搜索错误关键词、接口路径或书源")
        .onChange(of: keyword) { _, _ in
            Task { await reloadLogs() }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        Task { await reloadLogs() }
                    } label: {
                        Label("刷新日志", systemImage: "arrow.clockwise")
                    }
                    Button {
                        Task {
                            let text = await ReadDiagnosticsLogger.shared.exportText()
                            UIPasteboard.general.string = text
                            toastMessage = "已复制全部诊断日志到剪贴板"
                        }
                    } label: {
                        Label("复制全部日志", systemImage: "doc.on.doc")
                    }
                    Button {
                        Task {
                            if let fileUrl = await ReadDiagnosticsLogger.shared.writeExportFile() {
                                GlassReadSharePresenter.present(fileURL: fileUrl)
                            }
                        }
                    } label: {
                        Label("导出 .txt 分享（微信/文件）", systemImage: "square.and.arrow.up")
                    }
                    Button(role: .destructive) {
                        Task {
                            await ReadDiagnosticsLogger.shared.clear()
                            await reloadLogs()
                            toastMessage = "已清空诊断日志"
                        }
                    } label: {
                        Label("清空日志", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .overlay(alignment: .bottom) {
            if !toastMessage.isEmpty {
                Text(toastMessage)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.black.opacity(0.8), in: Capsule())
                    .padding(.bottom, 16)
                    .task(id: toastMessage) {
                        try? await Task.sleep(for: .seconds(2))
                        toastMessage = ""
                    }
            }
        }
        .task {
            await reloadLogs()
        }
    }

    private func filterPill(title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption2.weight(active ? .semibold : .regular))
                .foregroundStyle(active ? .white : .primary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(active ? Color.orange : Color(.secondarySystemGroupedBackground), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func levelColor(_ level: ReadDiagnosticsLogger.Level) -> Color {
        switch level {
        case .debug: return .gray
        case .info: return .blue
        case .warn: return .orange
        case .error: return .red
        }
    }

    private func reloadLogs() async {
        entries = await ReadDiagnosticsLogger.shared.recentEntries(
            levelFilter: selectedLevel,
            categoryFilter: selectedCategory,
            keyword: keyword
        )
    }

    private func runBugSelfCheck() async {
        isRunningSelfCheck = true
        defer { isRunningSelfCheck = false }
        var items: [SelfCheckItem] = []

        // 1. 当前大灰狼线路健康检查
        let host = configStore.account.effectiveHost
        let health = await DahuilangClient.shared.healthCheck(host: host)
        items.append(SelfCheckItem(
            title: "当前聚合线路连通性",
            detail: health.healthy ? "\(host) 正常（\(health.latencyMs)ms）" : "\(host) 超时或不可达（建议一键测速优选线路）",
            passed: health.healthy
        ))

        // 2. 番茄账号登录态检查
        if configStore.account.isFanqieLoggedIn {
            let profile = await FanqieSyncService.shared.verifySession(
                sessionId: configStore.account.fanqieSessionId,
                host: host
            )
            items.append(SelfCheckItem(
                title: "番茄 Session 有效性",
                detail: profile.isValid ? "有效（\(profile.name)）" : "校验未通过，建议在「我的与同步」重新网页登录提取",
                passed: profile.isValid
            ))
        } else {
            items.append(SelfCheckItem(
                title: "番茄 Session 状态",
                detail: "未绑定番茄账号（仅使用本地/大灰狼书架）",
                passed: true
            ))
        }

        // 3. 书架数据完整性检查
        let emptyIdCount = bookshelfStore.entries.filter { $0.book.bookId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.count
        items.append(SelfCheckItem(
            title: "书架数据完整性",
            detail: emptyIdCount == 0
                ? "共 \(bookshelfStore.entries.count) 本书，书目元数据完整"
                : "发现 \(emptyIdCount) 本异常空 ID 书目，建议移出后重新同步",
            passed: emptyIdCount == 0
        ))

        // 4. 外部书源健康度
        let totalSources = bookSourceStore.sources.count
        let failedSources = bookSourceStore.sources.filter { $0.healthStatus == .failed }.count
        items.append(SelfCheckItem(
            title: "自定义 Legado 书源状态",
            detail: totalSources == 0
                ? "尚未导入外部书源（当前使用内置聚合源）"
                : "共 \(totalSources) 条（已启用 \(bookSourceStore.enabledSources.count) 条，失效 \(failedSources) 条）",
            passed: failedSources == 0
        ))

        // 5. 错误日志统计
        let counts = await ReadDiagnosticsLogger.shared.errorAndWarnCount()
        items.append(SelfCheckItem(
            title: "近期错误/警告日志",
            detail: "共 \(counts.total) 条日志（ERROR: \(counts.errors)，WARN: \(counts.warns)）",
            passed: counts.errors == 0
        ))

        selfCheckReport = items
        ReadLog.info(.ui, "完成系统 Bug 自检：通过 \(items.filter(\.passed).count)/\(items.count) 项")
        await reloadLogs()
    }
}
