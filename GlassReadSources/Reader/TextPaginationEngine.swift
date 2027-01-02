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

public struct ReaderPageSlice: @unchecked Sendable {
    public let chapterIndex: Int
    public let pageIndex: Int
    public let totalPages: Int
    public let chapterTitle: String
    public let attributedText: NSAttributedString
    public let charLocation: Int
    public let charLength: Int
    public let chapterReviewUrl: String?
    public let paginationRevision: UUID
    public let bookTitle: String
    public let totalBookChapters: Int

    public init(
        chapterIndex: Int,
        pageIndex: Int,
        totalPages: Int,
        chapterTitle: String,
        attributedText: NSAttributedString,
        charLocation: Int,
        charLength: Int,
        chapterReviewUrl: String?,
        paginationRevision: UUID,
        bookTitle: String = "",
        totalBookChapters: Int = 0
    ) {
        self.chapterIndex = chapterIndex
        self.pageIndex = pageIndex
        self.totalPages = totalPages
        self.chapterTitle = chapterTitle
        self.attributedText = attributedText
        self.charLocation = charLocation
        self.charLength = charLength
        self.chapterReviewUrl = chapterReviewUrl
        self.paginationRevision = paginationRevision
        self.bookTitle = bookTitle
        self.totalBookChapters = totalBookChapters
    }

    public var isLastPageOfChapter: Bool {
        pageIndex == max(0, totalPages - 1)
    }

    public var showsChapterReviewButton: Bool {
        isLastPageOfChapter && chapterReviewUrl != nil
    }

    /// Whole-book reading progress percentage (0...100), falling back to chapter percentage if totalBookChapters is unknown.
    public var bookProgressPercent: Double {
        let pageFrac = totalPages > 0 ? Double(pageIndex + 1) / Double(totalPages) : 1.0
        if totalBookChapters > 0 {
            let overall = (Double(max(0, chapterIndex)) + pageFrac) / Double(totalBookChapters)
            return min(100.0, max(0.0, overall * 100.0))
        }
        return min(100.0, max(0.0, pageFrac * 100.0))
    }
}

public struct ReaderParagraphCharRange: Equatable, Sendable {
    public let paragraphIndex: Int
    public let text: String
    public let charLocation: Int
    public let charLength: Int

    public var nsRange: NSRange {
        NSRange(location: charLocation, length: charLength)
    }
}

/// Purifies noisy web-novel chapter paragraphs (duplicate leading titles, anti-piracy ads, stray whitespace)
/// and optionally converts Simplified Chinese to Traditional Chinese via native CoreFoundation transform.
public enum ReaderContentPurifier {
    private static let noiseLinePatterns: [String] = [
        "天才一秒记住",
        "笔趣阁",
        "请记住本书首发域名",
        "手机版阅读网址",
        "最新章节请访问",
        "求月票",
        "求推荐票",
        "求收藏",
        "本章未完，点击下一页继续阅读",
        "（本章完）",
        "PS：求",
        "Ps：求"
    ]

    public static func purify(
        payload: ChapterContentPayload,
        purifyEnabled: Bool,
        traditionalChinese: Bool
    ) -> ChapterContentPayload {
        guard purifyEnabled || traditionalChinese else { return payload }

        let normalizedTitle = ChapterLocator.normalizeTitle(payload.title)
        var cleanedParagraphs: [ParagraphBlock] = []
        cleanedParagraphs.reserveCapacity(payload.paragraphs.count)

        for (idx, block) in payload.paragraphs.enumerated() {
            var text = block.text
            if purifyEnabled {
                text = text
                    .replacingOccurrences(of: "\u{200B}", with: "")
                    .replacingOccurrences(of: "\u{FEFF}", with: "")
                    .replacingOccurrences(of: "\r", with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)

                if text.isEmpty && block.godNoteText == nil {
                    continue
                }
                // Drop duplicated chapter title appearing as the first paragraph.
                if idx == 0, !normalizedTitle.isEmpty, ChapterLocator.normalizeTitle(text) == normalizedTitle {
                    continue
                }
                // Drop obvious piracy/ad boilerplate lines (only short standalone noise lines).
                if text.count <= 64, noiseLinePatterns.contains(where: { text.contains($0) }) {
                    continue
                }
            }

            var godText = block.godNoteText
            if traditionalChinese {
                text = toTraditionalChinese(text)
                if let g = godText {
                    godText = toTraditionalChinese(g)
                }
            }

            cleanedParagraphs.append(
                ParagraphBlock(
                    id: block.id,
                    text: text,
                    commentCount: block.commentCount,
                    commentUrl: block.commentUrl,
                    godNoteText: godText,
                    godNoteUrl: block.godNoteUrl
                )
            )
        }

        let finalTitle = traditionalChinese ? toTraditionalChinese(payload.title) : payload.title
        return ChapterContentPayload(
            bookId: payload.bookId,
            itemId: payload.itemId,
            title: finalTitle,
            paragraphs: cleanedParagraphs.isEmpty ? payload.paragraphs : cleanedParagraphs,
            chapterReviewUrl: payload.chapterReviewUrl,
            rawMessage: payload.rawMessage
        )
    }

