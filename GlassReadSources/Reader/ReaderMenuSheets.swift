import SwiftUI
import WebKit

public struct ReaderCatalogSheet: View {
    public let bookTitle: String
    public let bookSource: String
    public let bookId: String
    public let chapters: [ChapterItem]
    public let currentChapterIndex: Int
    public let cachedItemIds: Set<String>
    public let bookmarks: [ReaderBookmark]
    public let highlights: [ReaderHighlightNote]
    public let onSelectChapter: (Int) -> Void
    public let onSelectBookmark: ((ReaderBookmark) -> Void)?
    public let onDeleteBookmark: ((ReaderBookmark) -> Void)?
    public let onSelectHighlight: ((ReaderHighlightNote) -> Void)?
    public let onDeleteHighlight: ((ReaderHighlightNote) -> Void)?
    public let onSelectSearchHit: ((OfflineChapterCache.CachedChapterSearchHit) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var selectedTab: Int = 0
    @State private var reversed = false
    @State private var searchText = ""
    @State private var fullTextQuery = ""
    @State private var fullTextHits: [OfflineChapterCache.CachedChapterSearchHit] = []
    @State private var isSearchingFullText = false
    @State private var hasSearchedFullText = false

    public init(
        bookTitle: String,
        bookSource: String = "",
        bookId: String = "",
        chapters: [ChapterItem],
        currentChapterIndex: Int,
        cachedItemIds: Set<String> = [],
        bookmarks: [ReaderBookmark] = [],
        highlights: [ReaderHighlightNote] = [],
        onSelectChapter: @escaping (Int) -> Void,
        onSelectBookmark: ((ReaderBookmark) -> Void)? = nil,
        onDeleteBookmark: ((ReaderBookmark) -> Void)? = nil,
        onSelectHighlight: ((ReaderHighlightNote) -> Void)? = nil,
        onDeleteHighlight: ((ReaderHighlightNote) -> Void)? = nil,
        onSelectSearchHit: ((OfflineChapterCache.CachedChapterSearchHit) -> Void)? = nil
    ) {
        self.bookTitle = bookTitle
        self.bookSource = bookSource
        self.bookId = bookId
        self.chapters = chapters
        self.currentChapterIndex = currentChapterIndex
        self.cachedItemIds = cachedItemIds
        self.bookmarks = bookmarks
        self.highlights = highlights
        self.onSelectChapter = onSelectChapter
        self.onSelectBookmark = onSelectBookmark
        self.onDeleteBookmark = onDeleteBookmark
        self.onSelectHighlight = onSelectHighlight
        self.onDeleteHighlight = onDeleteHighlight
        self.onSelectSearchHit = onSelectSearchHit
    }

    private var filteredChapters: [ChapterItem] {
        let matched = ReaderChapterWindowNavigator.filterChapters(chapters, query: searchText)
        return reversed ? Array(matched.reversed()) : matched
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("视图", selection: $selectedTab) {
                    Text("目录(\(chapters.count))").tag(0)
                    Text("书签(\(bookmarks.count))").tag(1)
                    Text("笔记(\(highlights.count))").tag(2)
                    Text("全文搜").tag(3)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)

                if selectedTab == 0 {
                    ScrollViewReader { proxy in
                        List {
                            ForEach(filteredChapters) { chapter in
                                Button {
                                    if !chapter.isVolume {
                                        onSelectChapter(chapter.index)
                                        dismiss()
                                    }
                                } label: {
                                    HStack(spacing: 10) {
                                        Text(chapter.title)
                                            .font(chapter.isVolume ? .subheadline.weight(.semibold) : .body)
                                            .foregroundStyle(
                                                chapter.index == currentChapterIndex
                                                    ? Color.accentColor
                                                    : (chapter.isVolume ? .secondary : .primary)
                                            )
                                            .lineLimit(1)
                                        Spacer()
                                        if cachedItemIds.contains(chapter.itemId) {
                                            Text("已缓存")
                                                .font(.caption2)
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 2)
                                                .background(Color.green.opacity(0.14), in: Capsule())
                                                .foregroundStyle(.green)
                                        }
                                        if chapter.index == currentChapterIndex {
                                            Text("当前")
                                                .font(.caption2.weight(.semibold))
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(Color.accentColor.opacity(0.14), in: Capsule())
                                                .foregroundStyle(Color.accentColor)
                                        }
                                    }
                                }
                                .id(chapter.index)
                            }
                        }
                        .listStyle(.plain)
                        .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索章节名或章号")
                        .onAppear {
                            proxy.scrollTo(currentChapterIndex, anchor: .center)
                        }
                        .toolbar {
                            ToolbarItemGroup(placement: .topBarLeading) {
                                Button(reversed ? "正序" : "倒序") {
                                    reversed.toggle()
                                }
                                Button("定位当前") {
                                    searchText = ""
                                    withAnimation {
                                        proxy.scrollTo(currentChapterIndex, anchor: .center)
                                    }
                                }
                            }
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("关闭") { dismiss() }
                            }
                        }
                    }
                } else if selectedTab == 1 {
                    if bookmarks.isEmpty {
                        VStack(spacing: 10) {
                            Spacer()
                            Image(systemName: "bookmark.slash")
                                .font(.system(size: 36))
                                .foregroundStyle(.secondary)
                            Text("本书还没有书签")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Text("在阅读页轻点屏幕中央，点击右上角书签图标即可添加")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                            Spacer()
                        }
                        .padding()
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("关闭") { dismiss() }
                            }
                        }
                    } else {
                        List {
                            ForEach(bookmarks) { bm in
                                Button {
                                    onSelectBookmark?(bm)
                                    dismiss()
                                } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(bm.chapterTitle)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Text(bm.excerpt)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                        Text(bm.createdAt.formatted(date: .abbreviated, time: .shortened))
                                            .font(.caption2)
                                            .foregroundStyle(.tertiary)
                                    }
                                    .padding(.vertical, 3)
                                }
                                .swipeActions(edge: .trailing) {
                                    Button(role: .destructive) {
                                        onDeleteBookmark?(bm)
                                    } label: {
                                        Label("删除", systemImage: "trash")
                                    }
                                }
                            }
                        }
                        .listStyle(.plain)
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("关闭") { dismiss() }
                            }
                        }
                    }
                } else if selectedTab == 2 {
                    highlightsTabBody
                } else {
                    fullTextSearchTabBody
                }
            }
            .navigationTitle("\(bookTitle)")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    @ViewBuilder
    private var highlightsTabBody: some View {
        if highlights.isEmpty {
            VStack(spacing: 10) {
                Spacer()
                Image(systemName: "highlighter")
                    .font(.system(size: 36))
                    .foregroundStyle(.secondary)
                Text("还没有划线与笔记")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text("在阅读页长按任意句子即可多色划线、复制或写想法")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                Spacer()
            }
            .padding()
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
        } else {
            List {
                ForEach(highlights) { hl in
                    Button {
                        onSelectHighlight?(hl)
                        dismiss()
                    } label: {
                        HStack(alignment: .top, spacing: 10) {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(Color(uiColor: hl.color.uiColor))
                                .frame(width: 4)
                                .padding(.vertical, 2)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(hl.chapterTitle)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Text(hl.excerpt)
                                    .font(.subheadline)
                                    .foregroundStyle(.primary)
                                    .lineLimit(3)
                                if !hl.note.isEmpty {
                                    Text("想法：\(hl.note)")
                                        .font(.caption)
                                        .foregroundStyle(Color.accentColor)
                                        .lineLimit(3)
                                }
                                Text(hl.createdAt.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            onDeleteHighlight?(hl)
                        } label: {
                            Label("删除", systemImage: "trash")
                        }
                    }
                }
            }
            .listStyle(.plain)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }

    private var fullTextSearchTabBody: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("检索已缓存章节正文关键词（人物/招式/情节）", text: $fullTextQuery)
                    .submitLabel(.search)
                    .onSubmit {
                        Task { await runFullTextSearch() }
                    }
                if !fullTextQuery.isEmpty {
                    Button {
                        fullTextQuery = ""
                        fullTextHits = []
                        hasSearchedFullText = false
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                Button("搜索") {
                    Task { await runFullTextSearch() }
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(fullTextQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSearchingFullText)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Divider()

            if isSearchingFullText {
                VStack(spacing: 10) {
                    Spacer()
                    ProgressView()
                    Text("正在检索 \(cachedItemIds.count) 个已缓存章节...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            } else if fullTextHits.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.system(size: 34))
                        .foregroundStyle(.secondary)
                    Text(hasSearchedFullText ? "未在已缓存章节中匹配到「\(fullTextQuery)」" : "全文检索已缓存正文")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text("已缓存 \(cachedItemIds.count)/\(chapters.count) 章，建议先离线缓存更多章节以扩大检索范围")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                    Spacer()
                }
            } else {
                List(fullTextHits) { hit in
                    Button {
                        onSelectSearchHit?(hit)
                        dismiss()
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(hit.chapterTitle)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.accentColor)
                                .lineLimit(1)
                            Text("…\(hit.snippet)…")
                                .font(.subheadline)
                                .foregroundStyle(.primary)
                                .lineLimit(3)
                        }
                        .padding(.vertical, 3)
                    }
                }
                .listStyle(.plain)
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("关闭") { dismiss() }
            }
        }
    }

    private func runFullTextSearch() async {
        let q = fullTextQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !bookId.isEmpty else { return }
        isSearchingFullText = true
        hasSearchedFullText = true
        let hits = await OfflineChapterCache.shared.searchCachedChapters(
            source: bookSource,
            bookId: bookId,
            chapters: chapters,
            query: q
        )
        fullTextHits = hits
        isSearchingFullText = false
    }
}

public struct ReaderAppearanceDock: View {
    @ObservedObject public var settingsStore: ReaderSettingsStore
    @ObservedObject private var fontDownloader = ReaderDynamicFontDownloader.shared
    public let bottomSafeArea: CGFloat
    public let onOpenMoreSettings: () -> Void
    public let onClose: () -> Void

    public init(
        settingsStore: ReaderSettingsStore,
        bottomSafeArea: CGFloat = 0,
        onOpenMoreSettings: @escaping () -> Void = {},
        onClose: @escaping () -> Void
    ) {
        self.settingsStore = settingsStore
        self.bottomSafeArea = bottomSafeArea
        self.onOpenMoreSettings = onOpenMoreSettings
        self.onClose = onClose
    }

    private var fontSizeBinding: Binding<CGFloat> {
        Binding(
            get: { settingsStore.settings.fontSize },
            set: { newValue in
                let clamped = ReaderSettings.clampedFontSize(newValue)
                if abs(settingsStore.settings.fontSize - clamped) >= 0.5 {
                    settingsStore.settings.fontSize = clamped
                }
            }
        )
    }

    public var body: some View {
        VStack(spacing: 13) {
            // Subtle iOS sheet grabber indicating swipe-down dismissal
            Capsule()
                .fill(Color.primary.opacity(0.22))
                .frame(width: 36, height: 4)
                .padding(.top, -2)

            HStack(spacing: 10) {
                Text("排版与翻页")
                    .font(.subheadline.weight(.semibold))
                Text("\(Int(settingsStore.settings.fontSize)) pt")
                    .font(.caption.monospacedDigit().weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.secondary.opacity(0.14), in: Capsule())
                Spacer()
                HStack(spacing: 8) {
                    Button {
                        GlassHaptics.light()
                        onOpenMoreSettings()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "slider.horizontal.3")
                                .font(.caption2.weight(.semibold))
                            Text("更多")
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6.5)
                        .background(Color.primary.opacity(0.09), in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(GlassReadPressButtonStyle())

                    Button {
                        GlassHaptics.light()
                        onClose()
                    } label: {
                        Text("完成")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(GlassReadPalette.accent)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6.5)
                            .background(GlassReadPalette.accentSoft, in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(GlassReadPressButtonStyle())
                }
            }

            // Brightness & OLED Anti-Flicker (DC-like white-point reduction) control
            VStack(spacing: 8) {
                HStack(spacing: 10) {
                    Image(systemName: "sun.min")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if settingsStore.settings.oledAntiFlickerEnabled {
                        // In OLED anti-flicker mode, slider directly controls software white-point dimming (inverse feel: right = brighter)
                        Slider(
                            value: Binding(
                                get: { 1.0 - settingsStore.settings.oledWhitePointReduction },
                                set: { newVal in
                                    settingsStore.settings.oledWhitePointReduction = min(0.75, max(0.0, 1.0 - newVal))
                                }
                            ),
                            in: 0.25...1.0
                        )
                        .tint(GlassReadPalette.accent)
                    } else {
                        Slider(
                            value: Binding(
                                get: { settingsStore.settings.customBrightness },
                                set: { newVal in
                                    settingsStore.settings.followSystemBrightness = false
                                    settingsStore.settings.customBrightness = ReaderSettings.clampedBrightness(newVal)
                                }
                            ),
                            in: ReaderSettings.minBrightness...ReaderSettings.maxBrightness
                        )
                        .tint(GlassReadPalette.accent)
                    }
                    Image(systemName: "sun.max")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Button {
                        GlassHaptics.light()
                        if settingsStore.settings.oledAntiFlickerEnabled {
                            settingsStore.settings.oledAntiFlickerEnabled = false
                        } else {
                            settingsStore.settings.applyOLEDEyeCarePreset(isDarkEnvironment: settingsStore.settings.theme.isDark)
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "eye.fill")
                                .font(.caption2)
                            Text(settingsStore.settings.oledAntiFlickerEnabled ? "OLED护眼开" : "OLED护眼")
                                .font(.caption2.weight(.semibold))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(
                            settingsStore.settings.oledAntiFlickerEnabled ? Color.green.opacity(0.20) : Color.secondary.opacity(0.14),
                            in: Capsule()
                        )
                        .foregroundStyle(settingsStore.settings.oledAntiFlickerEnabled ? .green : .secondary)
                    }
                    .buttonStyle(.plain)
                }

                if settingsStore.settings.oledAntiFlickerEnabled {
                    HStack(spacing: 8) {
                        Text("暖光")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Slider(value: $settingsStore.settings.warmColorFilterStrength, in: 0...0.35, step: 0.02)
                            .tint(.orange)
                        Text("\(Int(round(settingsStore.settings.warmColorFilterStrength * 100)))%")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 30, alignment: .trailing)
                    }
                }
            }

            // Live font size stepper + slider (non-blocking WeRead / Fanqie style)
            HStack(spacing: 10) {
                Button {
                    GlassHaptics.light()
                    settingsStore.settings.stepFontSize(by: -1)
                } label: {
                    Text("A-")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 48, height: 34)
                        .background(Color.primary.opacity(0.09), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(GlassReadPressButtonStyle())
                .disabled(settingsStore.settings.fontSize <= ReaderSettings.minFontSize)

                Slider(
                    value: fontSizeBinding,
                    in: ReaderSettings.minFontSize...ReaderSettings.maxFontSize,
                    step: 1
                )
                .tint(GlassReadPalette.accent)

                Button {
                    GlassHaptics.light()
                    settingsStore.settings.stepFontSize(by: 1)
                } label: {
                    Text("A+")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 48, height: 34)
                        .background(Color.primary.opacity(0.09), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(GlassReadPressButtonStyle())
                .disabled(settingsStore.settings.fontSize >= ReaderSettings.maxFontSize)
            }

            // Typography presets
            HStack(spacing: 8) {
                ForEach(ReaderTypographyPreset.allCases) { preset in
                    let selected = settingsStore.settings.matchedPreset == preset
                    Button {
                        GlassHaptics.selection()
                        settingsStore.settings.applyPreset(preset)
                    } label: {
                        Text(preset.displayName)
                            .font(.caption.weight(selected ? .semibold : .regular))
                            .frame(maxWidth: .infinity, minHeight: 30)
                            .background(
                                selected ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.08),
                                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .stroke(selected ? Color.accentColor : Color.clear, lineWidth: 1.1)
                            )
                            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }

            // Theme swatches (scrollable to include OLED Charcoal & OLED Pure Black)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(ReaderTheme.allCases) { theme in
                        let selected = settingsStore.settings.theme == theme
                        Button {
                            GlassHaptics.selection()
                            settingsStore.settings.followSystemAppearance = false
                            settingsStore.settings.theme = theme
                            if theme.isDark {
                                settingsStore.settings.preferredNightTheme = theme
                            } else {
                                settingsStore.settings.preferredDayTheme = theme
                            }
                        } label: {
                            VStack(spacing: 4) {
                                Circle()
                                    .fill(theme.backgroundColor)
                                    .frame(width: 32, height: 32)
                                    .overlay(
                                        Circle()
                                            .stroke(selected ? Color.accentColor : Color.gray.opacity(0.35), lineWidth: selected ? 2.4 : 1)
                                    )
                                Text(theme.displayName)
                                    .font(.caption2)
                                    .foregroundStyle(selected ? Color.accentColor : .secondary)
                                    .lineLimit(1)
                            }
                            .frame(minWidth: 48)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 2)
            }

            // Font family selector (directly visible in main dock with real font preview + on-demand download)
            VStack(alignment: .leading, spacing: 6) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(ReaderFontStyle.allCases) { style in
                            let selected = settingsStore.settings.fontStyle == style
                            let isDownloading = fontDownloader.downloadingStyles.contains(style)
                            Button {
                                GlassHaptics.selection()
                                settingsStore.settings.fontStyle = style
                                fontDownloader.ensureFontAvailableIfNeeded(for: style, forceRetry: true)
                            } label: {
                                HStack(spacing: 4) {
                                    if isDownloading {
                                        ProgressView()
                                            .controlSize(.mini)
                                    }
                                    Text(style.displayName)
                                        .font(Font(style.uiFont(size: 13, weight: selected ? .semibold : .regular)))
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                                .padding(.horizontal, 12)
                                .frame(minHeight: 32)
                                .background(
                                    selected ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.08),
                                    in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .stroke(selected ? Color.accentColor : Color.clear, lineWidth: 1.1)
                                )
                                .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 2)
                }
                if !fontDownloader.statusHint.isEmpty {
                    Text(fontDownloader.statusHint)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            // Page turn mode row
            HStack(spacing: 6) {
                ForEach(PageTurnMode.allCases) { mode in
                    let selected = settingsStore.settings.pageTurnMode == mode
                    Button {
                        GlassHaptics.selection()
                        settingsStore.settings.pageTurnMode = mode
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: mode.iconName)
                                .font(.caption2)
                            Text(mode.displayName)
                                .font(.caption.weight(selected ? .semibold : .regular))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        .frame(maxWidth: .infinity, minHeight: 34)
                        .padding(.horizontal, 2)
                        .background(
                            selected ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.08),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(selected ? Color.accentColor : Color.clear, lineWidth: 1.1)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 16)
        .glassEffect(.regular, in: .rect(cornerRadius: 28))
        .frame(maxWidth: 640)
        .padding(.horizontal, 10)
        .padding(.bottom, max(18, bottomSafeArea + 10))
        .simultaneousGesture(
            DragGesture(minimumDistance: 24)
                .onEnded { value in
                    if value.translation.height > 56 && abs(value.translation.width) < 60 {
                        GlassHaptics.light()
                        onClose()
                    }
                }
        )
    }
}

/// Dedicated native modal sheet for granular typography, tap-zone, OLED eye-care, and text purification controls.
/// Replaces the previous inline dock ScrollView that collapsed inside VStack height negotiation.
public struct ReaderMoreSettingsSheet: View {
    @ObservedObject public var settingsStore: ReaderSettingsStore
    @Environment(\.dismiss) private var dismiss

    public init(settingsStore: ReaderSettingsStore) {
        self.settingsStore = settingsStore
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section("排版精调（实时预览）") {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("行距")
                            Spacer()
                            Text("\(Int(settingsStore.settings.lineSpacing)) pt")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $settingsStore.settings.lineSpacing, in: 4...20, step: 1)
                            .tint(GlassReadPalette.accent)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("段距")
                            Spacer()
                            Text("\(Int(settingsStore.settings.paragraphSpacing)) pt")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $settingsStore.settings.paragraphSpacing, in: 6...28, step: 2)
                            .tint(GlassReadPalette.accent)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("左右页边距")
                            Spacer()
                            Text("\(Int(settingsStore.settings.horizontalMargin)) pt")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $settingsStore.settings.horizontalMargin, in: 12...36, step: 2)
                            .tint(GlassReadPalette.accent)
                    }

                    Toggle("段首缩进两字符", isOn: $settingsStore.settings.firstLineIndent)

                    Button("恢复标准排版参数") {
                        GlassHaptics.light()
                        settingsStore.settings.applyPreset(.standard)
                        settingsStore.settings.firstLineIndent = true
                    }
                    .foregroundStyle(GlassReadPalette.accent)
                }

                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("点击翻页热区")
                            Spacer()
                            Text(settingsStore.settings.tapZoneMode.shortHint)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        HStack(spacing: 8) {
                            ForEach(ReaderTapZoneMode.allCases) { zone in
                                let selected = settingsStore.settings.tapZoneMode == zone
                                Button {
                                    GlassHaptics.selection()
                                    settingsStore.settings.tapZoneMode = zone
                                } label: {
                                    Text(zone.displayName)
                                        .font(.caption.weight(selected ? .semibold : .regular))
                                        .frame(maxWidth: .infinity, minHeight: 32)
                                        .background(
                                            selected ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.12),
                                            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                                .stroke(selected ? Color.accentColor : Color.clear, lineWidth: 1.1)
                                        )
                                        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(.vertical, 2)

                    Toggle("音量键翻页（非听书时生效）", isOn: $settingsStore.settings.volumeKeyPageTurnEnabled)
                    Toggle("阅读常亮（防自动熄屏）", isOn: $settingsStore.settings.keepScreenAwake)
                } header: {
                    Text("翻页与手势")
                } footer: {
                    Text("菜单或排版面板展开时，自动锁定底层翻页、滚动与音量键，点击空白区任意位置即可快速返回沉浸阅读。")
                }

                Section("OLED 护眼与显示") {
                    Toggle("OLED 防频闪（锁高硬件亮度+软件降白点）", isOn: $settingsStore.settings.oledAntiFlickerEnabled)

                    if settingsStore.settings.oledAntiFlickerEnabled {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("硬件亮度下限")
                                Spacer()
                                Text("\(Int(round(settingsStore.settings.oledHardwareBrightnessFloor * 100)))%")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            Slider(value: $settingsStore.settings.oledHardwareBrightnessFloor, in: 0.35...0.70, step: 0.05)
                                .tint(GlassReadPalette.emerald)
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("暖色温滤镜")
                            Spacer()
                            Text("\(Int(round(settingsStore.settings.warmColorFilterStrength * 100)))%")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $settingsStore.settings.warmColorFilterStrength, in: 0...0.35, step: 0.02)
                            .tint(.orange)
                    }

                    Toggle("跟随系统深浅色自动切换日/夜间", isOn: $settingsStore.settings.followSystemAppearance)

                    HStack {
                        Text("护眼休息提醒")
                        Spacer()
                        HStack(spacing: 6) {
                            ForEach([0, 30, 45, 60], id: \.self) { mins in
                                let active = settingsStore.settings.eyeRestReminderMinutes == mins
                                Button(mins == 0 ? "关" : "\(mins)分") {
                                    GlassHaptics.selection()
                                    settingsStore.settings.eyeRestReminderMinutes = mins
                                }
                                .font(.caption2.weight(active ? .semibold : .regular))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(active ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.12), in: Capsule())
                                .foregroundStyle(active ? Color.accentColor : .secondary)
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                Section("纸感质感与自动阅读") {
                    Toggle("日间微颗粒纸纹质感", isOn: $settingsStore.settings.paperTextureEnabled)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("分页自动翻页间隔")
                            Spacer()
                            Text("\(Int(settingsStore.settings.autoTurnIntervalSeconds)) 秒/页")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $settingsStore.settings.autoTurnIntervalSeconds, in: 2...30, step: 1)
                            .tint(GlassReadPalette.accent)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("滚动自动阅读速度")
                            Spacer()
                            Text("\(Int(settingsStore.settings.autoScrollPointsPerSecond)) pt/s")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $settingsStore.settings.autoScrollPointsPerSecond, in: 15...160, step: 5)
                            .tint(GlassReadPalette.accent)
                    }
                }

                Section("正文净化与社区互动") {
                    Toggle("正文智能净化（去重复标题与广告行）", isOn: $settingsStore.settings.purifyContentEnabled)
                    Toggle("繁体中文显示", isOn: $settingsStore.settings.traditionalChineseEnabled)
                    Toggle("显示正文段评计数与神评", isOn: $settingsStore.settings.showParagraphComments)
                    Toggle("显示章末「本章说」入口", isOn: $settingsStore.settings.showChapterReview)
                }
            }
            .navigationTitle("更多阅读设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") {
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }
}

public struct ReaderAppearanceSheet: View {
    @ObservedObject public var settingsStore: ReaderSettingsStore

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    fontSizeSection
                    fontFamilySection
                    spacingSection
                    themeSection
                    pageTurnSection
                    communityToggleSection
                }
                .padding(20)
            }
            .navigationTitle("阅读排版与翻页")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private var fontSizeSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("字号 · \(Int(settingsStore.settings.fontSize)) pt")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Button {
                    settingsStore.settings.stepFontSize(by: -1)
                } label: {
                    Text("A-")
                        .font(.headline)
                        .frame(width: 56, height: 40)
                        .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                        .contentShape(RoundedRectangle(cornerRadius: 12))
                }
                Slider(
                    value: Binding(
                        get: { settingsStore.settings.fontSize },
                        set: { settingsStore.settings.fontSize = ReaderSettings.clampedFontSize($0) }
                    ),
                    in: ReaderSettings.minFontSize...ReaderSettings.maxFontSize,
                    step: 1
                )
                Button {
                    settingsStore.settings.stepFontSize(by: 1)
                } label: {
                    Text("A+")
                        .font(.headline)
                        .frame(width: 56, height: 40)
                        .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                        .contentShape(RoundedRectangle(cornerRadius: 12))
                }
            }
            .buttonStyle(.plain)
        }
    }

    private var fontFamilySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("字体")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                ForEach(ReaderFontStyle.allCases) { style in
                    let selected = settingsStore.settings.fontStyle == style
                    Button {
                        settingsStore.settings.fontStyle = style
                        ReaderDynamicFontDownloader.shared.ensureFontAvailableIfNeeded(for: style, forceRetry: true)
                    } label: {
                        Text(style.displayName)
                            .font(Font(style.uiFont(size: 14, weight: selected ? .semibold : .regular)))
                            .frame(maxWidth: .infinity, minHeight: 38)
                            .background(
                                selected ? Color.accentColor.opacity(0.16) : Color.secondary.opacity(0.10),
                                in: RoundedRectangle(cornerRadius: 10)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 10)
                                    .stroke(selected ? Color.accentColor : Color.clear, lineWidth: 1.2)
                            )
                            .contentShape(RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var spacingSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("行距、段距与页边距")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            HStack {
                Text("行距")
                    .font(.subheadline)
                Slider(value: $settingsStore.settings.lineSpacing, in: 4...20, step: 1)
                Text("\(Int(settingsStore.settings.lineSpacing))")
                    .font(.caption.monospacedDigit())
                    .frame(width: 28)
            }
            HStack {
                Text("段距")
                    .font(.subheadline)
                Slider(value: $settingsStore.settings.paragraphSpacing, in: 6...28, step: 2)
                Text("\(Int(settingsStore.settings.paragraphSpacing))")
                    .font(.caption.monospacedDigit())
                    .frame(width: 28)
            }
            HStack {
                Text("边距")
                    .font(.subheadline)
                Slider(value: $settingsStore.settings.horizontalMargin, in: 12...36, step: 2)
                Text("\(Int(settingsStore.settings.horizontalMargin))")
                    .font(.caption.monospacedDigit())
                    .frame(width: 28)
            }
            Toggle("段首缩进两字符", isOn: $settingsStore.settings.firstLineIndent)
                .font(.subheadline)
        }
    }

    private var themeSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("主题纸色（微信读书风）")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                ForEach(ReaderTheme.allCases) { theme in
                    let selected = settingsStore.settings.theme == theme
                    Button {
                        settingsStore.settings.theme = theme
                    } label: {
                        VStack(spacing: 6) {
                            Circle()
                                .fill(theme.backgroundColor)
                                .frame(width: 38, height: 38)
                                .overlay(
                                    Circle()
                                        .stroke(selected ? Color.accentColor : Color.gray.opacity(0.35), lineWidth: selected ? 2.4 : 1)
                                )
                            Text(theme.displayName)
                                .font(.caption2)
                                .foregroundStyle(selected ? Color.accentColor : .secondary)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var pageTurnSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("翻页效果")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                ForEach(PageTurnMode.allCases) { mode in
                    let selected = settingsStore.settings.pageTurnMode == mode
                    Button {
                        settingsStore.settings.pageTurnMode = mode
                    } label: {
                        VStack(spacing: 4) {
                            Image(systemName: mode.iconName)
                                .font(.body)
                            Text(mode.displayName)
                                .font(.caption)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .background(
                            selected ? Color.accentColor.opacity(0.16) : Color.secondary.opacity(0.10),
                            in: RoundedRectangle(cornerRadius: 12)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12)
                                .stroke(selected ? Color.accentColor : Color.clear, lineWidth: 1.2)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var communityToggleSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("社区互动")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            Toggle("显示正文段评计数与神评", isOn: $settingsStore.settings.showParagraphComments)
                .font(.subheadline)
            Toggle("显示章末「本章说」入口", isOn: $settingsStore.settings.showChapterReview)
                .font(.subheadline)
        }
    }
}

public struct CommentWebSheet: View {
    public let url: URL
    public let title: String
    @Environment(\.dismiss) private var dismiss

    public var body: some View {
        NavigationStack {
            SimpleWebView(url: url)
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("完成") { dismiss() }
                    }
                }
        }
    }
}

public struct SimpleWebView: UIViewRepresentable {
    public let url: URL

    public func makeUIView(context: Context) -> WKWebView {
        let web = WKWebView()
        web.load(URLRequest(url: url))
        return web
    }

    public func updateUIView(_ uiView: WKWebView, context: Context) {}
}

public struct ReaderTTSSettingsSheet: View {
    @ObservedObject public var ttsService: TTSPlayerService
    @Environment(\.dismiss) private var dismiss
    private let chineseVoices = TTSPlayerService.availableChineseVoices()

    public init(ttsService: TTSPlayerService = .shared) {
        self.ttsService = ttsService
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section("语音引擎与语速") {
                    Picker("引擎模式", selection: $ttsService.settings.mode) {
                        ForEach(TTSEngineMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }

                    HStack {
                        Text("语速")
                        Slider(value: $ttsService.settings.speechRate, in: 0.5...2.2, step: 0.1)
                        Text(String(format: "%.1fx", ttsService.settings.speechRate))
                            .font(.caption.monospacedDigit())
                            .frame(width: 38)
                    }

                    Toggle("朗读章节标题", isOn: $ttsService.settings.readChapterTitle)
                }

                Section("定时关闭") {
                    HStack(spacing: 8) {
                        ForEach([0, 15, 30, 45, 60], id: \.self) { mins in
                            Button(mins == 0 ? "关闭" : "\(mins)分") {
                                ttsService.setSleepTimer(minutes: mins)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                    if ttsService.remainingTimerSeconds > 0 {
                        LabeledContent("剩余定时", value: ttsService.formattedRemainingTimer)
                    }
                }

                if ttsService.settings.mode == .system {
                    Section("系统中文音色") {
                        Picker("选择音色", selection: $ttsService.settings.systemVoiceIdentifier) {
                            Text("自动选择中文").tag("")
                            ForEach(chineseVoices) { voice in
                                Text("\(voice.name)（\(voice.qualityLabel)）").tag(voice.id)
                            }
                        }
                    }
                } else {
                    Section {
                        TextField("URL 模板（支持 {{speakText}} / {{speakSpeed}}）", text: $ttsService.settings.httpTTSUrlTemplate, axis: .vertical)
                            .lineLimit(2...4)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        TextField("可选 Headers JSON", text: $ttsService.settings.httpTTSHeadersJSON, axis: .vertical)
                            .lineLimit(2...3)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    } header: {
                        Text("HttpTTS 配置")
                    } footer: {
                        Text("兼容轻阅读 / Legado HttpTTS 模板；如请求失败将自动回退系统语音。")
                    }
                }
            }
            .navigationTitle("听书设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}
