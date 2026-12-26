import UIKit

/// Single source of truth for reader page geometry shared by both
/// `TextPaginationEngine` and `ReaderPageViewController` (Readium-style viewport contract).
public struct ReaderLayoutMetrics: Equatable, Sendable {
    public static let headerTopPadding: CGFloat = 6
    public static let headerHeight: CGFloat = 18
    public static let headerBottomSpacing: CGFloat = 12
    public static let textBottomSpacing: CGFloat = 10
    public static let reviewTopSpacing: CGFloat = 12
    public static let reviewButtonHeight: CGFloat = 38
    public static let reviewBottomSpacing: CGFloat = 10
    public static let footerHeight: CGFloat = 16
    public static let footerBottomPadding: CGFloat = 6
    public static let paginationSafetyBuffer: CGFloat = 4

    public let containerSize: CGSize
    public let safeTop: CGFloat
    public let safeBottom: CGFloat
    public let safeLeft: CGFloat
    public let safeRight: CGFloat
    public let horizontalMargin: CGFloat

    public init(
        containerSize: CGSize,
        safeTop: CGFloat = 0,
        safeBottom: CGFloat = 0,
        safeLeft: CGFloat = 0,
        safeRight: CGFloat = 0,
        horizontalMargin: CGFloat
    ) {
        self.containerSize = containerSize
        self.safeTop = max(0, safeTop)
        self.safeBottom = max(0, safeBottom)
        self.safeLeft = max(0, safeLeft)
        self.safeRight = max(0, safeRight)
        self.horizontalMargin = max(8, horizontalMargin)
    }

    public init(
        containerSize: CGSize,
        safeAreaInsets: UIEdgeInsets,
        horizontalMargin: CGFloat
    ) {
        self.init(
            containerSize: containerSize,
            safeTop: safeAreaInsets.top,
            safeBottom: safeAreaInsets.bottom,
            safeLeft: safeAreaInsets.left,
            safeRight: safeAreaInsets.right,
            horizontalMargin: horizontalMargin
        )
    }

    /// Exact width available to `UITextView` inside safe area + horizontal margins.
    public var textWidth: CGFloat {
        max(160, containerSize.width - safeLeft - safeRight - horizontalMargin * 2)
    }

    /// Exact vertical chrome reserved above the body `UITextView`.
    public var topChromeHeight: CGFloat {
        safeTop + Self.headerTopPadding + Self.headerHeight + Self.headerBottomSpacing
    }

    /// Exact vertical chrome reserved below the body `UITextView` on a standard page.
    public var standardBottomChromeHeight: CGFloat {
        Self.textBottomSpacing + Self.footerHeight + Self.footerBottomPadding + safeBottom
    }

    /// Extra vertical space reserved when the last page renders the chapter-review CTA button.
    public var reviewExtraReservedHeight: CGFloat {
        Self.reviewTopSpacing + Self.reviewButtonHeight + Self.reviewBottomSpacing - Self.textBottomSpacing
    }

    /// Exact text container height on a standard page (with a small buffer against descender clipping).
    public var standardTextHeight: CGFloat {
        max(140, containerSize.height - topChromeHeight - standardBottomChromeHeight - Self.paginationSafetyBuffer)
    }

    /// Exact text container height on the last page when the chapter-review CTA is visible.
    public var lastPageWithReviewTextHeight: CGFloat {
        max(100, standardTextHeight - reviewExtraReservedHeight)
    }
}

@MainActor
public struct ReaderPageSlice {
    public let chapterIndex: Int
    public let pageIndex: Int
    public let totalPages: Int
    public let chapterTitle: String
    public let attributedText: NSAttributedString
    public let charLocation: Int
    public let charLength: Int
    public let chapterReviewUrl: String?
    public let paginationRevision: UUID

    public var isLastPageOfChapter: Bool {
        pageIndex == max(0, totalPages - 1)
    }

    public var showsChapterReviewButton: Bool {
        isLastPageOfChapter && chapterReviewUrl != nil
    }
}

@MainActor
public enum TextPaginationEngine {
    public static let commentLinkScheme = "glassread-comment"

    public static func buildChapterAttributedText(
        payload: ChapterContentPayload,
        settings: ReaderSettings
    ) -> NSAttributedString {
        let clampedFontSize = ReaderSettings.clampedFontSize(settings.fontSize)
        let result = NSMutableAttributedString()
        let titleStyle = NSMutableParagraphStyle()
        titleStyle.lineSpacing = 6
        titleStyle.paragraphSpacingBefore = 8
        titleStyle.paragraphSpacing = 22
        titleStyle.alignment = .left

        let titleFont = settings.fontStyle.uiFont(size: clampedFontSize + 5, weight: .semibold)
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: titleFont,
            .foregroundColor: settings.theme.uiTextColor,
            .paragraphStyle: titleStyle
        ]
        result.append(NSAttributedString(string: payload.title + "\n", attributes: titleAttrs))

