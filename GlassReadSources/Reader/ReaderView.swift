import SwiftUI
import UIKit

public enum ReaderHUDMetrics {
    public static func clampedChapterIndex(_ raw: Double, totalChapters: Int) -> Int {
        guard totalChapters > 0 else { return 0 }
        return min(max(0, Int(raw.rounded())), totalChapters - 1)
    }

    public static func progressPercent(chapterIndex: Int, totalChapters: Int) -> Int {
        guard totalChapters > 0 else { return 0 }
        let clamped = min(max(0, chapterIndex), totalChapters - 1)
        return Int(round(Double(clamped + 1) / Double(totalChapters) * 100.0))
    }

    public static func compactSubtitle(source: String, chapterTitle: String?, syncHint: String) -> String {
        var parts: [String] = []
        if let title = chapterTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            parts.append(title)
        }
        if !syncHint.isEmpty {
            parts.append(syncHint)
        } else if !source.isEmpty {
            parts.append(source)
        }
        return parts.joined(separator: " · ")
    }

    public static func chapterWordCountAndMinutes(payload: ChapterContentPayload?) -> (words: Int, minutes: Int) {
        guard let payload else { return (0, 0) }
        let words = payload.paragraphs.reduce(0) { acc, block in
            acc + block.text.trimmingCharacters(in: .whitespacesAndNewlines).count
        }
        guard words > 0 else { return (0, 0) }
        let mins = max(1, Int(ceil(Double(words) / 450.0)))
        return (words, mins)
    }
}

