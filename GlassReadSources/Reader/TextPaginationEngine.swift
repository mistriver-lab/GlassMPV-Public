import UIKit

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

    public var isLastPageOfChapter: Bool {
        pageIndex == max(0, totalPages - 1)
    }
}

@MainActor
public enum TextPaginationEngine {
    public static let commentLinkScheme = "glassread-comment"

    public static func buildChapterAttributedText(
        payload: ChapterContentPayload,
        settings: ReaderSettings
    ) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let titleStyle = NSMutableParagraphStyle()
        titleStyle.lineSpacing = 6
        titleStyle.paragraphSpacingBefore = 8
        titleStyle.paragraphSpacing = 22
        titleStyle.alignment = .left

        let titleFont = settings.fontStyle.uiFont(size: settings.fontSize + 5, weight: .semibold)
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: titleFont,
            .foregroundColor: settings.theme.uiTextColor,
            .paragraphStyle: titleStyle
        ]
        result.append(NSAttributedString(string: payload.title + "\n", attributes: titleAttrs))

        let bodyFont = settings.fontStyle.uiFont(size: settings.fontSize, weight: .regular)
        let bodyStyle = NSMutableParagraphStyle()
        bodyStyle.lineSpacing = settings.lineSpacing
        bodyStyle.paragraphSpacing = settings.paragraphSpacing
        bodyStyle.alignment = .justified
        bodyStyle.lineBreakMode = .byWordWrapping
        if settings.firstLineIndent {
            bodyStyle.firstLineHeadIndent = settings.fontSize * 2.0
        }

        let bodyAttrs: [NSAttributedString.Key: Any] = [
            .font: bodyFont,
            .foregroundColor: settings.theme.uiTextColor,
            .paragraphStyle: bodyStyle
        ]

        let badgeFont = UIFont.systemFont(ofSize: max(11, settings.fontSize - 6), weight: .medium)
        let godStyle = NSMutableParagraphStyle()
        godStyle.lineSpacing = 4
        godStyle.paragraphSpacing = settings.paragraphSpacing
        godStyle.firstLineHeadIndent = 0
        godStyle.headIndent = 8
        let godFont = UIFont.systemFont(ofSize: max(13, settings.fontSize - 4), weight: .regular)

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
        settings: ReaderSettings
    ) -> [ReaderPageSlice] {
        let safeWidth = max(180, viewportSize.width - settings.horizontalMargin * 2)
        let safeHeight = max(240, viewportSize.height - settings.topMargin - settings.bottomMargin - 44)
        let fullText = buildChapterAttributedText(payload: payload, settings: settings)

        let textStorage = NSTextStorage(attributedString: fullText)
        let layoutManager = NSLayoutManager()
        textStorage.addLayoutManager(layoutManager)

        var ranges: [NSRange] = []
        var glyphIndex = 0
        let totalGlyphs = layoutManager.numberOfGlyphs

        while glyphIndex < totalGlyphs {
            let container = NSTextContainer(size: CGSize(width: safeWidth, height: safeHeight))
            container.lineFragmentPadding = 0
            layoutManager.addTextContainer(container)

            let glyphRange = layoutManager.glyphRange(for: container)
            if glyphRange.length == 0 { break }
            let charRange = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
            if charRange.length == 0 { break }
            ranges.append(charRange)
            glyphIndex = NSMaxRange(glyphRange)
        }

        if ranges.isEmpty {
            ranges = [NSRange(location: 0, length: fullText.length)]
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
                chapterReviewUrl: settings.showChapterReview ? payload.chapterReviewUrl : nil
            )
        }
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