        let bodyFont = settings.fontStyle.uiFont(size: clampedFontSize, weight: .regular)
        let bodyStyle = NSMutableParagraphStyle()
        bodyStyle.lineSpacing = settings.lineSpacing
        bodyStyle.paragraphSpacing = settings.paragraphSpacing
        bodyStyle.alignment = .justified
        bodyStyle.lineBreakMode = .byWordWrapping
        if settings.firstLineIndent {
            bodyStyle.firstLineHeadIndent = clampedFontSize * 2.0
        }

        let bodyAttrs: [NSAttributedString.Key: Any] = [
            .font: bodyFont,
            .foregroundColor: settings.theme.uiTextColor,
            .paragraphStyle: bodyStyle
        ]

        let badgeFont = UIFont.systemFont(ofSize: max(11, clampedFontSize - 6), weight: .medium)
        let godStyle = NSMutableParagraphStyle()
        godStyle.lineSpacing = 4
        godStyle.paragraphSpacing = settings.paragraphSpacing
        godStyle.firstLineHeadIndent = 0
        godStyle.headIndent = 8
        let godFont = UIFont.systemFont(ofSize: max(13, clampedFontSize - 4), weight: .regular)

        for (idx, block) in payload.paragraphs.enumerated() {
            if !block.text.isEmpty {
                result.append(NSAttributedString(string: block.text, attributes: bodyAttrs))
                if settings.showParagraphComments, block.commentCount > 0, let urlStr = block.commentUrl,
                   let encoded = urlStr.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
                   let linkURL = URL(string: "\(commentLinkScheme)://open?u=\(encoded)") {
                    let countLabel = block.commentCount > 99 ? "99+" : "\(block.commentCount)"
                    let badgeAttrs: [NSAttributedString.Key: Any] = [
                        .font: badgeFont,
                        .foregroundColor: settings.theme.uiAccentColor,
                        .link: linkURL,
                        .baselineOffset: 1.5
                    ]
                    result.append(NSAttributedString(string: " [\(countLabel)]", attributes: badgeAttrs))
                }
                if idx < payload.paragraphs.count - 1 || block.godNoteText != nil {
                    result.append(NSAttributedString(string: "\n", attributes: bodyAttrs))
                }
            }

            if settings.showParagraphComments, let godText = block.godNoteText, !godText.isEmpty {
                var godAttrs: [NSAttributedString.Key: Any] = [
                    .font: godFont,
                    .foregroundColor: settings.theme.uiSecondaryColor,
                    .paragraphStyle: godStyle
                ]
                if let urlStr = block.godNoteUrl,
                   let encoded = urlStr.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
                   let linkURL = URL(string: "\(commentLinkScheme)://open?u=\(encoded)") {
                    godAttrs[.link] = linkURL
                }
                let suffix = idx < payload.paragraphs.count - 1 ? "\n" : ""
                result.append(NSAttributedString(string: "「神评」\(godText)\(suffix)", attributes: godAttrs))
            }
        }

        if payload.paragraphs.isEmpty {
            let emptyAttrs: [NSAttributedString.Key: Any] = [
                .font: bodyFont,
                .foregroundColor: settings.theme.uiSecondaryColor,
                .paragraphStyle: bodyStyle
            ]
            result.append(NSAttributedString(string: payload.rawMessage ?? "本章暂无正文内容，请检查书源登录状态或切换线路。", attributes: emptyAttrs))
        }

