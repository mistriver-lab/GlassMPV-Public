import SwiftUI
import UIKit

public struct ReaderView: View {
    public let book: BookItem
    @ObservedObject public var bookshelfStore: BookshelfStore
    @ObservedObject public var settingsStore: ReaderSettingsStore
    @ObservedObject public var configStore: SourceConfigStore
    @ObservedObject private var downloadManager = OfflineDownloadManager.shared
    @ObservedObject private var ttsService = TTSPlayerService.shared

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var activeBook: BookItem
    @State private var chapters: [ChapterItem] = []
    @State private var currentChapterIndex: Int = 0
    @State private var currentPayload: ChapterContentPayload?
    @State private var chapterCache: [Int: ChapterContentPayload] = [:]
    @State private var cachedItemIds: Set<String> = []
    @State private var pages: [ReaderPageSlice] = []
    @State private var currentPageIndex: Int = 0
    @State private var viewportSize: CGSize = UIScreen.main.bounds.size

    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var showHUD = false
    @State private var showCatalog = false
    @State private var showAppearance = false
    @State private var showSourceSwitch = false
    @State private var showCacheMenu = false
    @State private var showTTSSettings = false
    @State private var activeCommentURL: URL?
    @State private var syncToast: String?
    @State private var cloudSyncTask: Task<Void, Never>?
    @State private var lastCloudSyncHint: String = ""

    public init(
        book: BookItem,
        bookshelfStore: BookshelfStore,
        settingsStore: ReaderSettingsStore,
        configStore: SourceConfigStore
    ) {
        self.book = book
        self.bookshelfStore = bookshelfStore
        self.settingsStore = settingsStore
        self.configStore = configStore
        self._activeBook = State(initialValue: book)
    }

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

                if ttsService.isActive && !showHUD {
                    ttsFloatingBar
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }

