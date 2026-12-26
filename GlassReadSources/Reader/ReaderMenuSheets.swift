import SwiftUI
import WebKit

public struct ReaderCatalogSheet: View {
    public let bookTitle: String
    public let chapters: [ChapterItem]
    public let currentChapterIndex: Int
    public let cachedItemIds: Set<String>
    public let onSelectChapter: (Int) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var reversed = false
    @State private var searchText = ""

    public init(
        bookTitle: String,
        chapters: [ChapterItem],
        currentChapterIndex: Int,
        cachedItemIds: Set<String> = [],
        onSelectChapter: @escaping (Int) -> Void
    ) {
        self.bookTitle = bookTitle
        self.chapters = chapters
        self.currentChapterIndex = currentChapterIndex
        self.cachedItemIds = cachedItemIds
        self.onSelectChapter = onSelectChapter
    }

    private var filteredChapters: [ChapterItem] {
        let matched = ReaderChapterWindowNavigator.filterChapters(chapters, query: searchText)
        return reversed ? Array(matched.reversed()) : matched
    }

    public var body: some View {
        NavigationStack {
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
            .navigationTitle("\(bookTitle) · 共 \(chapters.count) 章")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

public struct ReaderAppearanceDock: View {
    @ObservedObject public var settingsStore: ReaderSettingsStore
    public let onClose: () -> Void

    @State private var showMoreOptions = false

    public init(
        settingsStore: ReaderSettingsStore,
        onClose: @escaping () -> Void
    ) {
        self.settingsStore = settingsStore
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
        VStack(spacing: 14) {
            HStack(spacing: 10) {
                Text("排版与翻页")
                    .font(.subheadline.weight(.semibold))
                Text("\(Int(settingsStore.settings.fontSize)) pt")
                    .font(.caption.monospacedDigit().weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.secondary.opacity(0.12), in: Capsule())
                Spacer()
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showMoreOptions.toggle()
                    }
                } label: {
                    Label(showMoreOptions ? "收起" : "更多", systemImage: showMoreOptions ? "chevron.down" : "slider.horizontal.3")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)

                Button("完成", action: onClose)
                    .font(.subheadline.weight(.semibold))
            }

            // Brightness control row (independent reader brightness + follow system)
            HStack(spacing: 10) {
                Image(systemName: "sun.min")
                    .font(.caption)
                    .foregroundStyle(.secondary)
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
                Image(systemName: "sun.max")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Button {
                    settingsStore.settings.followSystemBrightness.toggle()
                } label: {
                    Text(settingsStore.settings.followSystemBrightness ? "跟随系统" : "独立亮度")
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(
                            settingsStore.settings.followSystemBrightness ? Color.accentColor.opacity(0.16) : Color.secondary.opacity(0.12),
                            in: Capsule()
                        )
                        .foregroundStyle(settingsStore.settings.followSystemBrightness ? Color.accentColor : .secondary)
                }
                .buttonStyle(.plain)
            }

            // Live font size stepper + slider (non-blocking WeRead / Fanqie style)
            HStack(spacing: 10) {
                Button {
                    settingsStore.settings.stepFontSize(by: -1)
                } label: {
                    Text("A-")
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 48, height: 34)
                        .background(Color.secondary.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
                        .contentShape(RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
                .disabled(settingsStore.settings.fontSize <= ReaderSettings.minFontSize)

                Slider(
                    value: fontSizeBinding,
                    in: ReaderSettings.minFontSize...ReaderSettings.maxFontSize,
                    step: 1
                )

                Button {
                    settingsStore.settings.stepFontSize(by: 1)
                } label: {
                    Text("A+")
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 48, height: 34)
                        .background(Color.secondary.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
                        .contentShape(RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
                .disabled(settingsStore.settings.fontSize >= ReaderSettings.maxFontSize)
            }

            // Typography presets
            HStack(spacing: 8) {
                ForEach(ReaderTypographyPreset.allCases) { preset in
                    let selected = settingsStore.settings.matchedPreset == preset
                    Button {
                        settingsStore.settings.applyPreset(preset)
                    } label: {
                        Text(preset.displayName)
                            .font(.caption.weight(selected ? .semibold : .regular))
                            .frame(maxWidth: .infinity, minHeight: 30)
                            .background(
                                selected ? Color.accentColor.opacity(0.16) : Color.secondary.opacity(0.10),
                                in: RoundedRectangle(cornerRadius: 9)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 9)
                                    .stroke(selected ? Color.accentColor : Color.clear, lineWidth: 1.1)
                            )
                            .contentShape(RoundedRectangle(cornerRadius: 9))
                    }
                    .buttonStyle(.plain)
                }
            }

            // Theme swatches
            HStack(spacing: 10) {
                ForEach(ReaderTheme.allCases) { theme in
                    let selected = settingsStore.settings.theme == theme
                    Button {
                        settingsStore.settings.theme = theme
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
                        }
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }

            // Page turn mode row
            HStack(spacing: 8) {
                ForEach(PageTurnMode.allCases) { mode in
                    let selected = settingsStore.settings.pageTurnMode == mode
                    Button {
                        settingsStore.settings.pageTurnMode = mode
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: mode.iconName)
                                .font(.caption)
                            Text(mode.displayName)
                                .font(.caption.weight(selected ? .semibold : .regular))
                        }
                        .frame(maxWidth: .infinity, minHeight: 34)
                        .background(
                            selected ? Color.accentColor.opacity(0.16) : Color.secondary.opacity(0.10),
                            in: RoundedRectangle(cornerRadius: 10)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10)
                                .stroke(selected ? Color.accentColor : Color.clear, lineWidth: 1.1)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
                }
            }

            if showMoreOptions {
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 8) {
                            ForEach(ReaderFontStyle.allCases) { style in
                                let selected = settingsStore.settings.fontStyle == style
                                Button {
                                    settingsStore.settings.fontStyle = style
                                } label: {
                                    Text(style.displayName)
                                        .font(.caption.weight(selected ? .semibold : .regular))
                                        .frame(maxWidth: .infinity, minHeight: 32)
                                        .background(
                                            selected ? Color.accentColor.opacity(0.16) : Color.secondary.opacity(0.10),
                                            in: RoundedRectangle(cornerRadius: 9)
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 9)
                                                .stroke(selected ? Color.accentColor : Color.clear, lineWidth: 1.1)
                                        )
                                        .contentShape(RoundedRectangle(cornerRadius: 9))
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        HStack {
                            Text("行距")
                                .font(.caption)
                                .frame(width: 34, alignment: .leading)
                            Slider(value: $settingsStore.settings.lineSpacing, in: 4...20, step: 1)
                            Text("\(Int(settingsStore.settings.lineSpacing))")
                                .font(.caption.monospacedDigit())
                                .frame(width: 26, alignment: .trailing)
                        }

                        HStack {
                            Text("段距")
                                .font(.caption)
                                .frame(width: 34, alignment: .leading)
                            Slider(value: $settingsStore.settings.paragraphSpacing, in: 6...28, step: 2)
                            Text("\(Int(settingsStore.settings.paragraphSpacing))")
                                .font(.caption.monospacedDigit())
                                .frame(width: 26, alignment: .trailing)
                        }

                        HStack {
                            Text("边距")
                                .font(.caption)
                                .frame(width: 34, alignment: .leading)
                            Slider(value: $settingsStore.settings.horizontalMargin, in: 12...36, step: 2)
                            Text("\(Int(settingsStore.settings.horizontalMargin))")
                                .font(.caption.monospacedDigit())
                                .frame(width: 26, alignment: .trailing)
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("点击翻页热区")
                                    .font(.caption.weight(.medium))
                                Spacer()
                                Text(settingsStore.settings.tapZoneMode.shortHint)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            HStack(spacing: 8) {
                                ForEach(ReaderTapZoneMode.allCases) { zone in
                                    let selected = settingsStore.settings.tapZoneMode == zone
                                    Button {
                                        settingsStore.settings.tapZoneMode = zone
                                    } label: {
                                        Text(zone.displayName)
                                            .font(.caption.weight(selected ? .semibold : .regular))
                                            .frame(maxWidth: .infinity, minHeight: 30)
                                            .background(
                                                selected ? Color.accentColor.opacity(0.16) : Color.secondary.opacity(0.10),
                                                in: RoundedRectangle(cornerRadius: 9)
                                            )
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 9)
                                                    .stroke(selected ? Color.accentColor : Color.clear, lineWidth: 1.1)
                                            )
                                            .contentShape(RoundedRectangle(cornerRadius: 9))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }

                        Toggle("阅读常亮（防自动熄屏）", isOn: $settingsStore.settings.keepScreenAwake)
                            .font(.caption)
                        Toggle("段首缩进两字符", isOn: $settingsStore.settings.firstLineIndent)
                            .font(.caption)
                        Toggle("显示正文段评计数与神评", isOn: $settingsStore.settings.showParagraphComments)
                            .font(.caption)
                        Toggle("显示章末「本章说」入口", isOn: $settingsStore.settings.showChapterReview)
                            .font(.caption)
                    }
                }
                .frame(maxHeight: 210)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 18)
        .background(
            .ultraThinMaterial,
            in: UnevenRoundedRectangle(
                topLeadingRadius: 22,
                bottomLeadingRadius: 0,
                bottomTrailingRadius: 0,
                topTrailingRadius: 22,
                style: .continuous
            )
        )
        .shadow(color: .black.opacity(0.14), radius: 14, y: -4)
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
                    } label: {
                        Text(style.displayName)
                            .font(.subheadline.weight(selected ? .semibold : .regular))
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
            HStack(spacing: 10) {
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
