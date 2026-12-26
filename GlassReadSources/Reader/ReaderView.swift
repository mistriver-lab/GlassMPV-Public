import SwiftUI
import UIKit

public struct ReaderView: View {
    public let book: BookItem
    @ObservedObject public var bookshelfStore: BookshelfStore
    @ObservedObject public var settingsStore: ReaderSettingsStore
    @ObservedObject public var configStore: SourceConfigStore

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var chapters: [ChapterItem] = []
    @State private var currentChapterIndex: Int = 0
    @State private var currentPayload: ChapterContentPayload?
    @State private var chapterCache: [Int: ChapterContentPayload] = [:]
    @State private var pages: [ReaderPageSlice] = []
    @State private var currentPageIndex: Int = 0
    @State private var viewportSize: CGSize = UIScreen.main.bounds.size

    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var showHUD = false
    @State private var showCatalog = false
    @State private var showAppearance = false
    @State private var activeCommentURL: URL?
    @State private var syncToast: String?

    public var body: some View {
        GeometryReader { geo in
            ZStack {
                settingsStore.settings.theme.backgroundColor
                    .ignoresSafeArea()

                if isLoading && pages.isEmpty {
                    VStack(spacing: 12) {
                        ProgressView()
                            .tint(settingsStore.settings.theme.accentColor)
                        Text("正在加载章节...")
                            .font(.subheadline)
                            .foregroundStyle(settingsStore.settings.theme.secondaryColor)
                    }
                } else if let errorMessage, pages.isEmpty {
                    VStack(spacing: 14) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.largeTitle)
                            .foregroundStyle(.orange)
                        Text(errorMessage)
                            .font(.subheadline)
                            .foregroundStyle(settingsStore.settings.theme.textColor)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 28)
                        Button("重试加载") {
                            Task { await loadInitial() }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                } else if settingsStore.settings.pageTurnMode == .scroll {
                    scrollModeReader
                } else {
                    PageTurnContainerView(
                        pages: pages,
                        currentPageIndex: currentPageIndex,
                        settings: settingsStore.settings,
                        onPageChanged: { newIdx in
                            currentPageIndex = newIdx
                            persistReadingProgress()
                        },
                        onRequestNextChapter: {
                            Task { await switchChapter(to: currentChapterIndex + 1, startAtLastPage: false) }
                        },
                        onRequestPrevChapter: {
                            Task { await switchChapter(to: currentChapterIndex - 1, startAtLastPage: true) }
                        },
                        onToggleHUD: {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                showHUD.toggle()
                            }
                        },
                        onOpenCommentURL: { url in
                            activeCommentURL = url
                        }
                    )
                    .ignoresSafeArea()
                }

                if showHUD {
                    hudOverlay
                        .transition(.opacity)
                }

                if let syncToast {
                    VStack {
                        Spacer()
                        Text(syncToast)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(.black.opacity(0.78), in: Capsule())
                            .padding(.bottom, 96)
                    }
                    .transition(.opacity)
                }
            }
            .onAppear {
                viewportSize = geo.size
            }
            .onChange(of: geo.size) { _, newSize in
                guard abs(newSize.width - viewportSize.width) > 4 || abs(newSize.height - viewportSize.height) > 4 else { return }
                viewportSize = newSize
                repaginatePreservingOffset()
            }
        }
        .statusBarHidden(!showHUD)
        .preferredColorScheme(settingsStore.settings.theme.isDark ? .dark : .light)
        .task {
            await loadInitial()
        }
        .onChange(of: settingsStore.settings) { _, _ in
            repaginatePreservingOffset()
        }
        .sheet(isPresented: $showCatalog) {
            ReaderCatalogSheet(
                bookTitle: book.cleanDisplayName,
                chapters: chapters,
                currentChapterIndex: currentChapterIndex
            ) { targetIdx in
                Task { await switchChapter(to: targetIdx, startAtLastPage: false) }
            }
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showAppearance) {
            ReaderAppearanceSheet(settingsStore: settingsStore)
                .presentationDetents([.medium, .large])
        }
        .sheet(item: $activeCommentURL) { url in
            CommentWebSheet(url: url, title: "段评 / 本章说")
                .presentationDetents([.medium, .large])
        }
    }

    private var scrollModeReader: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: settingsStore.settings.paragraphSpacing) {
                if let payload = currentPayload {
                    Text(payload.title)
                        .font(.system(size: settingsStore.settings.fontSize + 5, weight: .semibold))
                        .foregroundStyle(settingsStore.settings.theme.textColor)
                        .padding(.bottom, 8)

                    ForEach(payload.paragraphs) { block in
                        VStack(alignment: .leading, spacing: 6) {
                            Text((settingsStore.settings.firstLineIndent ? "　　" : "") + block.text)
                                .font(.system(size: settingsStore.settings.fontSize))
                                .lineSpacing(settingsStore.settings.lineSpacing)
                                .foregroundStyle(settingsStore.settings.theme.textColor)

                            if settingsStore.settings.showParagraphComments, block.commentCount > 0,
                               let urlStr = block.commentUrl, let url = URL(string: urlStr) {
                                Button {
                                    activeCommentURL = url
                                } label: {
                                    Label("\(block.commentCount) 条段评", systemImage: "bubble.right")
                                        .font(.caption)
                                        .foregroundStyle(settingsStore.settings.theme.accentColor)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    HStack(spacing: 14) {
                        Button("上一章") {
                            Task { await switchChapter(to: currentChapterIndex - 1, startAtLastPage: false) }
                        }
                        .disabled(currentChapterIndex <= 0)

                        Spacer()

                        if let reviewStr = payload.chapterReviewUrl, let url = URL(string: reviewStr) {
                            Button("本章说") { activeCommentURL = url }
                        }

                        Spacer()

                        Button("下一章") {
                            Task { await switchChapter(to: currentChapterIndex + 1, startAtLastPage: false) }
                        }
                        .disabled(currentChapterIndex + 1 >= chapters.count)
                    }
                    .buttonStyle(.bordered)
                    .padding(.top, 24)
                }
            }
            .padding(.horizontal, settingsStore.settings.horizontalMargin)
            .padding(.vertical, 32)
        }
        .onTapGesture {
            withAnimation(.easeInOut(duration: 0.2)) { showHUD.toggle() }
        }
    }

    private var hudOverlay: some View {
        VStack(spacing: 0) {
            // Top bar (WeRead translucent style)
            HStack(spacing: 14) {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.left")
                        .font(.title3.weight(.semibold))
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(book.cleanDisplayName)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    if chapters.indices.contains(currentChapterIndex) {
                        Text(chapters[currentChapterIndex].title)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer()
                Button {
                    jumpBackToFanqie()
                } label: {
                    Label("转回番茄", systemImage: "arrow.up.forward.app")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.orange.opacity(0.15), in: Capsule())
                        .foregroundStyle(.orange)
                }
                Button {
                    if bookshelfStore.isInShelf(book) {
                        showToast("已在书架中")
                    } else {
                        bookshelfStore.addOrUpdateBook(book)
                        showToast("已加入书架")
                    }
                } label: {
                    Image(systemName: bookshelfStore.isInShelf(book) ? "bookmark.fill" : "bookmark")
                        .font(.body)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(.ultraThinMaterial)

            Spacer()

            // Bottom bar
            VStack(spacing: 14) {
                if !chapters.isEmpty {
                    HStack(spacing: 12) {
                        Button("上一章") {
                            Task { await switchChapter(to: currentChapterIndex - 1, startAtLastPage: false) }
                        }
                        .font(.caption.weight(.medium))
                        .disabled(currentChapterIndex <= 0)

                        Slider(
                            value: Binding(
                                get: { Double(currentChapterIndex) },
                                set: { newVal in
                                    let idx = Int(newVal.rounded())
                                    if idx != currentChapterIndex {
                                        Task { await switchChapter(to: idx, startAtLastPage: false) }
                                    }
                                }
                            ),
                            in: 0...Double(max(1, chapters.count - 1)),
                            step: 1
                        )

                        Button("下一章") {
                            Task { await switchChapter(to: currentChapterIndex + 1, startAtLastPage: false) }
                        }
                        .font(.caption.weight(.medium))
                        .disabled(currentChapterIndex + 1 >= chapters.count)
                    }
                }

                HStack {
                    hudBottomButton(icon: "list.bullet", label: "目录") {
                        showCatalog = true
                    }
                    Spacer()
                    hudBottomButton(
                        icon: settingsStore.settings.theme.isDark ? "sun.max" : "moon",
                        label: settingsStore.settings.theme.isDark ? "日间" : "夜间"
                    ) {
                        settingsStore.toggleNightMode()
                    }
                    Spacer()
                    hudBottomButton(icon: "textformat.size", label: "排版翻页") {
                        showAppearance = true
                    }
                    Spacer()
                    hudBottomButton(icon: "bubble.left.and.bubble.right", label: "本章说") {
                        if let str = currentPayload?.chapterReviewUrl, let url = URL(string: str) {
                            activeCommentURL = url
                        } else {
                            showToast("当前章节暂无本章说")
                        }
                    }
                }
                .padding(.horizontal, 12)
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 18)
            .background(.ultraThinMaterial)
        }
    }

    private func hudBottomButton(icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.title3)
                Text(label)
                    .font(.caption2)
            }
            .foregroundStyle(.primary)
            .frame(minWidth: 58)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Loading & Sync

    private func loadInitial() async {
        isLoading = true
        errorMessage = nil
        let savedEntry = bookshelfStore.entry(for: book)
        let savedChapter = savedEntry?.chapterIndex ?? 0
        let savedOffset = savedEntry?.charOffset ?? 0

        do {
            let acc = configStore.account
            let (list, usedHost) = try await DahuilangClient.shared.fetchCatalog(
                bookId: book.bookId,
                source: book.source,
                tab: book.tab,
                host: acc.effectiveHost,
                token: acc.qtToken,
                deviceId: acc.deviceId
            )
            if usedHost != acc.currentHost {
                configStore.updateHost(usedHost)
            }
            chapters = list
            guard !chapters.isEmpty else {
                errorMessage = "未获取到章节目录，请检查网络或书源登录状态"
                isLoading = false
                return
            }
            let targetIndex = min(max(0, savedChapter), chapters.count - 1)
            await loadChapter(at: targetIndex, targetCharOffset: savedOffset, startAtLastPage: false)
        } catch {
            errorMessage = error.localizedDescription
            isLoading = false
        }
    }

    private func switchChapter(to targetIndex: Int, startAtLastPage: Bool) async {
        guard chapters.indices.contains(targetIndex) else {
            showToast(targetIndex < 0 ? "已经是第一章了" : "已经是最后一章了")
            return
        }
        var resolved = targetIndex
        if chapters[resolved].isVolume {
            let step = targetIndex >= currentChapterIndex ? 1 : -1
            while chapters.indices.contains(resolved) && chapters[resolved].isVolume {
                resolved += step
            }
        }
        guard chapters.indices.contains(resolved) else { return }
        await loadChapter(at: resolved, targetCharOffset: 0, startAtLastPage: startAtLastPage)
    }

    private func loadChapter(at index: Int, targetCharOffset: Int, startAtLastPage: Bool) async {
        isLoading = true
        errorMessage = nil
        currentChapterIndex = index
        let chapter = chapters[index]

        do {
            let payload: ChapterContentPayload
            if let cached = chapterCache[index] {
                payload = cached
            } else {
                let acc = configStore.account
                let (fetched, usedHost) = try await DahuilangClient.shared.fetchChapterContent(
                    bookId: book.bookId,
                    itemId: chapter.itemId,
                    title: chapter.title,
                    source: chapter.source,
                    tab: chapter.tab,
                    enableReview: settingsStore.settings.showParagraphComments,
                    includeChapterReview: settingsStore.settings.showChapterReview,
                    fanqieSessionId: acc.fanqieSessionId,
                    host: acc.effectiveHost,
                    token: acc.qtToken,
                    deviceId: acc.deviceId
                )
                if usedHost != acc.currentHost {
                    configStore.updateHost(usedHost)
                }
                chapterCache[index] = fetched
                payload = fetched
            }

            currentPayload = payload
            let paginated = TextPaginationEngine.paginate(
                payload: payload,
                chapterIndex: index,
                viewportSize: viewportSize,
                settings: settingsStore.settings
            )
            pages = paginated
            if startAtLastPage {
                currentPageIndex = max(0, paginated.count - 1)
            } else if targetCharOffset > 0 {
                currentPageIndex = TextPaginationEngine.pageIndex(forCharOffset: targetCharOffset, in: paginated)
            } else {
                currentPageIndex = 0
            }
            isLoading = false
            persistReadingProgress()
            prefetchAdjacentChapters(around: index)
        } catch {
            errorMessage = error.localizedDescription
            isLoading = false
        }
    }

    private func repaginatePreservingOffset() {
        guard let payload = currentPayload else { return }
        let oldOffset = pages.indices.contains(currentPageIndex) ? pages[currentPageIndex].charLocation : 0
        let newPages = TextPaginationEngine.paginate(
            payload: payload,
            chapterIndex: currentChapterIndex,
            viewportSize: viewportSize,
            settings: settingsStore.settings
        )
        pages = newPages
        currentPageIndex = TextPaginationEngine.pageIndex(forCharOffset: oldOffset, in: newPages)
    }

    private func prefetchAdjacentChapters(around index: Int) {
        let targets = [index + 1, index - 1].filter { chapters.indices.contains($0) && chapterCache[$0] == nil && !chapters[$0].isVolume }
        let acc = configStore.account
        let showPara = settingsStore.settings.showParagraphComments
        let showRev = settingsStore.settings.showChapterReview
        for idx in targets {
            let chapter = chapters[idx]
            Task {
                if let (fetched, _) = try? await DahuilangClient.shared.fetchChapterContent(
                    bookId: book.bookId,
                    itemId: chapter.itemId,
                    title: chapter.title,
                    source: chapter.source,
                    tab: chapter.tab,
                    enableReview: showPara,
                    includeChapterReview: showRev,
                    fanqieSessionId: acc.fanqieSessionId,
                    host: acc.effectiveHost,
                    token: acc.qtToken,
                    deviceId: acc.deviceId
                ) {
                    chapterCache[idx] = fetched
                }
            }
        }
    }

    private func persistReadingProgress() {
        guard chapters.indices.contains(currentChapterIndex) else { return }
        let chapter = chapters[currentChapterIndex]
        let offset = pages.indices.contains(currentPageIndex) ? pages[currentPageIndex].charLocation : 0
        bookshelfStore.updateProgress(
            book: book,
            chapterIndex: currentChapterIndex,
            chapterItemId: chapter.itemId,
            chapterTitle: chapter.title,
            charOffset: offset,
            totalChapters: chapters.count
        )
        let acc = configStore.account
        if acc.autoSyncDahuilangShelf && acc.isDahuilangLoggedIn {
            Task {
                await DahuilangClient.shared.syncBookToDahuilangShelf(
                    book: book,
                    chapterItemId: chapter.itemId,
                    chapterTitle: chapter.title,
                    host: acc.effectiveHost,
                    token: acc.qtToken,
                    deviceId: acc.deviceId
                )
            }
        }
        if acc.experimentalFanqieWriteBack && acc.isFanqieLoggedIn && book.source == "番茄" {
            Task {
                _ = await FanqieSyncService.shared.attemptWriteBackProgress(
                    bookId: book.bookId,
                    itemId: chapter.itemId,
                    sessionId: acc.fanqieSessionId
                )
            }
        }
    }

    private func jumpBackToFanqie() {
        let itemId = chapters.indices.contains(currentChapterIndex) ? chapters[currentChapterIndex].itemId : nil
        let urls = FanqieSyncService.fanqieDeepLinkURLs(bookId: book.bookId, itemId: itemId)
        for url in urls {
            if url.scheme == "dragon1967", UIApplication.shared.canOpenURL(url) {
                openURL(url)
                return
            }
        }
        if let webFallback = urls.first(where: { $0.scheme == "https" }) {
            openURL(webFallback)
        }
    }

    private func showToast(_ message: String) {
        withAnimation { syncToast = message }
        Task {
            try? await Task.sleep(for: .seconds(2.0))
            withAnimation { syncToast = nil }
        }
    }
}

extension URL: @retroactive Identifiable {
    public var id: String { absoluteString }
}
