import SwiftUI

public struct BookDetailView: View {
    public let book: BookItem
    @ObservedObject public var bookshelfStore: BookshelfStore
    @ObservedObject public var settingsStore: ReaderSettingsStore
    @ObservedObject public var configStore: SourceConfigStore

    @Environment(\.openURL) private var openURL
    @State private var detailedBook: BookItem?
    @State private var showReader = false
    @State private var syncFeedback: String?
    @Namespace private var detailBookNamespace

    private var activeBook: BookItem { detailedBook ?? book }
    private var detailTransitionID: String { "detail::\(book.id)" }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                heroHeader
                metadataBar
                abstractSection
                if activeBook.source == "番茄" || bookshelfStore.entry(for: activeBook)?.isFromFanqie == true {
                    fanqieActionCard
                }
            }
            .padding(18)
        }
        .background(GlassReadPalette.pageBackground)
        .glassReadProgressiveTopEdgeFade()
        .navigationTitle("书籍详情")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            bottomActionBar
        }
        .task {
            await loadFullDetail()
        }
        .navigationDestination(isPresented: $showReader) {
            ReaderView(
                book: activeBook,
                bookshelfStore: bookshelfStore,
                settingsStore: settingsStore,
                configStore: configStore
            )
            .toolbar(.hidden, for: .navigationBar)
            .toolbar(.hidden, for: .tabBar)
            .navigationTransition(.zoom(sourceID: detailTransitionID, in: detailBookNamespace))
        }
    }

    private var heroHeader: some View {
        HStack(alignment: .top, spacing: 16) {
            BookCoverView(
                urlString: activeBook.coverUrl,
                title: activeBook.cleanDisplayName,
                width: 102,
                height: 138,
                score: activeBook.score
            )
            .matchedTransitionSource(id: detailTransitionID, in: detailBookNamespace)
            VStack(alignment: .leading, spacing: 8) {
                Text(activeBook.cleanDisplayName)
                    .font(.title3.weight(.bold))
                Text(activeBook.author)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                FlowTagRow(tags: activeBook.tagList + [activeBook.source])

                if !activeBook.lastChapterTitle.isEmpty {
                    Text("最新：\(activeBook.lastChapterTitle)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        }
    }

    private var metadataBar: some View {
        HStack {
            metaColumn(value: activeBook.score.isEmpty ? "—" : activeBook.score, label: "评分")
            Divider().frame(height: 28)
            metaColumn(value: activeBook.wordCount.isEmpty ? "—" : activeBook.wordCount, label: "字数")
            Divider().frame(height: 28)
            metaColumn(value: activeBook.status.isEmpty ? "连载/完结" : activeBook.status, label: "状态")
        }
        .padding(.vertical, 12)
        .glassCard(cornerRadius: 16, padding: 0)
    }

    private func metaColumn(value: String, label: String) -> some View {
        VStack(spacing: 4) {
            Text(value)
                .font(.subheadline.weight(.bold))
                .lineLimit(1)
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private var abstractSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("作品简介")
                .font(.headline)
            Text(activeBook.abstract.isEmpty ? "暂无简介" : activeBook.abstract)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineSpacing(6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(cornerRadius: 16, padding: 16)
    }

    private var fanqieActionCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("番茄进度互通", systemImage: "arrow.triangle.2.circlepath.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.orange)
                Spacer()
                Button("转回番茄打开") {
                    openInFanqie()
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.bordered)
                .tint(.orange)
            }
            if let entry = bookshelfStore.entry(for: activeBook), !entry.chapterTitle.isEmpty {
                Text("当前进度：\(entry.chapterTitle)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let syncFeedback {
                Text(syncFeedback)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .glassCard(cornerRadius: 16, padding: 14)
    }

    private var bottomActionBar: some View {
        HStack(spacing: 12) {
            let inShelf = bookshelfStore.isInShelf(activeBook)
            Button {
                if inShelf {
                    bookshelfStore.removeBook(activeBook)
                    syncFanqieBookshelf(add: false)
                } else {
                    bookshelfStore.addOrUpdateBook(activeBook)
                    syncFanqieBookshelf(add: true)
                }
            } label: {
                Label(inShelf ? "已在书架" : "加入书架", systemImage: inShelf ? "checkmark" : "plus")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 46)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
            }
            .buttonStyle(.plain)

            Button {
                showReader = true
            } label: {
                let entry = bookshelfStore.entry(for: activeBook)
                Text(entry != nil && (entry?.chapterIndex ?? 0) > 0 ? "继续阅读" : "立即阅读")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 46)
                    .background(GlassReadPalette.heroGradient, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial)
    }

    private func loadFullDetail() async {
        let acc = configStore.account
        if let (fetched, usedHost) = try? await DahuilangClient.shared.fetchBookDetail(
            bookId: book.bookId,
            source: book.source,
            tab: book.tab,
            host: acc.effectiveHost,
            token: acc.qtToken,
            deviceId: acc.deviceId
        ) {
            if usedHost != acc.currentHost {
                configStore.updateHost(usedHost)
            }
            detailedBook = fetched
        }
    }

    private func syncFanqieBookshelf(add: Bool) {
        let acc = configStore.account
        guard acc.experimentalFanqieWriteBack,
              acc.isFanqieLoggedIn,
              activeBook.source == "番茄" else {
            return
        }
        let bookId = activeBook.bookId
        let sid = acc.fanqieSessionId
        let fullCookie = acc.effectiveFanqieCookie
        Task {
            let res: FanqieWriteBackResult
            if add {
                res = await FanqieSyncService.shared.addToBookshelf(
                    bookId: bookId,
                    sessionId: sid,
                    fullCookie: fullCookie
                )
            } else {
                res = await FanqieSyncService.shared.removeFromBookshelf(
                    bookId: bookId,
                    sessionId: sid,
                    fullCookie: fullCookie
                )
            }
            syncFeedback = res.statusSummary
        }
    }

    private func openInFanqie() {
        let itemId = bookshelfStore.entry(for: activeBook)?.chapterItemId
        let urls = FanqieSyncService.fanqieDeepLinkURLs(bookId: activeBook.bookId, itemId: itemId?.isEmpty == false ? itemId : nil)
        for url in urls {
            if url.scheme == "dragon1967", UIApplication.shared.canOpenURL(url) {
                openURL(url)
                syncFeedback = "已唤起番茄小说 App"
                return
            }
        }
        if let webUrl = urls.first(where: { $0.scheme == "https" }) {
            openURL(webUrl)
            syncFeedback = "未检测到番茄 App，已在浏览器打开番茄对应页面"
        }
    }
}

private struct FlowTagRow: View {
    let tags: [String]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(tags.filter { !$0.isEmpty }, id: \.self) { tag in
                    Text(tag)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color(.secondarySystemGroupedBackground), in: Capsule())
                }
            }
        }
    }
}