    public static func toTraditionalChinese(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        let mutable = NSMutableString(string: text)
        CFStringTransform(mutable, nil, "Hans-Hant" as CFString, false)
        return mutable as String
    }
}

public enum TextPaginationEngine {
    public static let commentLinkScheme = "glassread-comment"

    /// Builds the full chapter attributed string alongside exact UTF-16 character ranges for the title
    /// and every purified body paragraph (used by TTS active-paragraph highlighting and page-synced start).
    public static func buildChapterAttributedTextWithRanges(
        payload: ChapterContentPayload,
        settings: ReaderSettings
    ) -> (attributedText: NSAttributedString, titleRange: NSRange, paragraphRanges: [ReaderParagraphCharRange]) {
        let effectivePayload = ReaderContentPurifier.purify(
            payload: payload,
            purifyEnabled: settings.purifyContentEnabled,
            traditionalChinese: settings.traditionalChineseEnabled
        )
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
        let titleStart = result.length
        result.append(NSAttributedString(string: effectivePayload.title + "\n", attributes: titleAttrs))
        let titleRange = NSRange(location: titleStart, length: max(0, result.length - titleStart - 1))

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

        var paragraphRanges: [ReaderParagraphCharRange] = []
        paragraphRanges.reserveCapacity(effectivePayload.paragraphs.count)

        for (idx, block) in effectivePayload.paragraphs.enumerated() {
            if !block.text.isEmpty {
                let pStart = result.length
                result.append(NSAttributedString(string: block.text, attributes: bodyAttrs))
                let pLen = result.length - pStart
                if pLen > 0 {
                    paragraphRanges.append(
                        ReaderParagraphCharRange(
                            paragraphIndex: paragraphRanges.count,
                            text: block.text,
                            charLocation: pStart,
                            charLength: pLen
                        )
                    )
                }
                if settings.showParagraphComments, block.commentCount > 0, let urlStr = block.commentUrl,
                   let encoded = urlStr.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
                   let linkURL = URL(string: "\(commentLinkScheme)://open?u=\(encoded)") {
                    let countLabel = block.commentCount > 99 ? "99+" : "\(block.commentCount)"
                    let badgeAttrs: [NSAttributedString.Key: Any] = [
                        .font: badgeFont,
                        .foregroundColor: settings.theme.uiAccentColor,
                        .paragraphStyle: bodyStyle,
                        .link: linkURL,
                        .baselineOffset: 1.5
                    ]
                    // Bind the comment badge to the preceding character/punctuation with Word Joiner + NBSP
                    // so badges like [3] never orphan alone at the start of the next line.
                    result.append(NSAttributedString(string: "\u{2060}\u{00A0}[\(countLabel)]", attributes: badgeAttrs))
                }
                if idx < effectivePayload.paragraphs.count - 1 || block.godNoteText != nil {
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
                let suffix = idx < effectivePayload.paragraphs.count - 1 ? "\n" : ""
                result.append(NSAttributedString(string: "「神评」\(godText)\(suffix)", attributes: godAttrs))
            }
        }

        if effectivePayload.paragraphs.isEmpty {
            let emptyAttrs: [NSAttributedString.Key: Any] = [
                .font: bodyFont,
                .foregroundColor: settings.theme.uiSecondaryColor,
                .paragraphStyle: bodyStyle
            ]
            result.append(NSAttributedString(string: effectivePayload.rawMessage ?? "本章暂无正文内容，请检查书源登录状态或切换线路。", attributes: emptyAttrs))
        }

        return (result, titleRange, paragraphRanges)
    }

    public static func buildChapterAttributedText(
        payload: ChapterContentPayload,
        settings: ReaderSettings
    ) -> NSAttributedString {
        buildChapterAttributedTextWithRanges(payload: payload, settings: settings).attributedText
    }

    public static func paginate(
        payload: ChapterContentPayload,
        chapterIndex: Int,
        viewportSize: CGSize,
        settings: ReaderSettings,
        revision: UUID = UUID(),
        bookTitle: String = "",
        totalBookChapters: Int = 0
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
            revision: revision,
            bookTitle: bookTitle,
            totalBookChapters: totalBookChapters
        )
    }

