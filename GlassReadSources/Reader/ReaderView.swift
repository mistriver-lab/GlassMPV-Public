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
}

public struct ReaderView: View {
    public let book: BookItem
    @ObservedObject public var bookshelfStore: BookshelfStore
    @ObservedObject public var settingsStore: ReaderSettingsStore
    @ObservedObject public var configStore: SourceConfigStore
    @ObservedObject private var downloadManager = OfflineDownloadManager.shared
    @ObservedObject private var ttsService = TTSPlayerService.shared
    @ObservedObject private var bookmarkStore = ReaderBookmarkStore.shared

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.colorScheme) private var systemColorScheme

    @State private var activeBook: BookItem
    @State private var chapters: [ChapterItem] = []
    @State private var currentChapterIndex: Int = 0
    @State private var currentPayload: ChapterContentPayload?
    @State private var chapterCache: [Int: ChapterContentPayload] = [:]
    @State private var chapterPagesCache: [Int: [ReaderPageSlice]] = [:]
    @State private var cachedItemIds: Set<String> = []
    @State private var pages: [ReaderPageSlice] = []
    @State private var currentPageIndex: Int = 0
    @State private var paginationRevision: UUID = UUID()
    @State private var viewportSize: CGSize = (UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)?.screen.bounds.size ?? CGSize(width: 393, height: 852)
    @State private var safeAreaInsets: EdgeInsets = EdgeInsets()
    @State private var scrollChapterIndices: [Int] = []
    @State private var loadingScrollChapters: Set<Int> = []
    @State private var isSwitchingChapter = false
    @State private var savedSystemBrightness: CGFloat?

    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var interactionState = ReaderInteractionState()
    @State private var syncToast: String?
    @State private var cloudSyncTask: Task<Void, Never>?
    @State private var adjacentRepaginateTask: Task<Void, Never>?
    @State private var eyeRestTask: Task<Void, Never>?
    @State private var showEyeRestBanner = false
    @State private var volumeTurner = VolumeButtonPageTurner()
    @State private var lastCloudSyncHint: String = ""
    @State private var scrubbingChapterIndex: Double?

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
                    PageTurnContainerView(
                        pages: pages,
                        currentPageIndex: currentPageIndex,
                        paginationRevision: paginationRevision,
                        prevChapterLastPage: prevChapterLastPage,
                        nextChapterFirstPage: nextChapterFirstPage,
                        settings: settingsStore.settings,
                        isInteractionLocked: !interactionState.allowsPageInteraction,
                        onPageChanged: { newIdx in
                            currentPageIndex = newIdx
                            persistReadingProgress()
                        },
                        onRequestNextChapter: {
                            Task {
                                if let nextIdx = ReaderChapterWindowNavigator.nextReadableIndex(after: currentChapterIndex, in: chapters) {
                                    await switchChapter(to: nextIdx, startAtLastPage: false)
                                } else {
                                    showToast("已经是最后一章了")
                                }
                            }
                        },
                        onRequestPrevChapter: {
                            Task {
                                if let prevIdx = ReaderChapterWindowNavigator.previousReadableIndex(before: currentChapterIndex, in: chapters) {
                                    await switchChapter(to: prevIdx, startAtLastPage: true)
                                } else {
                                    showToast("已经是第一章了")
                                }
                            }
                        },
                        onToggleHUD: {
                            withAnimation(.snappy(duration: 0.26, extraBounce: 0.0)) {
                                interactionState.toggleMenuFromBody()
                            }
                        },
                        onOpenCommentURL: { url in
                            guard interactionState.allowsPageInteraction else { return }
                            interactionState.presentSheet(.comment(url))
                        }
                    )
                    .ignoresSafeArea()
                    .allowsHitTesting(interactionState.allowsPageInteraction)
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
                ReaderDynamicFontDownloader.shared.ensureFontAvailableIfNeeded(for: settingsStore.settings.fontStyle)
            }
            .onChange(of: systemColorScheme) { _, _ in
                syncThemeWithSystemAppearanceIfNeeded()
            }
            .onChange(of: ttsService.isActive) { _, _ in
                configureVolumeButtonPageTurner()
            }
            .onChange(of: interactionState) { _, newState in
                if !newState.showsMainMenu {
                    scrubbingChapterIndex = nil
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
            eyeRestTask?.cancel()
            adjacentRepaginateTask?.cancel()
            cloudSyncTask?.cancel()
            flushCloudProgressSyncImmediately()
            ttsService.onChapterFinished = nil
            if ttsService.isActive {
                ttsService.stop()
            }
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
            if oldVal.pageTurnMode != .scroll && newVal.pageTurnMode == .scroll {
                ensureScrollStreamSeeded(around: currentChapterIndex)
            }
            repaginatePreservingOffset()
        }
        .sheet(isPresented: sheetBinding(for: .catalog)) {
            ReaderCatalogSheet(
                bookTitle: activeBook.cleanDisplayName,
                chapters: chapters,
                currentChapterIndex: currentChapterIndex,
                cachedItemIds: cachedItemIds,
                bookmarks: bookmarkStore.bookmarks(for: activeBook),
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
                }
            )
            .presentationDetents([.medium, .large])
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

        return ScrollView {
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
            .padding(.top, 20)
            .padding(.bottom, 44)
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
    }

    @ViewBuilder
    private func scrollChapterSection(
        chapterIndex chIdx: Int,
        titleFont: Font,
        bodyFont: Font,
        clampedSize: CGFloat
    ) -> some View {
        if let rawPayload = chapterCache[chIdx] ?? (chIdx == currentChapterIndex ? currentPayload : nil) {
            let payload = ReaderContentPurifier.purify(
                payload: rawPayload,
                purifyEnabled: settingsStore.settings.purifyContentEnabled,
                traditionalChinese: settingsStore.settings.traditionalChineseEnabled
            )
            VStack(alignment: .leading, spacing: settingsStore.settings.paragraphSpacing) {
                Text(payload.title)
                    .font(titleFont)
                    .foregroundStyle(settingsStore.settings.theme.textColor)
                    .padding(.top, 16)
                    .padding(.bottom, 6)
                    .onAppear {
                        markScrollChapterActive(chIdx, payload: payload)
                    }

                ForEach(payload.paragraphs) { block in
                    VStack(alignment: .leading, spacing: 6) {
                        if !block.text.isEmpty {
                            Text((settingsStore.settings.firstLineIndent ? "　　" : "") + block.text)
                                .font(bodyFont)
                                .lineSpacing(settingsStore.settings.lineSpacing)
                                .foregroundStyle(settingsStore.settings.theme.textColor)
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
                        let subtitle = ReaderHUDMetrics.compactSubtitle(
                            source: activeBook.source,
                            chapterTitle: chapterTitle,
                            syncHint: lastCloudSyncHint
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
        withAnimation(.snappy(duration: 0.24, extraBounce: 0.0)) {
            interactionState.finishNavigationToReading()
        }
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
            chapterCache.removeAll()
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
            paginationRevision = cachedPages.first?.paginationRevision ?? UUID()
            pages = cachedPages
            currentPageIndex = startAtLastPage ? max(0, cachedPages.count - 1) : 0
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
            let revision = UUID()
            let paginated = TextPaginationEngine.paginate(
                payload: payload,
                chapterIndex: index,
                metrics: currentLayoutMetrics,
                settings: settingsStore.settings,
                revision: revision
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
                chapterPagesCache[nextIdx] = TextPaginationEngine.paginate(
                    payload: payload,
                    chapterIndex: nextIdx,
                    metrics: currentLayoutMetrics,
                    settings: settingsStore.settings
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
                chapterPagesCache[prevIdx] = TextPaginationEngine.paginate(
                    payload: payload,
                    chapterIndex: prevIdx,
                    metrics: currentLayoutMetrics,
                    settings: settingsStore.settings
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
        pages.indices.contains(currentPageIndex) ? pages[currentPageIndex].charLocation : 0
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

    private func stepPageFromHardwareKey(delta: Int) {
        guard interactionState.allowsPageInteraction, !pages.isEmpty else { return }
        let next = currentPageIndex + delta
        if next < 0 {
            Task {
                if let prevIdx = ReaderChapterWindowNavigator.previousReadableIndex(before: currentChapterIndex, in: chapters) {
                    await switchChapter(to: prevIdx, startAtLastPage: true)
                } else {
                    showToast("已经是第一章了")
                }
            }
        } else if next >= pages.count {
            Task {
                if let nextIdx = ReaderChapterWindowNavigator.nextReadableIndex(after: currentChapterIndex, in: chapters) {
                    await switchChapter(to: nextIdx, startAtLastPage: false)
                } else {
                    showToast("已经是最后一章了")
                }
            }
        } else {
            currentPageIndex = next
            persistReadingProgress()
        }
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
        let newPages = TextPaginationEngine.paginate(
            payload: payload,
            chapterIndex: currentChapterIndex,
            metrics: metrics,
            settings: currentSettings,
            revision: revision
        )
        chapterPagesCache.removeAll()
        chapterPagesCache[currentChapterIndex] = newPages

        paginationRevision = revision
        pages = newPages
        currentPageIndex = TextPaginationEngine.pageIndex(forCharOffset: oldOffset, in: newPages)

        // Debounce adjacent 3-chapter deck repagination so dragging font/spacing sliders stays 60/120fps smooth.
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
            for adjIdx in adjacentIndices {
                if let adjPayload = chapterCache[adjIdx] {
                    chapterPagesCache[adjIdx] = TextPaginationEngine.paginate(
                        payload: adjPayload,
                        chapterIndex: adjIdx,
                        metrics: latestMetrics,
                        settings: latestSettings,
                        revision: UUID()
                    )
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

        // Immediate neighbors (prev & +1) paginate right away for zero-latency 3-chapter deck transitions.
        let deckNeighbors = immediateTargets + Array(forwardTargets.prefix(1))
        for idx in deckNeighbors {
            Task {
                if let payload = try? await fetchPayloadIfNeeded(at: idx) {
                    if chapterPagesCache[idx] == nil {
                        chapterPagesCache[idx] = TextPaginationEngine.paginate(
                            payload: payload,
                            chapterIndex: idx,
                            metrics: currentLayoutMetrics,
                            settings: settingsStore.settings
                        )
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