                if let prog = downloadManager.progress(for: activeBook), prog.isRunning {
                    VStack {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(.white)
                            Text(prog.statusText)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            Button("取消") {
                                downloadManager.cancelDownload(for: activeBook)
                            }
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.orange)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(.black.opacity(0.75), in: Capsule())
                        .padding(.top, showHUD ? 76 : 12)
                        Spacer()
                    }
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
        .onDisappear {
            cloudSyncTask?.cancel()
            flushCloudProgressSyncImmediately()
            ttsService.onChapterFinished = nil
            if ttsService.isActive {
                ttsService.stop()
            }
        }
        .onChange(of: settingsStore.settings) { _, _ in
            repaginatePreservingOffset()
        }
        .sheet(isPresented: $showCatalog) {
            ReaderCatalogSheet(
                bookTitle: activeBook.cleanDisplayName,
                chapters: chapters,
                currentChapterIndex: currentChapterIndex,
                cachedItemIds: cachedItemIds
            ) { targetIdx in
                Task { await switchChapter(to: targetIdx, startAtLastPage: false) }
            }
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showTTSSettings) {
            ReaderTTSSettingsSheet(ttsService: ttsService)
                .presentationDetents([.medium, .large])
        }
        .confirmationDialog("离线缓存 · \(activeBook.cleanDisplayName)", isPresented: $showCacheMenu, titleVisibility: .visible) {
            Button("缓存后续 50 章") {
                startOfflineDownload(maxCount: 50)
            }
            Button("缓存剩余全部章节") {
                startOfflineDownload(maxCount: nil)
            }
            if downloadManager.isDownloading(activeBook) {
                Button("取消当前下载", role: .destructive) {
                    downloadManager.cancelDownload(for: activeBook)
                }
            }
            Button("清理本书离线缓存", role: .destructive) {
                Task {
                    await OfflineChapterCache.shared.clearBook(source: activeBook.source, bookId: activeBook.bookId)
                    cachedItemIds = []
                    showToast("已清理本书离线缓存")
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("当前已缓存 \(cachedItemIds.count) 章（共 \(chapters.count) 章），已缓存章节支持断网阅读。")
        }
        .sheet(isPresented: $showAppearance) {
            ReaderAppearanceSheet(settingsStore: settingsStore)
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showSourceSwitch) {
            ReaderSourceSwitchSheet(
                currentBook: activeBook,
                configStore: configStore
            ) { candidate in
                Task { await switchBookSource(to: candidate) }
            }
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
                    Text(activeBook.cleanDisplayName)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    if chapters.indices.contains(currentChapterIndex) {
                        Text("\(activeBook.source) · \(chapters[currentChapterIndex].title)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if !lastCloudSyncHint.isEmpty {
                        Text(lastCloudSyncHint)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer()
                Button {
                    showCacheMenu = true
                } label: {
                    Label(downloadManager.isDownloading(activeBook) ? "缓存中" : "缓存", systemImage: "arrow.down.circle")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(Color.green.opacity(0.14), in: Capsule())
                        .foregroundStyle(.green)
                }
                Button {
                    showSourceSwitch = true
                } label: {
                    Label("换源", systemImage: "arrow.left.arrow.right")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(Color.accentColor.opacity(0.14), in: Capsule())
                        .foregroundStyle(Color.accentColor)
                }
                if activeBook.source == "番茄" {
                    Button {
                        jumpBackToFanqie()
                    } label: {
                        Label("番茄", systemImage: "arrow.up.forward.app")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                            .background(Color.orange.opacity(0.15), in: Capsule())
                            .foregroundStyle(.orange)
                    }
                }
                Button {
                    if bookshelfStore.isInShelf(activeBook) {
                        showToast("已在书架中")
                    } else {
                        bookshelfStore.addOrUpdateBook(activeBook)
                        let acc = configStore.account
                        if acc.experimentalFanqieWriteBack && acc.isFanqieLoggedIn && activeBook.source == "番茄" {
                            let bookId = activeBook.bookId
                            let sid = acc.fanqieSessionId
                            let fullCookie = acc.effectiveFanqieCookie
                            Task {
                                let res = await FanqieSyncService.shared.addToBookshelf(
                                    bookId: bookId,
                                    sessionId: sid,
                                    fullCookie: fullCookie
                                )
                                showToast(res.succeeded ? "已加入本地与番茄书架" : "已加入本地书架（\(res.statusSummary)）")
                            }
                        } else {
                            showToast("已加入书架")
                        }
                    }
                } label: {
                    Image(systemName: bookshelfStore.isInShelf(activeBook) ? "bookmark.fill" : "bookmark")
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
                        icon: ttsService.isActive ? "headphones.circle.fill" : "headphones",
                        label: ttsService.isActive ? "听书中" : "听书"
                    ) {
                        toggleTTSReading()
                    }
                    Spacer()
                    hudBottomButton(
                        icon: settingsStore.settings.theme.isDark ? "sun.max" : "moon",
                        label: settingsStore.settings.theme.isDark ? "日间" : "夜间"
                    ) {
                        settingsStore.toggleNightMode()
                    }
                    Spacer()
                    hudBottomButton(icon: "textformat.size", label: "排版") {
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
                .padding(.horizontal, 8)
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 18)
            .background(.ultraThinMaterial)
        }
    }

    private var ttsFloatingBar: some View {
        VStack {
            Spacer()
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "waveform")
                        .font(.caption)
                        .foregroundStyle(Color.accentColor)
                    Text(ttsService.currentSnippet.isEmpty ? "听书准备中..." : ttsService.currentSnippet)
                        .font(.caption)
                        .lineLimit(1)
                        .foregroundStyle(.primary)
                    Spacer()
                    Text("\(ttsService.currentSegmentIndex + 1)/\(max(1, ttsService.totalSegments))")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                if !ttsService.statusMessage.isEmpty {
                    Text(ttsService.statusMessage)
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                HStack(spacing: 16) {
                    Button {
                        ttsService.previousSegment()
                    } label: {
                        Image(systemName: "backward.fill")
                    }

                    Button {
                        ttsService.togglePlayPause()
                    } label: {
                        Image(systemName: ttsService.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                            .font(.title2)
                    }

                    Button {
                        ttsService.nextSegment()
                    } label: {
                        Image(systemName: "forward.fill")
                    }

                    Spacer()

                    Button {
                        showTTSSettings = true
                    } label: {
                        Label(ttsService.formattedRemainingTimer, systemImage: "timer")
                            .font(.caption.weight(.medium))
                    }

                    Button {
                        showTTSSettings = true
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                    }

                    Button {
                        ttsService.stop()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .shadow(color: .black.opacity(0.12), radius: 8, y: 4)
            .padding(.horizontal, 14)
            .padding(.bottom, 16)
        }
    }

    private func toggleTTSReading() {
        if ttsService.isActive {
            ttsService.stop()
            showToast("已退出听书")
            return
        }
        guard let payload = currentPayload else {
            showToast("章节尚未加载完成")
            return
        }
        ttsService.onChapterFinished = {
            Task { @MainActor in
                let nextIdx = currentChapterIndex + 1
                if chapters.indices.contains(nextIdx) {
                    await switchChapter(to: nextIdx, startAtLastPage: false)
                    if let nextPayload = currentPayload, ttsService.isActive {
                        ttsService.start(
                            bookTitle: activeBook.cleanDisplayName,
                            chapterTitle: nextPayload.title,
                            paragraphs: nextPayload.paragraphs,
                            startIndex: 0
                        )
                    }
                } else {
                    ttsService.stop()
                    showToast("全书已朗读完毕")
                }
            }
        }
        showHUD = false
        ttsService.start(
            bookTitle: activeBook.cleanDisplayName,
            chapterTitle: payload.title,
            paragraphs: payload.paragraphs,
            startIndex: 0
        )
    }

    private func startOfflineDownload(maxCount: Int?) {
        guard !chapters.isEmpty else {
            showToast("请先等待目录加载完成")
            return
        }
        downloadManager.startDownload(
            book: activeBook,
            chapters: chapters,
            fromIndex: currentChapterIndex,
            maxCount: maxCount,
            account: configStore.account,
            showParagraphComments: settingsStore.settings.showParagraphComments,
            showChapterReview: settingsStore.settings.showChapterReview
        ) { cachedId in
            cachedItemIds.insert(cachedId)
        }
        showToast(maxCount == nil ? "已开始缓存剩余全本章节" : "已开始缓存后续 \(maxCount!) 章")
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
        let savedEntry = bookshelfStore.entry(for: activeBook)
        let savedChapter = savedEntry?.chapterIndex ?? 0
        let savedItemId = savedEntry?.chapterItemId ?? ""
        let savedTitle = savedEntry?.chapterTitle ?? ""
        let savedOffset = savedEntry?.charOffset ?? 0

        do {
            let acc = configStore.account
            let (list, usedHost) = try await DahuilangClient.shared.fetchCatalog(
                bookId: activeBook.bookId,
                source: activeBook.source,
                tab: activeBook.tab,
                host: acc.effectiveHost,
                token: acc.qtToken,
                deviceId: acc.deviceId
            )
            if usedHost != acc.currentHost {
                configStore.updateHost(usedHost)
            }
            chapters = list
            await OfflineChapterCache.shared.saveCatalog(list, source: activeBook.source, bookId: activeBook.bookId)
            cachedItemIds = await OfflineChapterCache.shared.cachedItemIds(
                source: activeBook.source,
                bookId: activeBook.bookId,
                candidates: list
            )
            guard !chapters.isEmpty else {
                errorMessage = "未获取到章节目录，请检查网络或尝试点击右上角「换源」"
                isLoading = false
                return
            }
            let targetIndex = ChapterLocator.resolveInitialChapterIndex(
                chapters: chapters,
                savedItemId: savedItemId,
                savedTitle: savedTitle,
                savedIndex: savedChapter
            )
            await loadChapter(at: targetIndex, targetCharOffset: savedOffset, startAtLastPage: false)
        } catch {
            if let offlineCatalog = await OfflineChapterCache.shared.loadCatalog(source: activeBook.source, bookId: activeBook.bookId),
               !offlineCatalog.isEmpty {
                chapters = offlineCatalog
                cachedItemIds = await OfflineChapterCache.shared.cachedItemIds(
                    source: activeBook.source,
                    bookId: activeBook.bookId,
                    candidates: offlineCatalog
                )
                let targetIndex = ChapterLocator.resolveInitialChapterIndex(
                    chapters: offlineCatalog,
                    savedItemId: savedItemId,
                    savedTitle: savedTitle,
                    savedIndex: savedChapter
                )
                showToast("网络不可用，已切至本地离线目录")
                await loadChapter(at: targetIndex, targetCharOffset: savedOffset, startAtLastPage: false)
            } else {
                errorMessage = error.localizedDescription
                isLoading = false
            }
        }
    }

    private func switchBookSource(to newBook: BookItem) async {
        let oldBook = activeBook
        let oldTitle = chapters.indices.contains(currentChapterIndex) ? chapters[currentChapterIndex].title : ""
        let oldIndex = currentChapterIndex

        isLoading = true
        errorMessage = nil
        showHUD = false

        do {
            let acc = configStore.account
            let (newChapters, usedHost) = try await DahuilangClient.shared.fetchCatalog(
                bookId: newBook.bookId,
                source: newBook.source,
                tab: newBook.tab,
                host: acc.effectiveHost,
                token: acc.qtToken,
                deviceId: acc.deviceId
            )
            if usedHost != acc.currentHost {
                configStore.updateHost(usedHost)
            }
            guard !newChapters.isEmpty else {
                isLoading = false
                showToast("目标书源「\(newBook.source)」暂无目录")
                return
            }
            let targetIndex = ChapterLocator.resolveInitialChapterIndex(
                chapters: newChapters,
                savedItemId: "",
                savedTitle: oldTitle,
                savedIndex: oldIndex
            )
            activeBook = newBook
            chapters = newChapters
            chapterCache.removeAll()
            let targetChapter = newChapters[targetIndex]
            bookshelfStore.switchBookSource(
                from: oldBook,
                to: newBook,
                chapterIndex: targetIndex,
                chapterItemId: targetChapter.itemId,
                chapterTitle: targetChapter.title,
                totalChapters: newChapters.count
            )
            await loadChapter(at: targetIndex, targetCharOffset: 0, startAtLastPage: false)
            showToast("已切换至「\(newBook.source)」· \(targetChapter.title)")
        } catch {
            isLoading = false
            showToast("换源失败：\(error.localizedDescription)")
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
            } else if let diskCached = await OfflineChapterCache.shared.loadChapter(
                source: activeBook.source,
                bookId: activeBook.bookId,
                itemId: chapter.itemId
            ) {
                chapterCache[index] = diskCached
                cachedItemIds.insert(chapter.itemId)
                payload = diskCached
            } else {
                let acc = configStore.account
                let (fetched, usedHost) = try await DahuilangClient.shared.fetchChapterContent(
                    bookId: activeBook.bookId,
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
                cachedItemIds.insert(chapter.itemId)
                await OfflineChapterCache.shared.saveChapter(fetched, source: activeBook.source, bookId: activeBook.bookId)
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
            let bookSource = activeBook.source
            let bookId = activeBook.bookId
            Task {
                if let diskCached = await OfflineChapterCache.shared.loadChapter(
                    source: bookSource,
                    bookId: bookId,
                    itemId: chapter.itemId
                ) {
                    chapterCache[idx] = diskCached
                    cachedItemIds.insert(chapter.itemId)
                    return
                }
                if let (fetched, _) = try? await DahuilangClient.shared.fetchChapterContent(
                    bookId: bookId,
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
                    cachedItemIds.insert(chapter.itemId)
                    await OfflineChapterCache.shared.saveChapter(fetched, source: bookSource, bookId: bookId)
                }
            }
        }
    }

    private func persistReadingProgress() {
        guard chapters.indices.contains(currentChapterIndex) else { return }
        let chapter = chapters[currentChapterIndex]
        let offset = pages.indices.contains(currentPageIndex) ? pages[currentPageIndex].charLocation : 0
        bookshelfStore.updateProgress(
            book: activeBook,
            chapterIndex: currentChapterIndex,
            chapterItemId: chapter.itemId,
            chapterTitle: chapter.title,
            charOffset: offset,
            totalChapters: chapters.count
        )
        scheduleCloudProgressSync(
            book: activeBook,
            chapterIndex: currentChapterIndex,
            chapter: chapter,
            offset: offset,
            totalChapters: chapters.count
        )
    }

    private func scheduleCloudProgressSync(
        book targetBook: BookItem,
        chapterIndex: Int,
        chapter: ChapterItem,
        offset: Int,
        totalChapters: Int
    ) {
        cloudSyncTask?.cancel()
        let acc = configStore.account
        guard (acc.autoSyncDahuilangShelf && acc.isDahuilangLoggedIn)
            || (acc.experimentalFanqieWriteBack && acc.isFanqieLoggedIn && targetBook.source == "番茄") else {
            return
        }
        cloudSyncTask = Task {
            try? await Task.sleep(for: .milliseconds(2500))
            guard !Task.isCancelled else { return }
            await executeCloudProgressSync(
                book: targetBook,
                chapterIndex: chapterIndex,
                chapter: chapter,
                offset: offset,
                totalChapters: totalChapters,
                account: acc
            )
        }
    }

    private func flushCloudProgressSyncImmediately() {
        guard chapters.indices.contains(currentChapterIndex) else { return }
        let chapter = chapters[currentChapterIndex]
        let offset = pages.indices.contains(currentPageIndex) ? pages[currentPageIndex].charLocation : 0
        let targetBook = activeBook
        let idx = currentChapterIndex
        let total = chapters.count
        let acc = configStore.account
        guard (acc.autoSyncDahuilangShelf && acc.isDahuilangLoggedIn)
            || (acc.experimentalFanqieWriteBack && acc.isFanqieLoggedIn && targetBook.source == "番茄") else {
            return
        }
        Task {
            await executeCloudProgressSync(
                book: targetBook,
                chapterIndex: idx,
                chapter: chapter,
                offset: offset,
                totalChapters: total,
                account: acc
            )
        }
    }

    private func executeCloudProgressSync(
        book targetBook: BookItem,
        chapterIndex: Int,
        chapter: ChapterItem,
        offset: Int,
        totalChapters: Int,
        account acc: AccountState
    ) async {
        var hints: [String] = []
        if acc.autoSyncDahuilangShelf && acc.isDahuilangLoggedIn {
            let res = await DahuilangClient.shared.syncBookToDahuilangShelf(
                book: targetBook,
                chapterIndex: chapterIndex,
                chapterItemId: chapter.itemId,
                chapterTitle: chapter.title,
                charOffset: offset,
                totalChapters: totalChapters,
                host: acc.effectiveHost,
                token: acc.qtToken,
                deviceId: acc.deviceId
            )
            hints.append(res.succeeded ? "云端已同步" : res.summary)
        }
        if acc.experimentalFanqieWriteBack && acc.isFanqieLoggedIn && targetBook.source == "番茄" {
            let res = await FanqieSyncService.shared.attemptWriteBackProgress(
                bookId: targetBook.bookId,
                itemId: chapter.itemId,
                chapterIndex: chapterIndex,
                sessionId: acc.fanqieSessionId,
                fullCookie: acc.effectiveFanqieCookie
            )
            if res.succeeded {
                hints.append("番茄已回写")
            } else if hints.isEmpty {
                hints.append("已本地+iCloud保存")
            }
        }
        if !hints.isEmpty {
            lastCloudSyncHint = hints.joined(separator: " · ")
        }
    }

    private func jumpBackToFanqie() {
        let itemId = chapters.indices.contains(currentChapterIndex) ? chapters[currentChapterIndex].itemId : nil
        let urls = FanqieSyncService.fanqieDeepLinkURLs(bookId: activeBook.bookId, itemId: itemId)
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

public struct ReaderSourceSwitchSheet: View {
    public let currentBook: BookItem
    @ObservedObject public var configStore: SourceConfigStore
    public let onSelectCandidate: (BookItem) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var candidates: [BookItem] = []
    @State private var isLoading = true
    @State private var errorMessage: String?

    public var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("正在搜索「\(currentBook.cleanDisplayName)」的可用书源...")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let errorMessage, candidates.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "arrow.triangle.2.circlepath.circle")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                        Text(errorMessage)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                        Button("重新搜索") {
                            Task { await loadCandidates() }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(candidates) { item in
                        let isCurrent = item.id == currentBook.id
                        Button {
                            dismiss()
                            if !isCurrent {
                                onSelectCandidate(item)
                            }
                        } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        Text(item.source)
                                            .font(.caption.weight(.bold))
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 2)
                                            .background(isCurrent ? Color.green : Color.orange, in: Capsule())
                                        Text(item.cleanDisplayName)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                    }
                                    Text(item.author.isEmpty ? "佚名" : item.author)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    if !item.lastChapterTitle.isEmpty {
                                        Text("最新：\(item.lastChapterTitle)")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer()
                                if isCurrent {
                                    Text("当前源")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.green)
                                } else {
                                    Image(systemName: "chevron.right")
                                        .font(.caption)
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                        .buttonStyle(.plain)
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("切换书源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("刷新") {
                        Task { await loadCandidates() }
                    }
                    .disabled(isLoading)
                }
            }
            .task {
                await loadCandidates()
            }
        }
    }

    private func loadCandidates() async {
        isLoading = true
        errorMessage = nil
        do {
            let acc = configStore.account
            let (found, usedHost) = try await DahuilangClient.shared.search(
                keyword: currentBook.cleanDisplayName,
                source: "全部",
                tab: currentBook.tab,
                page: 1,
                host: acc.effectiveHost,
                token: acc.qtToken,
                deviceId: acc.deviceId
            )
            if usedHost != acc.currentHost {
                configStore.updateHost(usedHost)
            }
            let targetName = ChapterLocator.normalizeTitle(currentBook.cleanDisplayName)
            let sorted = found.sorted { lhs, rhs in
                let lhsExact = ChapterLocator.normalizeTitle(lhs.cleanDisplayName) == targetName
                let rhsExact = ChapterLocator.normalizeTitle(rhs.cleanDisplayName) == targetName
                if lhsExact != rhsExact { return lhsExact }
                let lhsAuthor = !currentBook.author.isEmpty && lhs.author == currentBook.author
                let rhsAuthor = !currentBook.author.isEmpty && rhs.author == currentBook.author
                if lhsAuthor != rhsAuthor { return lhsAuthor }
                return lhs.source < rhs.source
            }
            candidates = sorted
            if sorted.isEmpty {
                errorMessage = "暂未搜索到其他书源的同名书籍"
            }
        } catch {
            errorMessage = "搜索书源失败：\(error.localizedDescription)"
        }
        isLoading = false
    }
}
