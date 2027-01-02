import SwiftUI

/// 订阅中心（对标 Legado 规则订阅 RuleSub + RSS 资讯订阅 RssSource）
public struct SubscriptionCenterView: View {
    @ObservedObject public var subscriptionStore: SubscriptionStore
    @ObservedObject public var bookSourceStore: BookSourceStore

    @Environment(\.openURL) private var openURL
    @State private var selectedTab: Int = 0
    @State private var showAddSheet = false
    @State private var newName = ""
    @State private var newUrl = ""
    @State private var newKind: SubscriptionKind = .bookSourceRepo
    @State private var isSyncingAll = false
    @State private var syncingId: String?
    @State private var statusBanner = ""

    public init(subscriptionStore: SubscriptionStore, bookSourceStore: BookSourceStore) {
        self.subscriptionStore = subscriptionStore
        self.bookSourceStore = bookSourceStore
    }

    public var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $selectedTab) {
                Text("订阅管理 (\(subscriptionStore.subscriptions.count))").tag(0)
                Text("RSS 资讯 (\(subscriptionStore.rssArticles.count))").tag(1)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            if !statusBanner.isEmpty {
                HStack {
                    Text(statusBanner)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button { statusBanner = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 6)
            }

            if selectedTab == 0 {
                subscriptionListView
            } else {
                rssArticlesView
            }
        }
        .glassReadProgressiveTopEdgeFade(baseColor: Color(.systemBackground))
        .navigationTitle("订阅中心")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 12) {
                    Button {
                        Task { await syncAllSubscriptions() }
                    } label: {
                        if isSyncingAll {
                            ProgressView()
                        } else {
                            Image(systemName: "arrow.triangle.2.circlepath")
                        }
                    }
                    .disabled(isSyncingAll || subscriptionStore.subscriptions.isEmpty)

                    Button {
                        newName = ""
                        newUrl = ""
                        newKind = .bookSourceRepo
                        showAddSheet = true
                    } label: {
                        Image(systemName: "plus.circle.fill")
                    }
                }
            }
        }
        .sheet(isPresented: $showAddSheet) {
            addSubscriptionSheet
        }
    }

    @ViewBuilder
    private var subscriptionListView: some View {
        if subscriptionStore.subscriptions.isEmpty {
            VStack(spacing: 12) {
                Spacer()
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .font(.system(size: 44))
                    .foregroundStyle(.secondary)
                Text("暂无规则或 RSS 订阅")
                    .font(.headline)
                Text("参考开源阅读（Legado）订阅机制：支持添加「书源订阅」自动同步在线书源合集，也支持添加「RSS 资讯」订阅博客与书评动态。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)
                Button("添加第一个订阅") {
                    showAddSheet = true
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                Spacer()
            }
        } else {
            List {
                ForEach(subscriptionStore.subscriptions) { sub in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(sub.name)
                                .font(.subheadline.weight(.semibold))
                            Text(sub.kind.rawValue)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(sub.kind == .bookSourceRepo ? .orange : .blue)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(
                                    (sub.kind == .bookSourceRepo ? Color.orange : Color.blue).opacity(0.12),
                                    in: Capsule()
                                )
                            Spacer()
                            Button {
                                Task { await syncOne(sub) }
                            } label: {
                                if syncingId == sub.id {
                                    ProgressView()
                                        .controlSize(.small)
                                } else {
                                    Text("更新")
                                        .font(.caption.weight(.semibold))
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                            .disabled(syncingId != nil || isSyncingAll)
                        }
                        Text(sub.url)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Text(sub.lastStatusMessage)
                            .font(.caption2)
                            .foregroundStyle(sub.lastStatusMessage.contains("失败") ? .red : .secondary)
                    }
                    .padding(.vertical, 4)
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button(role: .destructive) {
                            subscriptionStore.removeSubscription(id: sub.id)
                        } label: {
                            Label("删除", systemImage: "trash")
                        }
                    }
                }
            }
            .listStyle(.plain)
        }
    }

    @ViewBuilder
    private var rssArticlesView: some View {
        if subscriptionStore.rssArticles.isEmpty {
            VStack(spacing: 12) {
                Spacer()
                Image(systemName: "newspaper")
                    .font(.system(size: 42))
                    .foregroundStyle(.secondary)
                Text("暂无 RSS 资讯内容")
                    .font(.headline)
                Text("在「订阅管理」中添加 RSS / Atom 链接并点击更新即可拉取最新文章。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)
                Spacer()
            }
        } else {
            List(subscriptionStore.rssArticles) { article in
                Button {
                    if let url = URL(string: article.link) {
                        openURL(url)
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(article.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                        if !article.summary.isEmpty {
                            Text(article.summary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        HStack {
                            Text(article.subscriptionName)
                                .font(.caption2)
                                .foregroundStyle(.orange)
                            Spacer()
                            if !article.pubDate.isEmpty {
                                Text(article.pubDate)
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .padding(.vertical, 3)
                }
                .buttonStyle(.plain)
            }
            .listStyle(.plain)
        }
    }

    private var addSubscriptionSheet: some View {
        NavigationStack {
            Form {
                Section("订阅类型") {
                    Picker("类型", selection: $newKind) {
                        ForEach(SubscriptionKind.allCases) { kind in
                            Text(kind.rawValue).tag(kind)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Section {
                    TextField("订阅名称（可留空自动提取域名）", text: $newName)
                    TextField(
                        newKind == .bookSourceRepo ? "书源 JSON 订阅链接 (https://...)" : "RSS / Atom XML 地址 (https://...)",
                        text: $newUrl
                    )
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                    Button {
                        if let clip = UIPasteboard.general.string {
                            newUrl = clip.trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                    } label: {
                        Label("从剪贴板粘贴地址", systemImage: "doc.on.clipboard")
                    }
                } header: {
                    Text("订阅配置")
                } footer: {
                    Text(newKind == .bookSourceRepo
                         ? "书源订阅支持 Legado 3.0 格式在线 JSON 合集链接，更新时自动按 bookSourceUrl 增量合并。"
                         : "RSS 订阅支持标准 RSS 2.0 与 Atom XML 源，更新后可在「RSS 资讯」标签下浏览。")
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("添加订阅")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { showAddSheet = false }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        subscriptionStore.addSubscription(name: newName, url: newUrl, kind: newKind)
                        showAddSheet = false
                        if let added = subscriptionStore.subscriptions.first {
                            Task { await syncOne(added) }
                        }
                    }
                    .fontWeight(.semibold)
                    .disabled(newUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") {
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }

    private func syncOne(_ sub: SourceSubscription) async {
        syncingId = sub.id
        defer { syncingId = nil }
        statusBanner = await subscriptionStore.syncSubscription(sub, bookSourceStore: bookSourceStore)
    }

    private func syncAllSubscriptions() async {
        isSyncingAll = true
        defer { isSyncingAll = false }
        statusBanner = await subscriptionStore.syncAll(bookSourceStore: bookSourceStore)
    }
}