    public static func paginate(
        payload: ChapterContentPayload,
        chapterIndex: Int,
        metrics: ReaderLayoutMetrics,
        settings: ReaderSettings,
        revision: UUID = UUID(),
        bookTitle: String = "",
        totalBookChapters: Int = 0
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
            let lastSlice = normalizedPageSliceAttributedText(from: fullText, range: lastRange)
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
            let sliceAttr = normalizedPageSliceAttributedText(from: fullText, range: range)
            return ReaderPageSlice(
                chapterIndex: chapterIndex,
                pageIndex: idx,
                totalPages: total,
                chapterTitle: payload.title,
                attributedText: sliceAttr,
                charLocation: range.location,
                charLength: range.length,
                chapterReviewUrl: reviewUrl,
                paginationRevision: revision,
                bookTitle: bookTitle,
                totalBookChapters: totalBookChapters
            )
        }
    }

    /// Offloads heavy TextKit 1 chapter pagination onto a background worker thread
    /// so adjacent-chapter prefetching never drops frames on the main actor.
    public static func paginateAsync(
        payload: ChapterContentPayload,
        chapterIndex: Int,
        metrics: ReaderLayoutMetrics,
        settings: ReaderSettings,
        revision: UUID = UUID(),
        bookTitle: String = "",
        totalBookChapters: Int = 0
    ) async -> [ReaderPageSlice] {
        await Task.detached(priority: .userInitiated) {
            paginate(
                payload: payload,
                chapterIndex: chapterIndex,
                metrics: metrics,
                settings: settings,
                revision: revision,
                bookTitle: bookTitle,
                totalBookChapters: totalBookChapters
            )
        }.value
    }

    /// Slices a single page from the chapter's full `NSAttributedString` and clears `firstLineHeadIndent`
    /// and `paragraphSpacingBefore` on the leading fragment whenever the page begins mid-paragraph
    /// (i.e. the character immediately preceding `range.location` is not a line break).
    public static func normalizedPageSliceAttributedText(
        from fullText: NSAttributedString,
        range: NSRange
    ) -> NSAttributedString {
        guard range.location >= 0, NSMaxRange(range) <= fullText.length, range.length > 0 else {
            return NSAttributedString()
        }
        let mutable = NSMutableAttributedString(attributedString: fullText.attributedSubstring(from: range))
        let fullNS = fullText.string as NSString

        var strippedLeadingNewline = false
        while mutable.length > 1 {
            let firstCodeUnit = (mutable.string as NSString).character(at: 0)
            if firstCodeUnit == 0x000A || firstCodeUnit == 0x000D {
                mutable.deleteCharacters(in: NSRange(location: 0, length: 1))
                strippedLeadingNewline = true
            } else {
                break
            }
        }

        let startsMidParagraph: Bool
        if strippedLeadingNewline {
            startsMidParagraph = false
        } else if range.location > 0 {
            let prevCodeUnit = fullNS.character(at: range.location - 1)
            startsMidParagraph = (prevCodeUnit != 0x000A && prevCodeUnit != 0x000D)
        } else {
            startsMidParagraph = false
        }

        if startsMidParagraph {
            let sliceNS = mutable.string as NSString
            let newlineRange = sliceNS.range(of: "\n")
            let firstParagraphLength = newlineRange.location == NSNotFound ? mutable.length : newlineRange.location
            if firstParagraphLength > 0 {
                let targetRange = NSRange(location: 0, length: firstParagraphLength)
                var updates: [(NSRange, NSParagraphStyle)] = []
                mutable.enumerateAttribute(.paragraphStyle, in: targetRange, options: []) { value, subRange, _ in
                    let baseStyle = (value as? NSParagraphStyle) ?? NSParagraphStyle.default
                    guard baseStyle.firstLineHeadIndent > 0 || baseStyle.paragraphSpacingBefore > 0 else { return }
                    let adjusted = (baseStyle.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
                    adjusted.firstLineHeadIndent = 0
                    adjusted.paragraphSpacingBefore = 0
                    updates.append((subRange, adjusted))
                }
                for (subRange, adjustedStyle) in updates {
                    mutable.addAttribute(.paragraphStyle, value: adjustedStyle, range: subRange)
                }
            }
        }

        return mutable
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