public struct ReaderView: View {
    public let book: BookItem
    @ObservedObject public var bookshelfStore: BookshelfStore
    @ObservedObject public var settingsStore: ReaderSettingsStore
    @ObservedObject public var configStore: SourceConfigStore
    @ObservedObject private var downloadManager = OfflineDownloadManager.shared
    @ObservedObject private var ttsService = TTSPlayerService.shared
    @ObservedObject private var bookmarkStore = ReaderBookmarkStore.shared
    @ObservedObject private var highlightStore = ReaderHighlightStore.shared

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.colorScheme) private var systemColorScheme

    @State private var activeBook: BookItem
    @State private var chapters: [ChapterItem] = []
    @State private var currentChapterIndex: Int = 0
    @State private var currentPayload: ChapterContentPayload?
    @State private var chapterCache: [Int: ChapterContentPayload] = [:]
    @State private var purifiedScrollCache: [Int: ChapterContentPayload] = [:]
    @State private var chapterPagesCache: [Int: [ReaderPageSlice]] = [:]
    @State private var cachedItemIds: Set<String> = []
    @State private var pages: [ReaderPageSlice] = []
    @State private var currentPageIndex: Int = 0
    @State private var paginationRevision: UUID = UUID()
    @State private var viewportSize: CGSize = (UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)?.screen.bounds.size ?? CGSize(width: 393, height: 852)
    @State private var safeAreaInsets: EdgeInsets = EdgeInsets()
    @State private var scrollChapterIndices: [Int] = []
    @State private var loadingScrollChapters: Set<Int> = []
    @State private var scrollVisibleCharOffset: Int = 0
    @State private var scrollPendingRestoreParagraphID: String?
    @State private var isSwitchingChapter = false
    @State private var savedSystemBrightness: CGFloat?

    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var interactionState = ReaderInteractionState()
    @State private var syncToast: String?
    @State private var cloudSyncTask: Task<Void, Never>?
    @State private var adjacentRepaginateTask: Task<Void, Never>?
    @State private var eyeRestTask: Task<Void, Never>?
    @State private var readingDurationTask: Task<Void, Never>?
    @State private var sessionStartedAt: Date = Date()
    @State private var lastDurationFlushedAt: Date = Date()
    @State private var showEyeRestBanner = false
    @State private var volumeTurner = VolumeButtonPageTurner()
    @State private var lastCloudSyncHint: String = ""
    @State private var scrubbingChapterIndex: Double?

    // Programmatic animated turn trigger (volume button / auto-reading)
    @State private var programmaticTurnToken: UUID = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
    @State private var programmaticTurnDelta: Int = 0

    // Long-press selection, highlight & note editor
    @State private var activeSelection: ReaderTextSelectionPayload?
    @State private var showNoteEditorSheet: Bool = false
    @State private var draftNoteText: String = ""
    @State private var draftNoteColor: ReaderHighlightColor = .amber

    // Auto-reading state
    @State private var isAutoReading: Bool = false
    @State private var isAutoReadPaused: Bool = false
    @State private var autoReadProgress: Double = 0.0
    @State private var autoReadTask: Task<Void, Never>?
    @State private var autoScrollAnchorTick: Int = 0

    // TTS active paragraph tracking
    @State private var currentParagraphRanges: [ReaderParagraphCharRange] = []
    @State private var currentTitleCharRange: NSRange = NSRange(location: 0, length: 0)
    @State private var activeTTSSpeakingRange: NSRange?

    private func sheetBinding(for sheet: ReaderModalSheet) -> Binding<Bool> {
        Binding(
            get: { interactionState.activeSheet == sheet },
            set: { isPresented in
                if isPresented {
                    interactionState.presentSheet(sheet)
                } else if interactionState.activeSheet == sheet {
                    interactionState.dismissSheet()
                }
            }
        )
    }

    private var commentURLBinding: Binding<URL?> {
        Binding(
            get: {
                if case .comment(let url) = interactionState.activeSheet {
                    return url
                }
                return nil
            },
            set: { newURL in
                if let newURL {
                    interactionState.presentSheet(.comment(newURL))
                } else if case .comment = interactionState.activeSheet {
                    interactionState.dismissSheet()
                }
            }
        )
    }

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
                        .scrollDisabled(!interactionState.allowsPageInteraction)
                        .allowsHitTesting(interactionState.allowsPageInteraction)
                } else {
                    let currentChapterItemId = chapters.indices.contains(currentChapterIndex) ? chapters[currentChapterIndex].itemId : ""
                    let activeHighlights = highlightStore.highlights(
                        for: activeBook,
                        chapterItemId: currentChapterItemId,
                        chapterIndex: currentChapterIndex
                    )
                    PageTurnContainerView(
                        pages: pages,
                        currentPageIndex: currentPageIndex,
                        paginationRevision: paginationRevision,
                        prevChapterLastPage: prevChapterLastPage,
                        nextChapterFirstPage: nextChapterFirstPage,
                        settings: settingsStore.settings,
                        isInteractionLocked: !interactionState.allowsPageInteraction,
                        chapterHighlights: activeHighlights,
                        activeSpeakingRange: activeTTSSpeakingRange,
                        programmaticTurnToken: programmaticTurnToken,
                        programmaticTurnDelta: programmaticTurnDelta,
                        onPageChanged: { newIdx in
                            currentPageIndex = newIdx
                            activeSelection = nil
                            persistReadingProgress()
                        },
                        onRequestNextChapter: {
                            activeSelection = nil
                            Task {
                                if let nextIdx = ReaderChapterWindowNavigator.nextReadableIndex(after: currentChapterIndex, in: chapters) {
                                    await switchChapter(to: nextIdx, startAtLastPage: false)
                                } else {
                                    stopAutoReading()
                                    showToast("已经是最后一章了")
                                }
                            }
                        },
                        onRequestPrevChapter: {
                            activeSelection = nil
                            Task {
                                if let prevIdx = ReaderChapterWindowNavigator.previousReadableIndex(before: currentChapterIndex, in: chapters) {
                                    await switchChapter(to: prevIdx, startAtLastPage: true)
                                } else {
                                    showToast("已经是第一章了")
                                }
                            }
                        },
                        onToggleHUD: {
                            if activeSelection != nil {
                                withAnimation(.easeOut(duration: 0.16)) { activeSelection = nil }
                                return
                            }
                            withAnimation(.snappy(duration: 0.26, extraBounce: 0.0)) {
                                interactionState.toggleMenuFromBody()
                            }
                        },
                        onOpenCommentURL: { url in
                            guard interactionState.allowsPageInteraction else { return }
                            interactionState.presentSheet(.comment(url))
                        },
                        onLongPressSelection: { selection in
                            guard interactionState.allowsPageInteraction else { return }
                            GlassHaptics.light()
                            withAnimation(.snappy(duration: 0.2)) {
                                activeSelection = selection
                            }
                        }
                    )
                    .ignoresSafeArea()
                    .allowsHitTesting(interactionState.allowsPageInteraction)
                }

                if isAutoReading && settingsStore.settings.pageTurnMode != .scroll {
                    VStack {
                        GeometryReader { barGeo in
                            ZStack(alignment: .leading) {
                                Rectangle().fill(settingsStore.settings.theme.secondaryColor.opacity(0.15))
                                Rectangle()
                                    .fill(GlassReadPalette.accent.opacity(0.85))
                                    .frame(width: max(0, barGeo.size.width * min(1, max(0, autoReadProgress))))
                            }
                        }
                        .frame(height: 2.5)
                        Spacer()
                    }
                    .ignoresSafeArea(edges: .horizontal)
                    .allowsHitTesting(false)
                    .zIndex(12)
                }

                if let selection = activeSelection {
                    selectionActionOverlay(selection)
                        .zIndex(19)
                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                }

                if isAutoReading && interactionState.allowsPageInteraction && !ttsService.isActive {
                    autoReadFloatingBar
                        .zIndex(16)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }

                if settingsStore.settings.warmFilterOverlayOpacity > 0 {
                    Color(red: 1.0, green: 0.72, blue: 0.34)
                        .opacity(settingsStore.settings.warmFilterOverlayOpacity)
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                        .zIndex(10)
                }

                if settingsStore.settings.extraLowLightDimOpacity > 0 {
                    Color.black.opacity(settingsStore.settings.extraLowLightDimOpacity)
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                        .zIndex(11)
                }

                if showEyeRestBanner {
                    VStack {
                        HStack(spacing: 10) {
                            Image(systemName: "eye.circle.fill")
                                .foregroundStyle(GlassReadPalette.emerald)
                            Text("已连续阅读 \(settingsStore.settings.eyeRestReminderMinutes) 分钟，远眺 20 秒护眼")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Button("切听书") {
                                withAnimation { showEyeRestBanner = false }
                                if !ttsService.isActive { toggleTTSReading() }
                                restartEyeRestTimer()
                            }
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(GlassReadPalette.accent)
                            .fixedSize(horizontal: true, vertical: false)
                            Button("知道了") {
                                withAnimation { showEyeRestBanner = false }
                                restartEyeRestTimer()
                            }
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: true, vertical: false)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .glassEffect(.regular, in: .capsule)
                        .frame(maxWidth: 640)
                        .padding(.horizontal, 16)
                        .padding(.top, 12)
                        Spacer()
                    }
                    .zIndex(25)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }

                // Persistent interruptible top/bottom Liquid Glass HUD with full backdrop touch/swipe lock
                hudOverlay
                    .zIndex(15)

                if interactionState.showsAppearanceDock {
                    ZStack(alignment: .bottom) {
                        readerOverlayDismissBackdrop
                        ReaderAppearanceDock(
                            settingsStore: settingsStore,
                            bottomSafeArea: geo.safeAreaInsets.bottom,
                            onOpenMoreSettings: {
                                withAnimation(.snappy(duration: 0.24, extraBounce: 0.0)) {
                                    interactionState.openMoreSettingsSheet()
                                }
                            },
                            onClose: {
                                withAnimation(.snappy(duration: 0.24, extraBounce: 0.0)) {
                                    interactionState.dismissOverlayToReading()
                                }
                            }
                        )
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    .ignoresSafeArea(edges: .bottom)
                    .zIndex(20)
                }

                if interactionState.showsTTSFloatingBar(isTTSActive: ttsService.isActive) {
                    ttsFloatingBar
                        .zIndex(16)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }

                if let prog = downloadManager.progress(for: activeBook), prog.isRunning {
                    VStack {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(GlassReadPalette.emerald)
                            Text(prog.statusText)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Button("取消") {
                                downloadManager.cancelDownload(for: activeBook)
                            }
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(GlassReadPalette.accent)
                            .fixedSize(horizontal: true, vertical: false)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .glassEffect(.regular, in: .capsule)
                        .padding(.top, interactionState.showsMainMenu ? 104 : 12)
                        Spacer()
                    }
                    .zIndex(18)
                }

                if let syncToast {
                    VStack {
                        Spacer()
                        Text(syncToast)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 9)
                            .glassEffect(.regular, in: .capsule)
                            .padding(.bottom, interactionState.showsMainMenu ? 156 : 88)
                    }
                    .zIndex(22)
                    .allowsHitTesting(false)
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
                }
            }
            .onAppear {
                updateGeometry(size: geo.size, insets: geo.safeAreaInsets)
                syncThemeWithSystemAppearanceIfNeeded()
                applyReaderDisplayEnvironment()
                configureVolumeButtonPageTurner()
                restartEyeRestTimer()
                startReadingDurationTracker()
                ReaderDynamicFontDownloader.shared.ensureFontAvailableIfNeeded(for: settingsStore.settings.fontStyle)
                if ttsService.isActive && ttsService.activeBook?.id == activeBook.id {
                    bindTTSCallbacks()
                }
            }
            .onChange(of: systemColorScheme) { _, _ in
                syncThemeWithSystemAppearanceIfNeeded()
            }
            .onChange(of: ttsService.isActive) { _, active in
                configureVolumeButtonPageTurner()
                if !active {
                    activeTTSSpeakingRange = nil
                } else {
                    stopAutoReading()
                }
            }
            .onChange(of: interactionState) { _, newState in
                if !newState.showsMainMenu {
                    scrubbingChapterIndex = nil
                }
                if !newState.allowsPageInteraction {
                    activeSelection = nil
                }
                configureVolumeButtonPageTurner()
            }
            .onReceive(NotificationCenter.default.publisher(for: ReaderDynamicFontDownloader.didFinishDownloadingNotification)) { _ in
                repaginatePreservingOffset()
            }
            .onChange(of: geo.size) { _, newSize in
                updateGeometry(size: newSize, insets: geo.safeAreaInsets)
            }
            .onChange(of: geo.safeAreaInsets) { _, newInsets in
                updateGeometry(size: geo.size, insets: newInsets)
            }
        }
        .statusBarHidden(!interactionState.showsStatusBar)
        .animation(.easeInOut(duration: 0.22), value: interactionState.showsStatusBar)
        .persistentSystemOverlays(interactionState.hidesSystemHomeIndicator ? .hidden : .automatic)
        .preferredColorScheme(settingsStore.settings.theme.isDark ? .dark : .light)
        .background(
            ReaderNavigationEdgePopEnabler(isEnabled: interactionState.allowsInteractiveEdgeDismiss)
                .frame(width: 0, height: 0)
        )
        .task {
            await loadInitial()
        }
        .onDisappear {
            restoreReaderDisplayEnvironment()
            volumeTurner.stop()
            stopAutoReading()
            flushReadingDuration()
            readingDurationTask?.cancel()
            eyeRestTask?.cancel()
            adjacentRepaginateTask?.cancel()
            cloudSyncTask?.cancel()
            bookshelfStore.flushPendingPersistence()
            flushCloudProgressSyncImmediately()
            ttsService.onSegmentChanged = nil
            // Keep TTS playing in the background when user exits to bookshelf (controllable via shelf mini-bar).
        }
        .onChange(of: settingsStore.settings) { oldVal, newVal in
            if newVal.followSystemAppearance && oldVal.followSystemAppearance != newVal.followSystemAppearance {
                syncThemeWithSystemAppearanceIfNeeded()
            }
            applyReaderDisplayEnvironment()
            configureVolumeButtonPageTurner()
            if oldVal.eyeRestReminderMinutes != newVal.eyeRestReminderMinutes {
                restartEyeRestTimer()
            }
            if oldVal.purifyContentEnabled != newVal.purifyContentEnabled
                || oldVal.traditionalChineseEnabled != newVal.traditionalChineseEnabled {
                purifiedScrollCache.removeAll()
            }
            if oldVal.pageTurnMode != .scroll && newVal.pageTurnMode == .scroll {
                ensureScrollStreamSeeded(around: currentChapterIndex)
            }
            // Only repaginate when layout/geometry/content-affecting settings actually changed.
            // Dragging brightness, OLED dimming, warm filter, or changing theme colors costs 0 repagination.
            if oldVal.paginationSignature != newVal.paginationSignature {
                repaginatePreservingOffset()
            }
        }
        .sheet(isPresented: sheetBinding(for: .catalog)) {
            ReaderCatalogSheet(
                bookTitle: activeBook.cleanDisplayName,
                bookSource: activeBook.source,
                bookId: activeBook.bookId,
                chapters: chapters,
                currentChapterIndex: currentChapterIndex,
                cachedItemIds: cachedItemIds,
                bookmarks: bookmarkStore.bookmarks(for: activeBook),
                highlights: highlightStore.highlights(for: activeBook),
                onSelectChapter: { targetIdx in
                    interactionState.finishNavigationToReading()
                    Task { await switchChapter(to: targetIdx, startAtLastPage: false) }
                },
                onSelectBookmark: { bm in
                    interactionState.finishNavigationToReading()
                    Task {
                        let resolved = ChapterLocator.resolveInitialChapterIndex(
                            chapters: chapters,
                            savedItemId: bm.chapterItemId,
                            savedTitle: bm.chapterTitle,
                            savedIndex: bm.chapterIndex
                        )
                        await loadChapter(at: resolved, targetCharOffset: bm.charOffset, startAtLastPage: false)
                    }
                },
                onDeleteBookmark: { bm in
                    bookmarkStore.remove(bm)
                },
                onSelectHighlight: { hl in
                    interactionState.finishNavigationToReading()
                    Task {
                        let resolved = ChapterLocator.resolveInitialChapterIndex(
                            chapters: chapters,
                            savedItemId: hl.chapterItemId,
                            savedTitle: hl.chapterTitle,
                            savedIndex: hl.chapterIndex
                        )
                        await loadChapter(at: resolved, targetCharOffset: hl.charStart, startAtLastPage: false)
                    }
                },
                onDeleteHighlight: { hl in
                    highlightStore.remove(hl)
                },
                onSelectSearchHit: { hit in
                    interactionState.finishNavigationToReading()
                    Task {
                        await loadChapter(at: hit.chapterIndex, targetCharOffset: hit.charOffset, startAtLastPage: false)
                    }
                }
            )
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showNoteEditorSheet) {
            noteEditorSheetView
                .presentationDetents([.medium])
        }
        .sheet(isPresented: sheetBinding(for: .moreSettings)) {
            ReaderMoreSettingsSheet(settingsStore: settingsStore)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        }
        .sheet(isPresented: sheetBinding(for: .ttsSettings)) {
            ReaderTTSSettingsSheet(ttsService: ttsService)
                .presentationDetents([.medium, .large])
        }
        .confirmationDialog("缓存与刷新 · \(activeBook.cleanDisplayName)", isPresented: sheetBinding(for: .cacheMenu), titleVisibility: .visible) {
            Button("刷新本章（击穿脏缓存重拉）") {
                Task { await forceRefreshCurrentChapter() }
            }
            Button("永久离线后续 50 章") {
                startOfflineDownload(maxCount: 50)
            }
            Button("永久离线剩余全部章节") {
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
            Text("当前已缓存 \(cachedItemIds.count) 章（共 \(chapters.count) 章）。永久离线存放在系统保护目录，断网可直读；若遇乱码或空章可点「刷新本章」。")
        }
        .sheet(isPresented: sheetBinding(for: .sourceSwitch)) {
            ReaderSourceSwitchSheet(
                currentBook: activeBook,
                configStore: configStore
            ) { candidate in
                Task { await switchBookSource(to: candidate) }
            }
            .presentationDetents([.medium, .large])
        }
        .sheet(item: commentURLBinding) { url in
            CommentWebSheet(url: url, title: "段评 / 本章说")
                .presentationDetents([.medium, .large])
        }
    }

    private var scrollModeReader: some View {
        let clampedSize = ReaderSettings.clampedFontSize(settingsStore.settings.fontSize)
        let titleFont = Font(settingsStore.settings.fontStyle.uiFont(size: clampedSize + 5, weight: .semibold))
        let bodyFont = Font(settingsStore.settings.fontStyle.uiFont(size: clampedSize, weight: .regular))
        let renderedIndices = scrollChapterIndices.isEmpty ? [currentChapterIndex] : scrollChapterIndices
        let currentTitle = chapters.indices.contains(currentChapterIndex) ? chapters[currentChapterIndex].title : activeBook.cleanDisplayName
        let overallPct = ReaderHUDMetrics.progressPercent(chapterIndex: currentChapterIndex, totalChapters: chapters.count)
        let stats = ReaderHUDMetrics.chapterWordCountAndMinutes(payload: currentPayload)

        return ZStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if let firstIdx = renderedIndices.first,
                           let prevIdx = ReaderChapterWindowNavigator.previousReadableIndex(before: firstIdx, in: chapters) {
                            Button {
                                Task { await prependPreviousScrollChapter(prevIdx) }
                            } label: {
                                HStack(spacing: 6) {
                                    if loadingScrollChapters.contains(prevIdx) {
                                        ProgressView().controlSize(.mini)
                                    } else {
                                        Image(systemName: "arrow.up.circle")
                                    }
                                    Text("加载上一章 · \(chapters[prevIdx].title)")
                                        .lineLimit(1)
                                }
                                .font(.caption.weight(.medium))
                                .foregroundStyle(settingsStore.settings.theme.secondaryColor)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                            }
                            .buttonStyle(.plain)
                            .disabled(loadingScrollChapters.contains(prevIdx))
                        }

                        ForEach(renderedIndices, id: \.self) { chIdx in
                            scrollChapterSection(
                                chapterIndex: chIdx,
                                titleFont: titleFont,
                                bodyFont: bodyFont,
                                clampedSize: clampedSize
                            )
                        }

                        if let lastIdx = renderedIndices.last {
                            if let nextIdx = ReaderChapterWindowNavigator.nextReadableIndex(after: lastIdx, in: chapters) {
                                HStack(spacing: 8) {
                                    ProgressView()
                                        .controlSize(.small)
                                        .tint(settingsStore.settings.theme.accentColor)
                                    Text("正在无缝加载下一章：\(chapters[nextIdx].title)")
                                        .font(.caption)
                                        .foregroundStyle(settingsStore.settings.theme.secondaryColor)
                                        .lineLimit(1)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 28)
                                .onAppear {
                                    Task { await appendNextScrollChapterIfNeeded(after: lastIdx) }
                                }
                            } else {
                                Text("— 已读完全书最新章节 —")
                                    .font(.caption)
                                    .foregroundStyle(settingsStore.settings.theme.secondaryColor)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 36)
                            }
                        }
                    }
                    .padding(.horizontal, settingsStore.settings.horizontalMargin)
                    .padding(.top, 34)
                    .padding(.bottom, 54)
                }
                .onChange(of: scrollPendingRestoreParagraphID) { _, targetID in
                    guard let targetID else { return }
                    DispatchQueue.main.async {
                        proxy.scrollTo(targetID, anchor: .top)
                        scrollPendingRestoreParagraphID = nil
                    }
                }
                .onChange(of: autoScrollAnchorTick) { _, _ in
                    guard isAutoReading, !isAutoReadPaused, settingsStore.settings.pageTurnMode == .scroll else { return }
                    if let nextID = nextScrollParagraphAnchorID() {
                        withAnimation(.linear(duration: 1.4)) {
                            proxy.scrollTo(nextID, anchor: .center)
                        }
                    }
                }
            }
            .simultaneousGesture(
                SpatialTapGesture()
                    .onEnded { value in
                        guard interactionState.allowsPageInteraction else { return }
                        guard ReaderInteractionState.shouldToggleMenuForScrollTap(at: value.location, in: viewportSize) else {
                            return
                        }
                        withAnimation(.snappy(duration: 0.26, extraBounce: 0.0)) {
                            interactionState.toggleMenuFromBody()
                        }
                    }
            )

            // Lightweight sticky header & footer for scroll mode (matches paginated chrome)
            VStack(spacing: 0) {
                HStack {
                    Text(currentTitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(settingsStore.settings.theme.secondaryColor)
                        .lineLimit(1)
                    Spacer()
                    if stats.words > 0 {
                        Text("\(stats.words)字 · 约\(stats.minutes)分")
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(settingsStore.settings.theme.secondaryColor.opacity(0.85))
                    }
                }
                .padding(.horizontal, settingsStore.settings.horizontalMargin)
                .padding(.vertical, 4)
                .background(settingsStore.settings.theme.backgroundColor.opacity(0.92))

                Spacer()

                HStack {
                    Text(chapters.isEmpty ? "" : "第 \(currentChapterIndex + 1)/\(chapters.count) 章 · 全书 \(overallPct)%")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(settingsStore.settings.theme.secondaryColor)
                    Spacer()
                    Text(Date.now.formatted(date: .omitted, time: .shortened))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(settingsStore.settings.theme.secondaryColor)
                }
                .padding(.horizontal, settingsStore.settings.horizontalMargin)
                .padding(.vertical, 4)
                .background(settingsStore.settings.theme.backgroundColor.opacity(0.92))
            }
            .allowsHitTesting(false)
        }
    }

    private func purifiedPayloadForScroll(chapterIndex chIdx: Int, rawPayload: ChapterContentPayload) -> ChapterContentPayload {
        if let cached = purifiedScrollCache[chIdx] {
            return cached
        }
        return ReaderContentPurifier.purify(
            payload: rawPayload,
            purifyEnabled: settingsStore.settings.purifyContentEnabled,
            traditionalChinese: settingsStore.settings.traditionalChineseEnabled
        )
    }

    @ViewBuilder
    private func scrollChapterSection(
        chapterIndex chIdx: Int,
        titleFont: Font,
        bodyFont: Font,
        clampedSize: CGFloat
    ) -> some View {
        if let rawPayload = chapterCache[chIdx] ?? (chIdx == currentChapterIndex ? currentPayload : nil) {
            let payload = purifiedPayloadForScroll(chapterIndex: chIdx, rawPayload: rawPayload)
            VStack(alignment: .leading, spacing: settingsStore.settings.paragraphSpacing) {
                Text(payload.title)
                    .font(titleFont)
                    .foregroundStyle(settingsStore.settings.theme.textColor)
                    .padding(.top, 16)
                    .padding(.bottom, 6)
                    .id("scroll-\(chIdx)-title")
                    .onAppear {
                        if purifiedScrollCache[chIdx] == nil {
                            purifiedScrollCache[chIdx] = payload
                        }
                        markScrollChapterActive(chIdx, payload: payload)
                    }

                ForEach(Array(payload.paragraphs.enumerated()), id: \.offset) { pIdx, block in
                    let paraID = "scroll-\(chIdx)-p-\(pIdx)"
                    VStack(alignment: .leading, spacing: 6) {
                        if !block.text.isEmpty {
                            Text((settingsStore.settings.firstLineIndent ? "　　" : "") + block.text)
                                .font(bodyFont)
                                .lineSpacing(settingsStore.settings.lineSpacing)
                                .foregroundStyle(settingsStore.settings.theme.textColor)
                                .textSelection(.enabled)
                                .contextMenu {
                                    Button {
                                        UIPasteboard.general.string = block.text
                                        showToast("已复制段落")
                                    } label: {
                                        Label("复制段落", systemImage: "doc.on.doc")
                                    }
                                    Button {
                                        let offset = approxCharOffsetForScrollParagraph(pIdx, in: payload)
                                        let itemId = chapters.indices.contains(chIdx) ? chapters[chIdx].itemId : ""
                                        _ = highlightStore.addHighlight(
                                            book: activeBook,
                                            chapterIndex: chIdx,
                                            chapterItemId: itemId,
                                            chapterTitle: payload.title,
                                            charStart: offset,
                                            charLength: block.text.utf16.count,
                                            excerpt: block.text,
                                            color: .amber
                                        )
                                        showToast("已划线收藏")
                                    } label: {
                                        Label("划线收藏", systemImage: "highlighter")
                                    }
                                    Button {
                                        startTTSFromParagraphIndex(pIdx, payload: payload)
                                    } label: {
                                        Label("从此段开始听书", systemImage: "headphones")
                                    }
                                }
                                .onAppear {
                                    if chIdx == currentChapterIndex {
                                        scrollVisibleCharOffset = approxCharOffsetForScrollParagraph(pIdx, in: payload)
                                    }
                                }
                        }

                        if settingsStore.settings.showParagraphComments, block.commentCount > 0,
                           let urlStr = block.commentUrl, let url = URL(string: urlStr) {
                            Button {
                                guard interactionState.allowsPageInteraction else { return }
                                interactionState.presentSheet(.comment(url))
                            } label: {
                                Label("\(block.commentCount) 条段评", systemImage: "bubble.right")
                                    .font(.caption)
                                    .foregroundStyle(settingsStore.settings.theme.accentColor)
                            }
                            .buttonStyle(.plain)
                        }

                        if settingsStore.settings.showParagraphComments,
                           let godText = block.godNoteText, !godText.isEmpty {
                            Text("「神评」\(godText)")
                                .font(.system(size: max(13, clampedSize - 4)))
                                .foregroundStyle(settingsStore.settings.theme.secondaryColor)
                        }
                    }
                    .id(paraID)
                }

                if settingsStore.settings.showChapterReview,
                   let reviewStr = payload.chapterReviewUrl,
                   let url = URL(string: reviewStr) {
                    HStack {
                        Spacer()
                        Button {
                            guard interactionState.allowsPageInteraction else { return }
                            interactionState.presentSheet(.comment(url))
                        } label: {
                            Label("查看本章说 · 参与书友讨论", systemImage: "bubble.left.and.bubble.right")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(settingsStore.settings.theme.accentColor)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 9)
                                .background(settingsStore.settings.theme.accentColor.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        Spacer()
                    }
                    .padding(.top, 10)
                }

                HStack(spacing: 10) {
                    Rectangle()
                        .fill(settingsStore.settings.theme.secondaryColor.opacity(0.22))
                        .frame(height: 0.6)
                    Text("本章完")
                        .font(.caption2)
                        .foregroundStyle(settingsStore.settings.theme.secondaryColor.opacity(0.75))
                    Rectangle()
                        .fill(settingsStore.settings.theme.secondaryColor.opacity(0.22))
                        .frame(height: 0.6)
                }
                .padding(.vertical, 18)
                .onAppear {
                    markScrollChapterActive(chIdx, payload: payload)
                    Task { await appendNextScrollChapterIfNeeded(after: chIdx) }
                }
            }
        } else {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在加载章节...")
                    .font(.caption)
                    .foregroundStyle(settingsStore.settings.theme.secondaryColor)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
        }
    }

    /// Full-viewport backdrop mounted beneath active overlays (HUD / Appearance Dock).
    /// Tapping anywhere dismisses back to immersive reading; dragging is swallowed so underlying
    /// page-turn or scroll gestures can never bleed through while a menu is visible.
    private var readerOverlayDismissBackdrop: some View {
        Color.clear
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.snappy(duration: 0.24, extraBounce: 0.0)) {
                    interactionState.dismissOverlayToReading()
                }
            }
            .highPriorityGesture(
                DragGesture(minimumDistance: 6)
                    .onChanged { _ in }
                    .onEnded { _ in }
            )
            .ignoresSafeArea()
    }

    private var hudOverlay: some View {
        let isVisible = interactionState.showsMainMenu
        let topTravel = max(safeAreaInsets.top, 54) + 128
        let bottomTravel = max(safeAreaInsets.bottom, 34) + 176

        return ZStack {
            if isVisible {
                readerOverlayDismissBackdrop
            }

            // Soft progressive paper scrim so status bar and floating glass never clash with 36pt text or footer
            VStack(spacing: 0) {
                GlassReadEdgeScrim(
                    color: settingsStore.settings.theme.backgroundColor,
                    edge: .top,
                    height: max(132, safeAreaInsets.top + 114)
                )
                Spacer()
                GlassReadEdgeScrim(
                    color: settingsStore.settings.theme.backgroundColor,
                    edge: .bottom,
                    height: max(188, safeAreaInsets.bottom + 164)
                )
            }
            .ignoresSafeArea()
            .opacity(isVisible ? 1 : 0)
            .allowsHitTesting(false)
            .animation(.easeOut(duration: 0.22), value: isVisible)

            VStack(spacing: 0) {
                hudTopGlassCluster
                    .frame(maxWidth: 640)
                    .padding(.horizontal, 14)
                    .padding(.top, 6)
                    .offset(y: isVisible ? 0 : -topTravel)
                    .opacity(isVisible ? 1 : 0)
                    .allowsHitTesting(isVisible)
                    .animation(.snappy(duration: 0.26, extraBounce: 0.0), value: isVisible)

                Spacer(minLength: 0)

                hudBottomGlassCluster
                    .frame(maxWidth: 640)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 6)
                    .offset(y: isVisible ? 0 : bottomTravel)
                    .opacity(isVisible ? 1 : 0)
                    .allowsHitTesting(isVisible)
                    .animation(.snappy(duration: 0.26, extraBounce: 0.0), value: isVisible)
            }
        }
        .accessibilityHidden(!isVisible)
    }

    private var hudTopGlassCluster: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Row 1: Floating Liquid Glass Navigation Island (Back + Wide Title Capsule + Bookmark)
            GlassEffectContainer(spacing: 10) {
                HStack(spacing: 10) {
                    Button {
                        GlassHaptics.light()
                        dismiss()
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                            .glassEffect(.regular.interactive(), in: .circle)
                    }
                    .buttonStyle(GlassReadPressButtonStyle())
                    .accessibilityLabel("返回")

                    Button {
                        GlassHaptics.light()
                        interactionState.presentSheet(.catalog)
                    } label: {
                        let chapterTitle = chapters.indices.contains(currentChapterIndex) ? chapters[currentChapterIndex].title : nil
                        let stats = ReaderHUDMetrics.chapterWordCountAndMinutes(payload: currentPayload)
                        let statsHint = stats.words > 0 ? "\(stats.words)字 · 约\(stats.minutes)分" : ""
                        let effectiveSyncHint = !lastCloudSyncHint.isEmpty ? lastCloudSyncHint : statsHint
                        let subtitle = ReaderHUDMetrics.compactSubtitle(
                            source: activeBook.source,
                            chapterTitle: chapterTitle,
                            syncHint: effectiveSyncHint
                        )
                        VStack(alignment: .leading, spacing: 1.5) {
                            Text(activeBook.cleanDisplayName)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            if !subtitle.isEmpty {
                                Text(subtitle)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .padding(.horizontal, 15)
                        .contentShape(Capsule())
                        .glassEffect(.regular.interactive(), in: .capsule)
                    }
                    .buttonStyle(GlassReadPressButtonStyle())

                    Button {
                        GlassHaptics.light()
                        toggleCurrentPageBookmark()
                    } label: {
                        Image(systemName: isCurrentPageBookmarked ? "bookmark.fill" : "bookmark")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(isCurrentPageBookmarked ? GlassReadPalette.accent : .primary)
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                            .glassEffect(.regular.interactive(), in: .circle)
                    }
                    .buttonStyle(GlassReadPressButtonStyle())
                    .accessibilityLabel(isCurrentPageBookmarked ? "移除书签" : "添加书签")
                }
            }

            // Row 2: Single-line non-wrapping Liquid Glass Quick Action Pills
            ScrollView(.horizontal, showsIndicators: false) {
                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        Button {
                            GlassHaptics.light()
                            interactionState.presentSheet(.cacheMenu)
                        } label: {
                            HStack(spacing: 5) {
                                if downloadManager.isDownloading(activeBook) {
                                    ProgressView()
                                        .controlSize(.mini)
                                        .tint(GlassReadPalette.emerald)
                                } else {
                                    Image(systemName: "arrow.down.circle.fill")
                                        .font(.caption)
                                        .foregroundStyle(GlassReadPalette.emerald)
                                }
                                Text(downloadManager.isDownloading(activeBook) ? "缓存中" : "缓存")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .contentShape(Capsule())
                            .glassEffect(.regular.interactive(), in: .capsule)
                        }
                        .buttonStyle(GlassReadPressButtonStyle())

                        Button {
                            GlassHaptics.light()
                            toggleAutoReading()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: isAutoReading ? "pause.circle.fill" : "play.circle.fill")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(isAutoReading ? GlassReadPalette.emerald : settingsStore.settings.theme.accentColor)
                                Text(isAutoReading ? "停自动" : "自动读")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .contentShape(Capsule())
                            .glassEffect(.regular.interactive(), in: .capsule)
                        }
                        .buttonStyle(GlassReadPressButtonStyle())

                        Button {
                            GlassHaptics.light()
                            interactionState.presentSheet(.sourceSwitch)
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "arrow.left.arrow.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(settingsStore.settings.theme.accentColor)
                                Text("换源")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .contentShape(Capsule())
                            .glassEffect(.regular.interactive(), in: .capsule)
                        }
                        .buttonStyle(GlassReadPressButtonStyle())

                        if activeBook.source == "番茄" {
                            Button {
                                GlassHaptics.light()
                                jumpBackToFanqie()
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "arrow.up.forward.app")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.orange)
                                    Text("番茄")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .contentShape(Capsule())
                                .glassEffect(.regular.interactive(), in: .capsule)
                            }
                            .buttonStyle(GlassReadPressButtonStyle())
                        }

                        let inShelf = bookshelfStore.isInShelf(activeBook)
                        Button {
                            GlassHaptics.light()
                            handleAddToBookshelfAction()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: inShelf ? "checkmark.circle.fill" : "plus.circle.fill")
                                    .font(.caption)
                                    .foregroundStyle(inShelf ? GlassReadPalette.accent : .primary)
                                Text(inShelf ? "已在书架" : "加书架")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .contentShape(Capsule())
                            .glassEffect(.regular.interactive(), in: .capsule)
                        }
                        .buttonStyle(GlassReadPressButtonStyle())
                    }
                    .padding(.vertical, 2)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private var hudBottomGlassCluster: some View {
        let previewIndex = scrubbingChapterIndex.map {
            ReaderHUDMetrics.clampedChapterIndex($0, totalChapters: chapters.count)
        } ?? currentChapterIndex

        return GlassEffectContainer(spacing: 10) {
            VStack(spacing: 10) {
                if scrubbingChapterIndex != nil, chapters.indices.contains(previewIndex) {
                    HStack(spacing: 8) {
                        Text(chapters[previewIndex].title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text("第 \(previewIndex + 1)/\(chapters.count) 章 · \(ReaderHUDMetrics.progressPercent(chapterIndex: previewIndex, totalChapters: chapters.count))%")
                            .font(.caption2.monospacedDigit().weight(.medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .glassEffect(.regular, in: .capsule)
                    .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .bottom)))
                }

                if !chapters.isEmpty {
                    HStack(spacing: 10) {
                        Button {
                            GlassHaptics.light()
                            Task { await switchChapter(to: currentChapterIndex - 1, startAtLastPage: false) }
                        } label: {
                            HStack(spacing: 2) {
                                Image(systemName: "chevron.left")
                                    .font(.caption2.weight(.semibold))
                                Text("上一章")
                                    .font(.caption.weight(.medium))
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            .foregroundStyle(currentChapterIndex <= 0 ? Color.secondary.opacity(0.45) : Color.primary)
                            .padding(.vertical, 6)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(GlassReadPressButtonStyle())
                        .disabled(currentChapterIndex <= 0)

                        Slider(
                            value: Binding(
                                get: { scrubbingChapterIndex ?? Double(currentChapterIndex) },
                                set: { newVal in
                                    scrubbingChapterIndex = newVal
                                }
                            ),
                            in: 0...Double(max(1, chapters.count - 1)),
                            step: 1,
                            onEditingChanged: { isEditing in
                                if !isEditing {
                                    let target = ReaderHUDMetrics.clampedChapterIndex(
                                        scrubbingChapterIndex ?? Double(currentChapterIndex),
                                        totalChapters: chapters.count
                                    )
                                    scrubbingChapterIndex = nil
                                    if target != currentChapterIndex {
                                        Task { await switchChapter(to: target, startAtLastPage: false) }
                                    }
                                }
                            }
                        )
                        .tint(GlassReadPalette.accent)
                        .disabled(chapters.count <= 1)

                        Button {
                            GlassHaptics.light()
                            Task { await switchChapter(to: currentChapterIndex + 1, startAtLastPage: false) }
                        } label: {
                            HStack(spacing: 2) {
                                Text("下一章")
                                    .font(.caption.weight(.medium))
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                Image(systemName: "chevron.right")
                                    .font(.caption2.weight(.semibold))
                            }
                            .foregroundStyle(currentChapterIndex + 1 >= chapters.count ? Color.secondary.opacity(0.45) : Color.primary)
                            .padding(.vertical, 6)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(GlassReadPressButtonStyle())
                        .disabled(currentChapterIndex + 1 >= chapters.count)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .glassEffect(.regular, in: .capsule)
                }

                // 5-action floating Liquid Glass dock capsule
                HStack(spacing: 0) {
                    hudBottomButton(icon: "list.bullet", label: "目录") {
                        interactionState.presentSheet(.catalog)
                    }
                    hudBottomButton(
                        icon: ttsService.isActive ? "headphones.circle.fill" : "headphones",
                        label: ttsService.isActive ? "听书中" : "听书",
                        isActive: ttsService.isActive
                    ) {
                        toggleTTSReading()
                    }
                    hudBottomButton(
                        icon: settingsStore.settings.theme.isDark ? "sun.max.fill" : "moon.fill",
                        label: settingsStore.settings.theme.isDark ? "日间" : "夜间"
                    ) {
                        settingsStore.toggleNightMode()
                    }
                    hudBottomButton(icon: "textformat.size", label: "排版") {
                        withAnimation(.snappy(duration: 0.26, extraBounce: 0.0)) {
                            interactionState.openAppearanceDock()
                        }
                    }
                    hudBottomButton(
                        icon: "bubble.left.and.bubble.right",
                        label: "本章说",
                        isDimmed: currentPayload?.chapterReviewUrl == nil
                    ) {
                        if let str = currentPayload?.chapterReviewUrl, let url = URL(string: str) {
                            interactionState.presentSheet(.comment(url))
                        } else {
                            showToast("当前章节暂无本章说")
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 7)
                .glassEffect(.regular, in: .capsule)
            }
        }
        .animation(.smooth(duration: 0.18), value: scrubbingChapterIndex != nil)
    }

    private func handleAddToBookshelfAction() {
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
    }

    private var ttsFloatingBar: some View {
        VStack {
            Spacer()
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "waveform")
                        .font(.caption)
                        .foregroundStyle(GlassReadPalette.accent)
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
                        GlassHaptics.light()
                        ttsService.previousSegment()
                    } label: {
                        Image(systemName: "backward.fill")
                            .frame(width: 32, height: 32)
                            .contentShape(Circle())
                    }

                    Button {
                        GlassHaptics.light()
                        ttsService.togglePlayPause()
                    } label: {
                        Image(systemName: ttsService.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                            .font(.title2)
                            .foregroundStyle(GlassReadPalette.accent)
                    }

                    Button {
                        GlassHaptics.light()
                        ttsService.nextSegment()
                    } label: {
                        Image(systemName: "forward.fill")
                            .frame(width: 32, height: 32)
                            .contentShape(Circle())
                    }

                    Spacer()

                    Button {
                        GlassHaptics.light()
                        interactionState.presentSheet(.ttsSettings)
                    } label: {
                        Label(ttsService.formattedRemainingTimer, systemImage: "timer")
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }

                    Button {
                        GlassHaptics.light()
                        interactionState.presentSheet(.ttsSettings)
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                            .frame(width: 30, height: 30)
                            .contentShape(Circle())
                    }

                    Button {
                        GlassHaptics.light()
                        ttsService.stop()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                            .frame(width: 30, height: 30)
                            .contentShape(Circle())
                    }
                }
                .buttonStyle(GlassReadPressButtonStyle())
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .glassEffect(.regular, in: .rect(cornerRadius: 24))
            .frame(maxWidth: 640)
            .padding(.horizontal, 14)
            .padding(.bottom, 12)
        }
    }

    // MARK: - Selection, Highlights, Auto-Read & Reading Timer

    private func selectionActionOverlay(_ selection: ReaderTextSelectionPayload) -> some View {
        let placeNearTop = selection.anchorNormalizedY > 0.55
        return ZStack {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture {
                    withAnimation(.easeOut(duration: 0.16)) { activeSelection = nil }
                }
                .ignoresSafeArea()

            VStack {
                if !placeNearTop { Spacer() }

                VStack(alignment: .leading, spacing: 10) {
                    Text(selection.selectedText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)

                    HStack(spacing: 10) {
                        ForEach(ReaderHighlightColor.allCases) { color in
                            Button {
                                GlassHaptics.light()
                                saveSelectionHighlight(selection, color: color, note: "")
                            } label: {
                                Circle()
                                    .fill(Color(uiColor: color.uiColor))
                                    .frame(width: 24, height: 24)
                                    .overlay(Circle().strokeBorder(.white.opacity(0.65), lineWidth: 1.5))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("划线：\(color.displayName)")
                        }

                        Spacer(minLength: 4)

                        Button {
                            GlassHaptics.light()
                            draftNoteText = ""
                            draftNoteColor = .amber
                            showNoteEditorSheet = true
                        } label: {
                            Label("笔记", systemImage: "square.and.pencil")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button {
                            GlassHaptics.light()
                            UIPasteboard.general.string = selection.selectedText
                            activeSelection = nil
                            showToast("已复制选中句子")
                        } label: {
                            Label("复制", systemImage: "doc.on.doc")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button {
                            GlassHaptics.light()
                            let offset = selection.charStart
                            activeSelection = nil
                            startTTSFromCharOffset(offset)
                        } label: {
                            Image(systemName: "headphones")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityLabel("从此段听书")
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .glassEffect(.regular, in: .rect(cornerRadius: 20))
                .frame(maxWidth: 560)
                .padding(.horizontal, 16)
                .padding(placeNearTop ? .top : .bottom, placeNearTop ? max(56, safeAreaInsets.top + 12) : max(26, safeAreaInsets.bottom + 14))

                if placeNearTop { Spacer() }
            }
        }
    }

    private var noteEditorSheetView: some View {
        NavigationStack {
            Form {
                if let sel = activeSelection {
                    Section("摘录原文") {
                        Text(sel.selectedText)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                Section("划线颜色") {
                    HStack(spacing: 14) {
                        ForEach(ReaderHighlightColor.allCases) { color in
                            Button {
                                draftNoteColor = color
                            } label: {
                                HStack(spacing: 5) {
                                    Circle()
                                        .fill(Color(uiColor: color.uiColor))
                                        .frame(width: 16, height: 16)
                                    Text(color.displayName)
                                        .font(.caption)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(draftNoteColor == color ? Color.accentColor.opacity(0.16) : Color.clear, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                Section("我的想法") {
                    TextField("写下读到这里的想法或批注...", text: $draftNoteText, axis: .vertical)
                        .lineLimit(3...6)
                }
            }
            .navigationTitle("添加划线笔记")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { showNoteEditorSheet = false }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        if let sel = activeSelection {
                            saveSelectionHighlight(sel, color: draftNoteColor, note: draftNoteText)
                        }
                        showNoteEditorSheet = false
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }

    private func saveSelectionHighlight(_ selection: ReaderTextSelectionPayload, color: ReaderHighlightColor, note: String) {
        let itemId = chapters.indices.contains(selection.chapterIndex) ? chapters[selection.chapterIndex].itemId : ""
        let title = chapters.indices.contains(selection.chapterIndex) ? chapters[selection.chapterIndex].title : (currentPayload?.title ?? "")
        _ = highlightStore.addHighlight(
            book: activeBook,
            chapterIndex: selection.chapterIndex,
            chapterItemId: itemId,
            chapterTitle: title,
            charStart: selection.charStart,
            charLength: selection.charLength,
            excerpt: selection.selectedText,
            note: note,
            color: color
        )
        withAnimation(.easeOut(duration: 0.16)) { activeSelection = nil }
        showToast(note.isEmpty ? "已添加「\(color.displayName)」划线" : "已保存划线与想法")
    }

    private var autoReadFloatingBar: some View {
        let isScroll = settingsStore.settings.pageTurnMode == .scroll
        let speedLabel = isScroll
            ? "\(Int(settingsStore.settings.autoScrollPointsPerSecond)) pt/s"
            : "\(Int(settingsStore.settings.autoTurnIntervalSeconds))秒/页"
        return VStack {
            Spacer()
            HStack(spacing: 12) {
                Image(systemName: "play.rectangle.fill")
                    .font(.caption)
                    .foregroundStyle(GlassReadPalette.emerald)
                Text("自动阅读 · \(speedLabel)")
                    .font(.caption.weight(.medium).monospacedDigit())
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button {
                    GlassHaptics.selection()
                    adjustAutoReadSpeed(faster: false)
                } label: {
                    Image(systemName: "minus.circle")
                        .font(.body)
                }
                Button {
                    GlassHaptics.light()
                    isAutoReadPaused.toggle()
                } label: {
                    Image(systemName: isAutoReadPaused ? "play.circle.fill" : "pause.circle.fill")
                        .font(.title3)
                        .foregroundStyle(GlassReadPalette.accent)
                }
                Button {
                    GlassHaptics.selection()
                    adjustAutoReadSpeed(faster: true)
                } label: {
                    Image(systemName: "plus.circle")
                        .font(.body)
                }
                Button {
                    GlassHaptics.light()
                    stopAutoReading()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .font(.body)
                }
            }
            .buttonStyle(GlassReadPressButtonStyle())
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .glassEffect(.regular, in: .capsule)
            .frame(maxWidth: 420)
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
        }
    }

    private func toggleAutoReading() {
        if isAutoReading {
            stopAutoReading()
            showToast("已关闭自动阅读")
            return
        }
        if ttsService.isActive {
            ttsService.stop()
        }
        withAnimation(.snappy(duration: 0.24, extraBounce: 0.0)) {
            interactionState.finishNavigationToReading()
        }
        isAutoReading = true
        isAutoReadPaused = false
        autoReadProgress = 0
        startAutoReadingLoop()
        showToast("已开启自动阅读")
    }

    private func stopAutoReading() {
        autoReadTask?.cancel()
        autoReadTask = nil
        isAutoReading = false
        isAutoReadPaused = false
        autoReadProgress = 0
    }

    private func adjustAutoReadSpeed(faster: Bool) {
        if settingsStore.settings.pageTurnMode == .scroll {
            let delta: Double = faster ? 10 : -10
            settingsStore.settings.autoScrollPointsPerSecond = min(160, max(15, settingsStore.settings.autoScrollPointsPerSecond + delta))
        } else {
            let delta: Double = faster ? -1 : 1
            settingsStore.settings.autoTurnIntervalSeconds = min(30, max(2, settingsStore.settings.autoTurnIntervalSeconds + delta))
        }
    }

    private func startAutoReadingLoop() {
        autoReadTask?.cancel()
        autoReadTask = Task { @MainActor in
            let tickMs: Double = 100
            var elapsed: Double = 0
            while !Task.isCancelled && isAutoReading {
                try? await Task.sleep(for: .milliseconds(Int(tickMs)))
                guard !Task.isCancelled, isAutoReading else { break }
                if isAutoReadPaused || !interactionState.allowsPageInteraction || isLoading || isSwitchingChapter {
                    continue
                }
                if settingsStore.settings.pageTurnMode == .scroll {
                    let intervalSec = max(0.7, 90.0 / max(15.0, settingsStore.settings.autoScrollPointsPerSecond))
                    elapsed += tickMs / 1000.0
                    if elapsed >= intervalSec {
                        elapsed = 0
                        autoScrollAnchorTick &+= 1
                    }
                } else {
                    let targetSec = max(2.0, settingsStore.settings.autoTurnIntervalSeconds)
                    elapsed += tickMs / 1000.0
                    autoReadProgress = min(1.0, elapsed / targetSec)
                    if elapsed >= targetSec {
                        elapsed = 0
                        autoReadProgress = 0
                        triggerAnimatedPageTurn(delta: 1)
                    }
                }
            }
        }
    }

    private func nextScrollParagraphAnchorID() -> String? {
        guard let rawPayload = chapterCache[currentChapterIndex] ?? currentPayload else { return nil }
        let payload = purifiedPayloadForScroll(chapterIndex: currentChapterIndex, rawPayload: rawPayload)
        guard !payload.paragraphs.isEmpty else { return nil }
        var acc = 0
        var currentIdx = 0
        for (i, block) in payload.paragraphs.enumerated() {
            if acc >= scrollVisibleCharOffset {
                currentIdx = i
                break
            }
            acc += block.text.utf16.count + 1
            currentIdx = i
        }
        let nextIdx = min(payload.paragraphs.count - 1, currentIdx + 1)
        scrollVisibleCharOffset = approxCharOffsetForScrollParagraph(nextIdx, in: payload)
        return "scroll-\(currentChapterIndex)-p-\(nextIdx)"
    }

    private func approxCharOffsetForScrollParagraph(_ paragraphIndex: Int, in payload: ChapterContentPayload) -> Int {
        var total = payload.title.utf16.count + 1
        for i in 0..<min(paragraphIndex, payload.paragraphs.count) {
            total += payload.paragraphs[i].text.utf16.count + 1
        }
        return total
    }

    private func startReadingDurationTracker() {
        sessionStartedAt = Date()
        lastDurationFlushedAt = Date()
        readingDurationTask?.cancel()
        readingDurationTask = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled else { break }
                flushReadingDuration()
            }
        }
    }

    private func flushReadingDuration() {
        let now = Date()
        let delta = Int(now.timeIntervalSince(lastDurationFlushedAt))
        guard delta >= 5 else { return }
        lastDurationFlushedAt = now
        bookshelfStore.recordReadingDuration(for: activeBook, seconds: delta)
    }

    private func rebuildParagraphRanges(for payload: ChapterContentPayload) {
        let built = TextPaginationEngine.buildChapterAttributedTextWithRanges(
            payload: payload,
            settings: settingsStore.settings
        )
        currentTitleCharRange = built.titleRange
        currentParagraphRanges = built.paragraphRanges
    }

    private func resolveStartTTSSegmentIndex(forCharOffset charOffset: Int, payload: ChapterContentPayload) -> Int {
        let includeTitle = ttsService.settings.readChapterTitle
        if charOffset <= currentTitleCharRange.length + 1 {
            return 0
        }
        let effective = ReaderContentPurifier.purify(
            payload: payload,
            purifyEnabled: settingsStore.settings.purifyContentEnabled,
            traditionalChinese: settingsStore.settings.traditionalChineseEnabled
        )
        let speakable = HttpTTSRequestBuilder.buildSpeakableSegments(
            chapterTitle: effective.title,
            paragraphs: effective.paragraphs,
            includeTitle: includeTitle
        )
        let targetRange = currentParagraphRanges.first(where: { $0.charLocation + $0.charLength > charOffset })
            ?? currentParagraphRanges.last
        guard let targetRange else { return 0 }
        let targetText = targetRange.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let matchedIdx = speakable.firstIndex(where: { $0 == targetText }) {
            return matchedIdx
        }
        return min(max(0, targetRange.paragraphIndex + (includeTitle ? 1 : 0)), max(0, speakable.count - 1))
    }

    private func syncTTSHighlightAndPage(segmentIndex: Int) {
        guard ttsService.isActive,
              ttsService.activeBook?.id == activeBook.id,
              let currentText = ttsService.currentSegmentText() else {
            activeTTSSpeakingRange = nil
            return
        }
        let targetRange: NSRange?
        if ttsService.settings.readChapterTitle && segmentIndex == 0 {
            targetRange = currentTitleCharRange.length > 0 ? currentTitleCharRange : nil
        } else if let matched = currentParagraphRanges.first(where: {
            $0.text.trimmingCharacters(in: .whitespacesAndNewlines) == currentText
        }) {
            targetRange = matched.nsRange
        } else {
            let pIdx = max(0, segmentIndex - (ttsService.settings.readChapterTitle ? 1 : 0))
            targetRange = currentParagraphRanges.indices.contains(pIdx) ? currentParagraphRanges[pIdx].nsRange : nil
        }
        activeTTSSpeakingRange = targetRange

        if let targetRange, settingsStore.settings.pageTurnMode != .scroll, !pages.isEmpty {
            let targetPage = TextPaginationEngine.pageIndex(forCharOffset: targetRange.location, in: pages)
            if targetPage != currentPageIndex && interactionState.allowsPageInteraction {
                currentPageIndex = targetPage
                persistReadingProgress()
            }
        }
    }

    private func bindTTSCallbacks() {
        ttsService.onSegmentChanged = { segIdx, _ in
            syncTTSHighlightAndPage(segmentIndex: segIdx)
        }
        ttsService.onChapterFinished = {
            Task { @MainActor in
                guard let nextIdx = ReaderChapterWindowNavigator.nextReadableIndex(after: currentChapterIndex, in: chapters) else {
                    ttsService.stop()
                    activeTTSSpeakingRange = nil
                    showToast("全书已朗读完毕")
                    return
                }
                let previousItemId = chapters.indices.contains(currentChapterIndex) ? chapters[currentChapterIndex].itemId : ""
                await switchChapter(to: nextIdx, startAtLastPage: false)
                // Guard against infinite loop if next chapter failed to load and currentPayload remained on old chapter.
                guard currentChapterIndex == nextIdx,
                      let nextPayload = currentPayload,
                      nextPayload.itemId != previousItemId,
                      ttsService.isActive else {
                    ttsService.stop()
                    activeTTSSpeakingRange = nil
                    showToast("下一章加载失败，已停止自动连播")
                    return
                }
                let effective = ReaderContentPurifier.purify(
                    payload: nextPayload,
                    purifyEnabled: settingsStore.settings.purifyContentEnabled,
                    traditionalChinese: settingsStore.settings.traditionalChineseEnabled
                )
                rebuildParagraphRanges(for: nextPayload)
                ttsService.start(
                    bookTitle: activeBook.cleanDisplayName,
                    chapterTitle: effective.title,
                    paragraphs: effective.paragraphs,
                    startIndex: 0,
                    book: activeBook,
                    chapterIndex: nextIdx
                )
            }
        }
    }

    private func startTTSFromCharOffset(_ charOffset: Int) {
        guard let payload = currentPayload else {
            showToast("章节尚未加载完成")
            return
        }
        stopAutoReading()
        rebuildParagraphRanges(for: payload)
        let effective = ReaderContentPurifier.purify(
            payload: payload,
            purifyEnabled: settingsStore.settings.purifyContentEnabled,
            traditionalChinese: settingsStore.settings.traditionalChineseEnabled
        )
        let startSeg = resolveStartTTSSegmentIndex(forCharOffset: charOffset, payload: payload)
        bindTTSCallbacks()
        withAnimation(.snappy(duration: 0.24, extraBounce: 0.0)) {
            interactionState.finishNavigationToReading()
        }
        ttsService.start(
            bookTitle: activeBook.cleanDisplayName,
            chapterTitle: effective.title,
            paragraphs: effective.paragraphs,
            startIndex: startSeg,
            book: activeBook,
            chapterIndex: currentChapterIndex
        )
    }

    private func startTTSFromParagraphIndex(_ paragraphIndex: Int, payload: ChapterContentPayload) {
        let offset = approxCharOffsetForScrollParagraph(paragraphIndex, in: payload)
        startTTSFromCharOffset(offset)
    }

    private func toggleTTSReading() {
        if ttsService.isActive {
            ttsService.stop()
            activeTTSSpeakingRange = nil
            showToast("已退出听书")
            return
        }
        startTTSFromCharOffset(currentCharOffset)
    }

    private func startOfflineDownload(maxCount: Int?) {
        guard !chapters.isEmpty else {
            showToast("请先等待目录加载完成")
            return
        }
        let started = downloadManager.startDownload(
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
        if started {
            showToast(maxCount == nil ? "已开始永久离线剩余全本章节" : "已开始永久离线后续 \(maxCount!) 章")
        } else if let msg = downloadManager.progress(for: activeBook)?.statusText, !msg.isEmpty {
            showToast(msg)
        }
    }

    private func forceRefreshCurrentChapter() async {
        guard chapters.indices.contains(currentChapterIndex) else { return }
        let idx = currentChapterIndex
        let itemId = chapters[idx].itemId
        withAnimation(.snappy(duration: 0.24, extraBounce: 0.0)) {
            interactionState.finishNavigationToReading()
        }
        chapterCache.removeValue(forKey: idx)
        purifiedScrollCache.removeValue(forKey: idx)
        chapterPagesCache.removeValue(forKey: idx)
        cachedItemIds.remove(itemId)
        showToast("正在重新拉取本章...")
        await loadChapter(at: idx, targetCharOffset: 0, startAtLastPage: false, forceRefresh: true)
    }

    private func hudBottomButton(
        icon: String,
        label: String,
        isActive: Bool = false,
        isDimmed: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            GlassHaptics.light()
            action()
        } label: {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .medium))
                Text(label)
                    .font(.system(size: 10.5, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .foregroundStyle(isActive ? GlassReadPalette.accent : (isDimmed ? .secondary : .primary))
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Capsule())
        }
        .buttonStyle(GlassReadPressButtonStyle())
    }

    // MARK: - Loading & Sync

    private func loadInitial() async {
        isLoading = true
        errorMessage = nil
        bookshelfStore.clearUnreadUpdates(for: activeBook)
        let savedEntry = bookshelfStore.entry(for: activeBook)
        let savedChapter = savedEntry?.chapterIndex ?? 0
        let savedItemId = savedEntry?.chapterItemId ?? ""
        let savedTitle = savedEntry?.chapterTitle ?? ""
        let savedOffset = savedEntry?.charOffset ?? 0

        // Cache-First instant open: if local catalog exists, render immediately and refresh catalog silently.
        if let localCatalog = await OfflineChapterCache.shared.loadCatalog(
            source: activeBook.source,
            bookId: activeBook.bookId,
            maxAgeMinutes: nil
        ), !localCatalog.isEmpty {
            chapters = localCatalog
            cachedItemIds = await OfflineChapterCache.shared.cachedItemIds(
                source: activeBook.source,
                bookId: activeBook.bookId,
                candidates: localCatalog
            )
            let targetIndex = ChapterLocator.resolveInitialChapterIndex(
                chapters: localCatalog,
                savedItemId: savedItemId,
                savedTitle: savedTitle,
                savedIndex: savedChapter
            )
            await loadChapter(at: targetIndex, targetCharOffset: savedOffset, startAtLastPage: false)

            // Silent background catalog refresh when TTL expired or to detect new chapters.
            let freshEnough = await OfflineChapterCache.shared.loadCatalog(
                source: activeBook.source,
                bookId: activeBook.bookId,
                maxAgeMinutes: 30
            ) != nil
            if !freshEnough {
                let targetBook = activeBook
                let acc = configStore.account
                Task { @MainActor in
                    guard let (remoteList, usedHost) = try? await DahuilangClient.shared.fetchCatalog(
                        bookId: targetBook.bookId,
                        source: targetBook.source,
                        tab: targetBook.tab,
                        host: acc.effectiveHost,
                        token: acc.qtToken,
                        deviceId: acc.deviceId
                    ), !remoteList.isEmpty else { return }
                    if usedHost != acc.currentHost {
                        configStore.updateHost(usedHost)
                    }
                    await OfflineChapterCache.shared.saveCatalog(remoteList, source: targetBook.source, bookId: targetBook.bookId)
                    guard activeBook.id == targetBook.id else { return }
                    let oldCount = chapters.count
                    if remoteList.count != oldCount {
                        chapters = remoteList
                        cachedItemIds = await OfflineChapterCache.shared.cachedItemIds(
                            source: targetBook.source,
                            bookId: targetBook.bookId,
                            candidates: remoteList
                        )
                        bookshelfStore.updateCatalogMeta(
                            for: targetBook,
                            totalChapters: remoteList.count,
                            latestTitle: remoteList.last?.title ?? ""
                        )
                        if remoteList.count > oldCount {
                            showToast("目录已更新：新增 \(remoteList.count - oldCount) 章")
                        }
                    }
                }
            }
            return
        }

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
            bookshelfStore.updateCatalogMeta(
                for: activeBook,
                totalChapters: list.count,
                latestTitle: list.last?.title ?? ""
            )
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
            errorMessage = error.localizedDescription
            isLoading = false
        }
    }

    private func switchBookSource(to newBook: BookItem) async {
        let oldBook = activeBook
        let oldTitle = chapters.indices.contains(currentChapterIndex) ? chapters[currentChapterIndex].title : ""
        let oldIndex = currentChapterIndex

        isLoading = true
        errorMessage = nil
        withAnimation(.snappy(duration: 0.24, extraBounce: 0.0)) {
            interactionState.finishNavigationToReading()
        }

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
            await OfflineChapterCache.shared.saveCatalog(newChapters, source: newBook.source, bookId: newBook.bookId)
            chapterCache.removeAll()
            purifiedScrollCache.removeAll()
            chapterPagesCache.removeAll()
            scrollChapterIndices = []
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

    private var prevChapterLastPage: ReaderPageSlice? {
        guard let prevIdx = ReaderChapterWindowNavigator.previousReadableIndex(before: currentChapterIndex, in: chapters) else {
            return nil
        }
        return chapterPagesCache[prevIdx]?.last
    }

    private var nextChapterFirstPage: ReaderPageSlice? {
        guard let nextIdx = ReaderChapterWindowNavigator.nextReadableIndex(after: currentChapterIndex, in: chapters) else {
            return nil
        }
        return chapterPagesCache[nextIdx]?.first
    }

    private func switchChapter(to targetIndex: Int, startAtLastPage: Bool) async {
        guard !isSwitchingChapter else { return }
        guard chapters.indices.contains(targetIndex) else {
            showToast(targetIndex < 0 ? "已经是第一章了" : "已经是最后一章了")
            return
        }
        let resolved: Int
        if chapters[targetIndex].isVolume {
            let nextOrPrev = targetIndex >= currentChapterIndex
                ? ReaderChapterWindowNavigator.nextReadableIndex(after: targetIndex, in: chapters)
                : ReaderChapterWindowNavigator.previousReadableIndex(before: targetIndex, in: chapters)
            guard let found = nextOrPrev else { return }
            resolved = found
        } else {
            resolved = targetIndex
        }
        isSwitchingChapter = true
        defer { isSwitchingChapter = false }

        // Zero-latency promotion fast path when target chapter is already pre-paginated in our 3-chapter deck.
        if let cachedPayload = chapterCache[resolved],
           let cachedPages = chapterPagesCache[resolved],
           !cachedPages.isEmpty {
            currentChapterIndex = resolved
            currentPayload = cachedPayload
            rebuildParagraphRanges(for: cachedPayload)
            paginationRevision = cachedPages.first?.paginationRevision ?? UUID()
            pages = cachedPages
            currentPageIndex = startAtLastPage ? max(0, cachedPages.count - 1) : 0
            scrollVisibleCharOffset = 0
            isLoading = false
            errorMessage = nil
            ensureScrollStreamSeeded(around: resolved)
            persistReadingProgress()
            prefetchAdjacentChapters(around: resolved)
            return
        }

        await loadChapter(at: resolved, targetCharOffset: 0, startAtLastPage: startAtLastPage)
    }

    private func fetchPayloadIfNeeded(at index: Int, forceRefresh: Bool = false) async throws -> ChapterContentPayload {
        if !forceRefresh, let cached = chapterCache[index] {
            return cached
        }
        let chapter = chapters[index]
        let acc = configStore.account
        let result = try await ChapterFetchCoordinator.shared.fetchChapter(
            bookSource: activeBook.source,
            bookId: activeBook.bookId,
            chapter: chapter,
            account: acc,
            enableReview: settingsStore.settings.showParagraphComments,
            includeChapterReview: settingsStore.settings.showChapterReview,
            tier: .ephemeral,
            forceRefresh: forceRefresh
        )
        if let usedHost = result.usedHost, usedHost != acc.currentHost {
            configStore.updateHost(usedHost)
        }
        chapterCache[index] = result.payload
        if ChapterContentValidator.isCacheable(result.payload) {
            cachedItemIds.insert(chapter.itemId)
        }
        return result.payload
    }

    private func loadChapter(at index: Int, targetCharOffset: Int, startAtLastPage: Bool, forceRefresh: Bool = false) async {
        isLoading = true
        errorMessage = nil
        currentChapterIndex = index

        do {
            let payload = try await fetchPayloadIfNeeded(at: index, forceRefresh: forceRefresh)
            currentPayload = payload
            rebuildParagraphRanges(for: payload)
            let revision = UUID()
            let paginated = await TextPaginationEngine.paginateAsync(
                payload: payload,
                chapterIndex: index,
                metrics: currentLayoutMetrics,
                settings: settingsStore.settings,
                revision: revision,
                bookTitle: activeBook.cleanDisplayName,
                totalBookChapters: chapters.count
            )
            chapterPagesCache[index] = paginated
            paginationRevision = revision
            pages = paginated
            if startAtLastPage {
                currentPageIndex = max(0, paginated.count - 1)
            } else if targetCharOffset > 0 {
                currentPageIndex = TextPaginationEngine.pageIndex(forCharOffset: targetCharOffset, in: paginated)
            } else {
                currentPageIndex = 0
            }
            scrollVisibleCharOffset = targetCharOffset
            if settingsStore.settings.pageTurnMode == .scroll && targetCharOffset > 0 {
                let purified = purifiedPayloadForScroll(chapterIndex: index, rawPayload: payload)
                purifiedScrollCache[index] = purified
                var acc = purified.title.utf16.count + 1
                var matchIdx = 0
                for (pIdx, block) in purified.paragraphs.enumerated() {
                    if acc >= targetCharOffset {
                        matchIdx = pIdx
                        break
                    }
                    acc += block.text.utf16.count + 1
                    matchIdx = pIdx
                }
                scrollPendingRestoreParagraphID = "scroll-\(index)-p-\(matchIdx)"
            }
            isLoading = false
            ensureScrollStreamSeeded(around: index)
            persistReadingProgress()
            prefetchAdjacentChapters(around: index)
            if forceRefresh {
                showToast("本章已重新拉取")
            }
        } catch {
            errorMessage = error.localizedDescription
            isLoading = false
        }
    }

    private func ensureScrollStreamSeeded(around index: Int) {
        guard chapters.indices.contains(index) else { return }
        if !scrollChapterIndices.contains(index) {
            scrollChapterIndices = [index]
        }
        if settingsStore.settings.pageTurnMode == .scroll {
            Task { await appendNextScrollChapterIfNeeded(after: index) }
        }
    }

    private func markScrollChapterActive(_ index: Int, payload: ChapterContentPayload) {
        guard currentChapterIndex != index else { return }
        currentChapterIndex = index
        currentPayload = payload
        persistReadingProgress()
        prefetchAdjacentChapters(around: index)
    }

    private func appendNextScrollChapterIfNeeded(after index: Int) async {
        guard let nextIdx = ReaderChapterWindowNavigator.nextReadableIndex(after: index, in: chapters) else { return }
        guard !scrollChapterIndices.contains(nextIdx), !loadingScrollChapters.contains(nextIdx) else { return }
        loadingScrollChapters.insert(nextIdx)
        defer { loadingScrollChapters.remove(nextIdx) }
        if let payload = try? await fetchPayloadIfNeeded(at: nextIdx) {
            if chapterPagesCache[nextIdx] == nil {
                chapterPagesCache[nextIdx] = await TextPaginationEngine.paginateAsync(
                    payload: payload,
                    chapterIndex: nextIdx,
                    metrics: currentLayoutMetrics,
                    settings: settingsStore.settings,
                    bookTitle: activeBook.cleanDisplayName,
                    totalBookChapters: chapters.count
                )
            }
            if !scrollChapterIndices.contains(nextIdx) {
                scrollChapterIndices.append(nextIdx)
            }
            pruneDistantChapterCaches(around: currentChapterIndex)
        }
    }

    private func prependPreviousScrollChapter(_ prevIdx: Int) async {
        guard chapters.indices.contains(prevIdx),
              !scrollChapterIndices.contains(prevIdx),
              !loadingScrollChapters.contains(prevIdx) else { return }
        loadingScrollChapters.insert(prevIdx)
        defer { loadingScrollChapters.remove(prevIdx) }
        if let payload = try? await fetchPayloadIfNeeded(at: prevIdx) {
            if chapterPagesCache[prevIdx] == nil {
                chapterPagesCache[prevIdx] = await TextPaginationEngine.paginateAsync(
                    payload: payload,
                    chapterIndex: prevIdx,
                    metrics: currentLayoutMetrics,
                    settings: settingsStore.settings,
                    bookTitle: activeBook.cleanDisplayName,
                    totalBookChapters: chapters.count
                )
            }
            if !scrollChapterIndices.contains(prevIdx) {
                scrollChapterIndices.insert(prevIdx, at: 0)
            }
        }
    }

    private func pruneDistantChapterCaches(around center: Int) {
        let keepDistance = 12
        chapterCache = chapterCache.filter { abs($0.key - center) <= keepDistance }
        purifiedScrollCache = purifiedScrollCache.filter { abs($0.key - center) <= keepDistance }
        chapterPagesCache = chapterPagesCache.filter { abs($0.key - center) <= 4 }
    }

    private var activeWindowScreen: UIScreen? {
        (UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)?.screen
    }

    private func applyReaderDisplayEnvironment() {
        UIApplication.shared.isIdleTimerDisabled = settingsStore.settings.keepScreenAwake
        let currentBrightness = activeWindowScreen?.brightness ?? 0.5
        if let targetHardware = settingsStore.settings.resolvedHardwareBrightness(currentSystemBrightness: currentBrightness) {
            if savedSystemBrightness == nil {
                savedSystemBrightness = currentBrightness
            }
            activeWindowScreen?.brightness = targetHardware
        } else if let original = savedSystemBrightness {
            activeWindowScreen?.brightness = original
            savedSystemBrightness = nil
        }
    }

    private func syncThemeWithSystemAppearanceIfNeeded() {
        guard settingsStore.settings.followSystemAppearance else { return }
        let target = settingsStore.settings.resolvedTheme(for: systemColorScheme)
        if settingsStore.settings.theme != target {
            settingsStore.settings.theme = target
        }
    }

    private func restartEyeRestTimer() {
        eyeRestTask?.cancel()
        let mins = settingsStore.settings.eyeRestReminderMinutes
        guard mins > 0 else {
            showEyeRestBanner = false
            return
        }
        eyeRestTask = Task {
            try? await Task.sleep(for: .seconds(mins * 60))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.25)) {
                showEyeRestBanner = true
            }
        }
    }

    private var currentCharOffset: Int {
        if settingsStore.settings.pageTurnMode == .scroll {
            return scrollVisibleCharOffset
        }
        return pages.indices.contains(currentPageIndex) ? pages[currentPageIndex].charLocation : 0
    }

    private var isCurrentPageBookmarked: Bool {
        bookmarkStore.matchingBookmark(
            for: activeBook,
            chapterIndex: currentChapterIndex,
            charOffset: currentCharOffset
        ) != nil
    }

    private func toggleCurrentPageBookmark() {
        guard chapters.indices.contains(currentChapterIndex) else { return }
        let chapter = chapters[currentChapterIndex]
        let excerpt: String
        if pages.indices.contains(currentPageIndex) {
            excerpt = pages[currentPageIndex].attributedText.string
        } else {
            excerpt = currentPayload?.paragraphs.first?.text ?? chapter.title
        }
        let added = bookmarkStore.toggleBookmark(
            book: activeBook,
            chapterIndex: currentChapterIndex,
            chapterItemId: chapter.itemId,
            chapterTitle: chapter.title,
            charOffset: currentCharOffset,
            excerpt: excerpt
        )
        showToast(added ? "已添加书签" : "已移除书签")
    }

    private func configureVolumeButtonPageTurner() {
        let shouldEnable = interactionState.allowsVolumePageTurn(
            settingEnabled: settingsStore.settings.volumeKeyPageTurnEnabled,
            pageTurnMode: settingsStore.settings.pageTurnMode,
            isTTSActive: ttsService.isActive
        )
        if shouldEnable {
            volumeTurner.onVolumeUp = {
                stepPageFromHardwareKey(delta: -1)
            }
            volumeTurner.onVolumeDown = {
                stepPageFromHardwareKey(delta: 1)
            }
            volumeTurner.start()
        } else {
            volumeTurner.stop()
        }
    }

    private func triggerAnimatedPageTurn(delta: Int) {
        guard interactionState.allowsPageInteraction, !pages.isEmpty else { return }
        programmaticTurnDelta = delta
        programmaticTurnToken = UUID()
    }

    private func stepPageFromHardwareKey(delta: Int) {
        triggerAnimatedPageTurn(delta: delta)
    }

    private func restoreReaderDisplayEnvironment() {
        UIApplication.shared.isIdleTimerDisabled = false
        if let original = savedSystemBrightness {
            activeWindowScreen?.brightness = original
            savedSystemBrightness = nil
        }
    }

    private var currentLayoutMetrics: ReaderLayoutMetrics {
        let fullSize = CGSize(
            width: viewportSize.width + safeAreaInsets.leading + safeAreaInsets.trailing,
            height: viewportSize.height + safeAreaInsets.top + safeAreaInsets.bottom
        )
        return ReaderLayoutMetrics(
            containerSize: fullSize,
            safeTop: safeAreaInsets.top,
            safeBottom: safeAreaInsets.bottom,
            safeLeft: safeAreaInsets.leading,
            safeRight: safeAreaInsets.trailing,
            horizontalMargin: settingsStore.settings.horizontalMargin
        )
    }

    private func updateGeometry(size: CGSize, insets: EdgeInsets) {
        let sizeChanged = abs(size.width - viewportSize.width) > 1 || abs(size.height - viewportSize.height) > 1
        let insetsChanged = abs(insets.top - safeAreaInsets.top) > 1
            || abs(insets.bottom - safeAreaInsets.bottom) > 1
            || abs(insets.leading - safeAreaInsets.leading) > 1
            || abs(insets.trailing - safeAreaInsets.trailing) > 1
        guard sizeChanged || insetsChanged else { return }
        viewportSize = size
        safeAreaInsets = insets
        repaginatePreservingOffset()
    }

    private func repaginatePreservingOffset() {
        guard let payload = currentPayload else { return }
        let oldOffset = pages.indices.contains(currentPageIndex) ? pages[currentPageIndex].charLocation : 0
        let metrics = currentLayoutMetrics
        let currentSettings = settingsStore.settings
        let revision = UUID()
        let bookName = activeBook.cleanDisplayName
        let totalChaps = chapters.count
        rebuildParagraphRanges(for: payload)
        let newPages = TextPaginationEngine.paginate(
            payload: payload,
            chapterIndex: currentChapterIndex,
            metrics: metrics,
            settings: currentSettings,
            revision: revision,
            bookTitle: bookName,
            totalBookChapters: totalChaps
        )
        chapterPagesCache.removeAll()
        chapterPagesCache[currentChapterIndex] = newPages

        paginationRevision = revision
        pages = newPages
        currentPageIndex = TextPaginationEngine.pageIndex(forCharOffset: oldOffset, in: newPages)

        // Debounce and offload adjacent 3-chapter deck repagination onto a background worker thread.
        adjacentRepaginateTask?.cancel()
        let centerChapter = currentChapterIndex
        let adjacentIndices = [
            ReaderChapterWindowNavigator.previousReadableIndex(before: centerChapter, in: chapters),
            ReaderChapterWindowNavigator.nextReadableIndex(after: centerChapter, in: chapters)
        ].compactMap { $0 }
        adjacentRepaginateTask = Task {
            try? await Task.sleep(for: .milliseconds(280))
            guard !Task.isCancelled, currentChapterIndex == centerChapter else { return }
            let latestMetrics = currentLayoutMetrics
            let latestSettings = settingsStore.settings
            let latestTitle = activeBook.cleanDisplayName
            let latestTotal = chapters.count
            for adjIdx in adjacentIndices {
                if let adjPayload = chapterCache[adjIdx] {
                    let slices = await TextPaginationEngine.paginateAsync(
                        payload: adjPayload,
                        chapterIndex: adjIdx,
                        metrics: latestMetrics,
                        settings: latestSettings,
                        revision: UUID(),
                        bookTitle: latestTitle,
                        totalBookChapters: latestTotal
                    )
                    if !Task.isCancelled {
                        chapterPagesCache[adjIdx] = slices
                    }
                }
            }
        }
    }

    private func prefetchAdjacentChapters(around index: Int) {
        let aheadCount = max(1, downloadManager.policy.autoPrefetchAheadCount)
        var immediateTargets: [Int] = []
        if let prev = ReaderChapterWindowNavigator.previousReadableIndex(before: index, in: chapters) {
            immediateTargets.append(prev)
        }

        var forwardTargets: [Int] = []
        var cursor = index
        for _ in 0..<aheadCount {
            if let next = ReaderChapterWindowNavigator.nextReadableIndex(after: cursor, in: chapters) {
                forwardTargets.append(next)
                cursor = next
            } else {
                break
            }
        }

        // Immediate neighbors (prev & +1) paginate off-main-thread for zero-jank 3-chapter transitions.
        let deckNeighbors = immediateTargets + Array(forwardTargets.prefix(1))
        let metricsSnapshot = currentLayoutMetrics
        let settingsSnapshot = settingsStore.settings
        let bookNameSnapshot = activeBook.cleanDisplayName
        let totalChaptersSnapshot = chapters.count
        for idx in deckNeighbors {
            Task {
                if let payload = try? await fetchPayloadIfNeeded(at: idx) {
                    if chapterPagesCache[idx] == nil {
                        let slices = await TextPaginationEngine.paginateAsync(
                            payload: payload,
                            chapterIndex: idx,
                            metrics: metricsSnapshot,
                            settings: settingsSnapshot,
                            bookTitle: bookNameSnapshot,
                            totalBookChapters: totalChaptersSnapshot
                        )
                        chapterPagesCache[idx] = slices
                    }
                }
            }
        }

        // Remaining ahead chapters (+2 ... +aheadCount) warm L2 disk cache silently in sequence.
        let silentWarmTargets = Array(forwardTargets.dropFirst(1))
        if !silentWarmTargets.isEmpty {
            Task {
                for idx in silentWarmTargets {
                    if Task.isCancelled { break }
                    _ = try? await fetchPayloadIfNeeded(at: idx)
                    try? await Task.sleep(for: .milliseconds(160))
                }
            }
        }
        pruneDistantChapterCaches(around: index)
    }

    private func persistReadingProgress() {
        guard chapters.indices.contains(currentChapterIndex) else { return }
        let chapter = chapters[currentChapterIndex]
        let offset = currentCharOffset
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
            } else {
                hints.append(res.statusSummary)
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

public struct ReaderSourceProbeResult: Equatable, Sendable {
    public let elapsedMs: Int
    public let chapterCount: Int
    public let latestChapterTitle: String
}

public struct ReaderSourceSwitchSheet: View {
    public let currentBook: BookItem
    @ObservedObject public var configStore: SourceConfigStore
    public let onSelectCandidate: (BookItem) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var candidates: [BookItem] = []
    @State private var probeResults: [String: ReaderSourceProbeResult] = [:]
    @State private var isLoading = true
    @State private var errorMessage: String?

    public var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("正在并发检索全网与导入书源「\(currentBook.cleanDisplayName)」...")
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
                        let probe = probeResults[item.id]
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
                                    HStack(spacing: 6) {
                                        Text(item.author.isEmpty ? "佚名" : item.author)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        if let probe {
                                            Text("\(probe.chapterCount)章 · \(probe.elapsedMs)ms")
                                                .font(.caption2.monospacedDigit().weight(.medium))
                                                .foregroundStyle(probe.elapsedMs < 1200 ? .green : .orange)
                                        }
                                    }
                                    let latestText = (probe?.latestChapterTitle.isEmpty == false)
                                        ? probe!.latestChapterTitle
                                        : item.lastChapterTitle
                                    if !latestText.isEmpty {
                                        Text("最新：\(latestText)")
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
        probeResults = [:]
        let acc = configStore.account
        let keyword = currentBook.cleanDisplayName
        let importedSources = Array(BookSourceStore.loadEnabledSourcesFromDefaults().prefix(6))

        async let primaryTask: ([BookItem], String?) = {
            if let (found, host) = try? await DahuilangClient.shared.search(
                keyword: keyword,
                source: "全部",
                tab: currentBook.tab,
                page: 1,
                host: acc.effectiveHost,
                token: acc.qtToken,
                deviceId: acc.deviceId
            ) {
                return (found, host)
            }
            return ([], nil)
        }()

        async let importedTask: [BookItem] = {
            guard !importedSources.isEmpty else { return [] }
            return await LegadoRuleEngine.shared.searchEnabledSources(importedSources, keyword: keyword)
        }()

        let ((primaryBooks, usedHost), importedBooks) = await (primaryTask, importedTask)
        if let usedHost, usedHost != acc.currentHost {
            configStore.updateHost(usedHost)
        }

        var merged: [BookItem] = []
        var seen: Set<String> = []
        for b in primaryBooks + importedBooks {
            if seen.insert(b.id).inserted {
                merged.append(b)
            }
        }

        let targetName = ChapterLocator.normalizeTitle(currentBook.cleanDisplayName)
        let sorted = merged.sorted { lhs, rhs in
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
        isLoading = false

        // Concurrently probe top 6 candidates for catalog count & response latency.
        let topTargets = Array(sorted.filter { !$0.source.hasPrefix("导入:") }.prefix(6))
        guard !topTargets.isEmpty else { return }
        await withTaskGroup(of: (String, ReaderSourceProbeResult?).self) { group in
            for cand in topTargets {
                group.addTask {
                    let start = Date()
                    guard let (list, _) = try? await DahuilangClient.shared.fetchCatalog(
                        bookId: cand.bookId,
                        source: cand.source,
                        tab: cand.tab,
                        host: acc.effectiveHost,
                        token: acc.qtToken,
                        deviceId: acc.deviceId
                    ), !list.isEmpty else {
                        return (cand.id, nil)
                    }
                    let ms = max(1, Int(Date().timeIntervalSince(start) * 1000))
                    let latest = list.last(where: { !$0.isVolume })?.title ?? list.last?.title ?? ""
                    return (cand.id, ReaderSourceProbeResult(elapsedMs: ms, chapterCount: list.count, latestChapterTitle: latest))
                }
            }
            for await (id, res) in group {
                if let res {
                    probeResults[id] = res
                }
            }
        }
    }
}