        return result
    }

    public static func paginate(
        payload: ChapterContentPayload,
        chapterIndex: Int,
        viewportSize: CGSize,
        settings: ReaderSettings,
        revision: UUID = UUID()
    ) -> [ReaderPageSlice] {
        let metrics = ReaderLayoutMetrics(
            containerSize: viewportSize,
            safeTop: settings.topMargin,
            safeBottom: settings.bottomMargin,
            horizontalMargin: settings.horizontalMargin
        )
        return paginate(
            payload: payload,
            chapterIndex: chapterIndex,
            metrics: metrics,
            settings: settings,
            revision: revision
        )
    }

    public static func paginate(
        payload: ChapterContentPayload,
        chapterIndex: Int,
        metrics: ReaderLayoutMetrics,
        settings: ReaderSettings,
        revision: UUID = UUID()
    ) -> [ReaderPageSlice] {
        let fullText = buildChapterAttributedText(payload: payload, settings: settings)
        let width = metrics.textWidth
        let standardHeight = metrics.standardTextHeight
        var ranges = splitRanges(of: fullText, width: width, height: standardHeight)

        if ranges.isEmpty {
            ranges = [NSRange(location: 0, length: fullText.length)]
        }

        let reviewUrl = settings.showChapterReview ? payload.chapterReviewUrl : nil
        if reviewUrl != nil, let lastRange = ranges.last, lastRange.length > 0 {
            let lastSlice = fullText.attributedSubstring(from: lastRange)
            let lastUsedHeight = measureUsedHeight(of: lastSlice, width: width)
            if lastUsedHeight > metrics.lastPageWithReviewTextHeight {
                let tailRanges = splitRanges(
                    of: lastSlice,
                    width: width,
                    height: metrics.lastPageWithReviewTextHeight
                ).map {
                    NSRange(location: lastRange.location + $0.location, length: $0.length)
                }
                if !tailRanges.isEmpty {
                    ranges.removeLast()
                    ranges.append(contentsOf: tailRanges)
                }
            }
        }

        let total = ranges.count
        return ranges.enumerated().map { idx, range in
            let sliceAttr = fullText.attributedSubstring(from: range)
            return ReaderPageSlice(
                chapterIndex: chapterIndex,
                pageIndex: idx,
                totalPages: total,
                chapterTitle: payload.title,
                attributedText: sliceAttr,
                charLocation: range.location,
                charLength: range.length,
                chapterReviewUrl: reviewUrl,
                paginationRevision: revision
            )
        }
    }

    public static func measureUsedHeight(of attributedText: NSAttributedString, width: CGFloat) -> CGFloat {
        guard attributedText.length > 0 else { return 0 }
        let storage = NSTextStorage(attributedString: attributedText)
        let layoutManager = NSLayoutManager()
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: CGSize(width: max(160, width), height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layoutManager.addTextContainer(container)
        layoutManager.ensureLayout(for: container)
        return ceil(layoutManager.usedRect(for: container).height)
    }

    private static func splitRanges(
        of attributedText: NSAttributedString,
        width: CGFloat,
        height: CGFloat
    ) -> [NSRange] {
        guard attributedText.length > 0 else { return [] }
        let textStorage = NSTextStorage(attributedString: attributedText)
        let layoutManager = NSLayoutManager()
        textStorage.addLayoutManager(layoutManager)

        var ranges: [NSRange] = []
        var glyphIndex = 0
        let totalGlyphs = layoutManager.numberOfGlyphs

        while glyphIndex < totalGlyphs {
            let container = NSTextContainer(size: CGSize(width: width, height: height))
            container.lineFragmentPadding = 0
            layoutManager.addTextContainer(container)

            let glyphRange = layoutManager.glyphRange(for: container)
            if glyphRange.length == 0 { break }
            let charRange = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
            if charRange.length == 0 { break }
            ranges.append(charRange)
            glyphIndex = NSMaxRange(glyphRange)
        }
        return ranges
    }

    public static func pageIndex(forCharOffset offset: Int, in pages: [ReaderPageSlice]) -> Int {
        guard !pages.isEmpty else { return 0 }
        if offset <= 0 { return 0 }
        for (idx, page) in pages.enumerated() {
            if offset >= page.charLocation && offset < page.charLocation + page.charLength {
                return idx
            }
        }
        return max(0, pages.count - 1)
    }
}

/// Pure chapter-window navigation helpers shared by the 3-chapter paging deck
/// and the continuous vertical scroll stream (Legado / Fanqie style).
public enum ReaderChapterWindowNavigator {
    public static func nextReadableIndex(after index: Int, in chapters: [ChapterItem]) -> Int? {
        var cursor = index + 1
        while chapters.indices.contains(cursor) {
            if !chapters[cursor].isVolume {
                return cursor
            }
            cursor += 1
        }
        return nil
    }

    public static func previousReadableIndex(before index: Int, in chapters: [ChapterItem]) -> Int? {
        var cursor = index - 1
        while chapters.indices.contains(cursor) {
            if !chapters[cursor].isVolume {
                return cursor
            }
            cursor -= 1
        }
        return nil
    }

    public static func filterChapters(_ chapters: [ChapterItem], query: String) -> [ChapterItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return chapters }
        let lowered = trimmed.lowercased()
        return chapters.filter { chapter in
            chapter.title.lowercased().contains(lowered)
                || "\(chapter.index + 1)".contains(lowered)
        }
    }
}
