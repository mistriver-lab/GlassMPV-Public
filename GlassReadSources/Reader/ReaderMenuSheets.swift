import SwiftUI
import WebKit

public struct ReaderCatalogSheet: View {
    public let bookTitle: String
    public let chapters: [ChapterItem]
    public let currentChapterIndex: Int
    public let onSelectChapter: (Int) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var reversed = false

    public var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                List {
                    let displayList = reversed ? Array(chapters.reversed()) : chapters
                    ForEach(displayList) { chapter in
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
                .onAppear {
                    proxy.scrollTo(currentChapterIndex, anchor: .center)
                }
            }
            .navigationTitle("\(bookTitle) · 共 \(chapters.count) 章")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(reversed ? "正序" : "倒序") {
                        reversed.toggle()
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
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
                    settingsStore.settings.fontSize = max(14, settingsStore.settings.fontSize - 1)
                } label: {
                    Text("A-")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                }
                Button {
                    settingsStore.settings.fontSize = min(30, settingsStore.settings.fontSize + 1)
                } label: {
                    Text("A+")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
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
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var spacingSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("行距与页边距")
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
                Text("边距")
                    .font(.subheadline)
                Slider(value: $settingsStore.settings.horizontalMargin, in: 14...36, step: 2)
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
