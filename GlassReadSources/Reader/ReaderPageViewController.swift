import UIKit

public struct ReaderTextSelectionPayload: Equatable, Sendable {
    public let chapterIndex: Int
    public let charStart: Int
    public let charLength: Int
    public let selectedText: String
    public let anchorNormalizedY: CGFloat

    public init(
        chapterIndex: Int,
        charStart: Int,
        charLength: Int,
        selectedText: String,
        anchorNormalizedY: CGFloat
    ) {
        self.chapterIndex = chapterIndex
        self.charStart = max(0, charStart)
        self.charLength = max(1, charLength)
        self.selectedText = selectedText
        self.anchorNormalizedY = min(1, max(0, anchorNormalizedY))
    }
}

/// Zero-bundle-size procedural subtle paper grain generator cached in memory.
@MainActor
public enum ReaderPaperTextureProvider {
    private static var cachedTile: UIImage?

    public static func paperGrainTile() -> UIImage {
        if let cachedTile { return cachedTile }
        let side = 128
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2.0
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format)
        let img = renderer.image { ctx in
            let cg = ctx.cgContext
            var seed: UInt64 = 0x5EED_CAFE_1234_5678
            func nextRand() -> UInt32 {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                return UInt32(truncatingIfNeeded: seed >> 32)
            }
            for _ in 0..<920 {
                let x = CGFloat(nextRand() % UInt32(side))
                let y = CGFloat(nextRand() % UInt32(side))
                let isLight = (nextRand() & 1) == 0
                let alpha = CGFloat(4 + (nextRand() % 8)) / 255.0
                let color = isLight
                    ? UIColor.white.withAlphaComponent(alpha * 1.15)
                    : UIColor(red: 0.36, green: 0.28, blue: 0.18, alpha: alpha)
                cg.setFillColor(color.cgColor)
                cg.fill(CGRect(x: x, y: y, width: 1.0, height: 1.0))
            }
        }
        cachedTile = img
        return img
    }
}

/// Custom UITextView that only claims touches hitting an actual comment/god-note link,
/// letting all body taps and drags pass straight through to page-turn gesture recognizers.
@MainActor
private final class NonBlockingReaderTextView: UITextView {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard super.point(inside: point, with: event) else { return false }
        guard let position = closestPosition(to: point),
              let range = tokenizer.rangeEnclosingPosition(position, with: .character, inDirection: UITextDirection(rawValue: UITextStorageDirection.forward.rawValue))
                ?? tokenizer.rangeEnclosingPosition(position, with: .character, inDirection: UITextDirection(rawValue: UITextStorageDirection.backward.rawValue)) else {
            return false
        }
        let offset = self.offset(from: beginningOfDocument, to: range.start)
        guard offset >= 0, offset < attributedText.length else { return false }
        return attributedText.attribute(.link, at: offset, effectiveRange: nil) != nil
    }
}

@MainActor
public final class ReaderPageViewController: UIViewController, UITextViewDelegate {
    public let slice: ReaderPageSlice
    private var settings: ReaderSettings
    private var chapterHighlights: [ReaderHighlightNote]
    private var activeSpeakingRange: NSRange?
    private let onOpenCommentURL: (URL) -> Void
    private let onOpenChapterReview: (URL) -> Void
    private let onLongPressSelection: ((ReaderTextSelectionPayload) -> Void)?

    private let paperTextureView = UIView()
    private let headerLabel = UILabel()
    /// Explicitly opt into TextKit 1 (`usingTextLayoutManager: false`) so on-screen line breaks
    /// match `TextPaginationEngine`'s `NSLayoutManager` pagination geometry 1:1.
    private let textView = NonBlockingReaderTextView(usingTextLayoutManager: false)
    private let footerLeftLabel = UILabel()
    private let footerRightLabel = UILabel()
    private let reviewButton = UIButton(type: .system)

    private var textViewBottomToFooterConstraint: NSLayoutConstraint?
    private var textViewBottomToReviewConstraint: NSLayoutConstraint?
    nonisolated(unsafe) private var statusRefreshTimer: Timer?
    nonisolated(unsafe) private var batteryObservers: [NSObjectProtocol] = []

    private static let timeFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm"
        return fmt
    }()

    public init(
        slice: ReaderPageSlice,
        settings: ReaderSettings,
        chapterHighlights: [ReaderHighlightNote] = [],
        activeSpeakingRange: NSRange? = nil,
        onOpenCommentURL: @escaping (URL) -> Void,
        onOpenChapterReview: @escaping (URL) -> Void,
        onLongPressSelection: ((ReaderTextSelectionPayload) -> Void)? = nil
    ) {
        self.slice = slice
        self.settings = settings
        self.chapterHighlights = chapterHighlights
        self.activeSpeakingRange = activeSpeakingRange
        self.onOpenCommentURL = onOpenCommentURL
        self.onOpenChapterReview = onOpenChapterReview
        self.onLongPressSelection = onLongPressSelection
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        statusRefreshTimer?.invalidate()
        for obs in batteryObservers {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        setupSubviews()
        applySliceContent()
        applyThemeAndDecorations()
    }

    public override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refreshFooterClockAndBattery()
        startStatusRefreshObservers()
    }

    public override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopStatusRefreshObservers()
    }

    /// Updates theme, paper texture, highlights, or active TTS speaking range in place
    /// without destroying/rebuilding the view controller or triggering text repagination.
    public func applyVisualState(
        settings: ReaderSettings,
        highlights: [ReaderHighlightNote],
        speakingRange: NSRange?
    ) {
        self.settings = settings
        self.chapterHighlights = highlights
        self.activeSpeakingRange = speakingRange
        guard isViewLoaded else { return }
        applyThemeAndDecorations()
        refreshFooterClockAndBattery()
    }

    /// Resolves the sentence around a UTF-16 offset in a text string (used by long-press selection).
    public nonisolated static func resolveSentenceRange(around offset: Int, in text: String) -> NSRange {
        let ns = text as NSString
        guard ns.length > 0 else { return NSRange(location: 0, length: 0) }
        let clamped = min(max(0, offset), ns.length - 1)
        let delimiters = CharacterSet(charactersIn: "\n。！？；.!?;")

        var start = clamped
        while start > 0 {
            let prev = ns.character(at: start - 1)
            if let scalar = UnicodeScalar(prev), delimiters.contains(scalar) {
                break
            }
            start -= 1
        }

        var end = clamped + 1
        while end < ns.length {
            let ch = ns.character(at: end)
            end += 1
            if let scalar = UnicodeScalar(ch), delimiters.contains(scalar) {
                break
            }
        }

        // Trim leading/trailing whitespace & newlines
        while start < end {
            let ch = ns.character(at: start)
            if let scalar = UnicodeScalar(ch), CharacterSet.whitespacesAndNewlines.contains(scalar) {
                start += 1
            } else {
                break
            }
        }
        while end > start {
            let ch = ns.character(at: end - 1)
            if let scalar = UnicodeScalar(ch), CharacterSet.whitespacesAndNewlines.contains(scalar) {
                end -= 1
            } else {
                break
            }
        }
        return NSRange(location: start, length: max(1, end - start))
    }

    // MARK: - Internal Test Inspection Hooks

    var headerLabelFrameForTesting: CGRect { headerLabel.frame }
    var textViewFrameForTesting: CGRect { textView.frame }
    var reviewButtonFrameForTesting: CGRect { reviewButton.frame }
    var footerLeftFrameForTesting: CGRect { footerLeftLabel.frame }
    var isReviewButtonHiddenForTesting: Bool { reviewButton.isHidden }
    var renderedAttributedTextForTesting: NSAttributedString? { textView.attributedText }

    // MARK: - Layout Setup

    private func setupSubviews() {
        paperTextureView.isUserInteractionEnabled = false
        paperTextureView.translatesAutoresizingMaskIntoConstraints = false
        paperTextureView.backgroundColor = UIColor(patternImage: ReaderPaperTextureProvider.paperGrainTile())

        headerLabel.font = UIFont.systemFont(ofSize: 12, weight: .regular)
        headerLabel.lineBreakMode = .byTruncatingTail
        headerLabel.numberOfLines = 1
        headerLabel.setContentHuggingPriority(.required, for: .vertical)
        headerLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        headerLabel.translatesAutoresizingMaskIntoConstraints = false

        textView.backgroundColor = .clear
        textView.isEditable = false
        textView.isScrollEnabled = false
        textView.isSelectable = true
        textView.clipsToBounds = true
        textView.textContainerInset = .zero
        textView.textContainer.lineFragmentPadding = 0
        textView.setContentHuggingPriority(.defaultLow, for: .vertical)
        textView.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        textView.delegate = self
        textView.translatesAutoresizingMaskIntoConstraints = false

        footerLeftLabel.font = UIFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
        footerLeftLabel.numberOfLines = 1
        footerLeftLabel.setContentHuggingPriority(.required, for: .vertical)
        footerLeftLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        footerLeftLabel.translatesAutoresizingMaskIntoConstraints = false

        footerRightLabel.font = UIFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
        footerRightLabel.textAlignment = .right
        footerRightLabel.numberOfLines = 1
        footerRightLabel.setContentHuggingPriority(.required, for: .vertical)
        footerRightLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        footerRightLabel.translatesAutoresizingMaskIntoConstraints = false

        reviewButton.setContentHuggingPriority(.required, for: .vertical)
        reviewButton.setContentCompressionResistancePriority(.required, for: .vertical)
        reviewButton.translatesAutoresizingMaskIntoConstraints = false
        reviewButton.addTarget(self, action: #selector(handleChapterReviewTap), for: .touchUpInside)

        view.addSubview(paperTextureView)
        view.addSubview(headerLabel)
        view.addSubview(textView)
        view.addSubview(reviewButton)
        view.addSubview(footerLeftLabel)
        view.addSubview(footerRightLabel)

        let margin = settings.horizontalMargin
        let safe = view.safeAreaLayoutGuide

        let toFooter = textView.bottomAnchor.constraint(
            equalTo: footerLeftLabel.topAnchor,
            constant: -ReaderLayoutMetrics.textBottomSpacing
        )
        let toReview = textView.bottomAnchor.constraint(
            equalTo: reviewButton.topAnchor,
            constant: -ReaderLayoutMetrics.reviewTopSpacing
        )
        self.textViewBottomToFooterConstraint = toFooter
        self.textViewBottomToReviewConstraint = toReview

        NSLayoutConstraint.activate([
            paperTextureView.topAnchor.constraint(equalTo: view.topAnchor),
            paperTextureView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            paperTextureView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            paperTextureView.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            headerLabel.topAnchor.constraint(equalTo: safe.topAnchor, constant: ReaderLayoutMetrics.headerTopPadding),
            headerLabel.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: margin),
            headerLabel.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -margin),
            headerLabel.heightAnchor.constraint(equalToConstant: ReaderLayoutMetrics.headerHeight),

            textView.topAnchor.constraint(equalTo: headerLabel.bottomAnchor, constant: ReaderLayoutMetrics.headerBottomSpacing),
            textView.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: margin),
            textView.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -margin),

            reviewButton.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
            reviewButton.heightAnchor.constraint(equalToConstant: ReaderLayoutMetrics.reviewButtonHeight),
            reviewButton.bottomAnchor.constraint(equalTo: footerLeftLabel.topAnchor, constant: -ReaderLayoutMetrics.reviewBottomSpacing),
            reviewButton.leadingAnchor.constraint(greaterThanOrEqualTo: safe.leadingAnchor, constant: margin),
            reviewButton.trailingAnchor.constraint(lessThanOrEqualTo: safe.trailingAnchor, constant: -margin),

            footerLeftLabel.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: margin),
            footerLeftLabel.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -ReaderLayoutMetrics.footerBottomPadding),
            footerLeftLabel.heightAnchor.constraint(equalToConstant: ReaderLayoutMetrics.footerHeight),

            footerRightLabel.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -margin),
            footerRightLabel.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -ReaderLayoutMetrics.footerBottomPadding),
            footerRightLabel.heightAnchor.constraint(equalToConstant: ReaderLayoutMetrics.footerHeight),
            footerRightLabel.leadingAnchor.constraint(greaterThanOrEqualTo: footerLeftLabel.trailingAnchor, constant: 12)
        ])

        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        longPress.minimumPressDuration = 0.42
        longPress.cancelsTouchesInView = false
        view.addGestureRecognizer(longPress)
    }

    private func applySliceContent() {
        // Show book title on page 0 so the header doesn't duplicate the large in-page chapter heading.
        if slice.pageIndex == 0 && !slice.bookTitle.isEmpty {
            headerLabel.text = slice.bookTitle
        } else {
            headerLabel.text = slice.chapterTitle
        }

        if slice.totalBookChapters > 0 {
            let bookPctStr = String(format: "%.1f%%", slice.bookProgressPercent)
            footerLeftLabel.text = "第 \(slice.pageIndex + 1)/\(max(1, slice.totalPages)) 页 · 全书 \(bookPctStr)"
        } else {
            let pct = slice.totalPages > 0 ? Int(round(Double(slice.pageIndex + 1) / Double(slice.totalPages) * 100)) : 100
            footerLeftLabel.text = "第 \(slice.pageIndex + 1)/\(max(1, slice.totalPages)) 页 · \(pct)%"
        }

        refreshFooterClockAndBattery()

        let hasReview = slice.showsChapterReviewButton
        reviewButton.isHidden = !hasReview
        textViewBottomToFooterConstraint?.isActive = !hasReview
        textViewBottomToReviewConstraint?.isActive = hasReview
    }

    private func applyThemeAndDecorations() {
        view.backgroundColor = settings.theme.uiBackgroundColor
        paperTextureView.isHidden = !settings.paperTextureEnabled || settings.theme.isDark
        paperTextureView.alpha = settings.theme == .pureWhite ? 0.55 : 0.90

        headerLabel.textColor = settings.theme.uiSecondaryColor
        footerLeftLabel.textColor = settings.theme.uiSecondaryColor
        footerRightLabel.textColor = settings.theme.uiSecondaryColor
        textView.linkTextAttributes = [
            .foregroundColor: settings.theme.uiAccentColor,
            .underlineStyle: 0
        ]

        var config = UIButton.Configuration.tinted()
        config.title = "查看本章说 · 参与书友讨论"
        config.image = UIImage(systemName: "bubble.left.and.bubble.right")
        config.imagePadding = 6
        config.cornerStyle = .capsule
        config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16)
        config.baseForegroundColor = settings.theme.uiAccentColor
        config.baseBackgroundColor = settings.theme.uiAccentColor.withAlphaComponent(0.12)
        reviewButton.configuration = config

        textView.attributedText = buildDecoratedAttributedText()
    }

    private func buildDecoratedAttributedText() -> NSAttributedString {
        let base = slice.attributedText
        let mutable = NSMutableAttributedString(attributedString: base)
        let fullRange = NSRange(location: 0, length: mutable.length)
        guard fullRange.length > 0 else { return mutable }

        // Retint foreground colors so theme switches update instantly without repaginating.
        mutable.enumerateAttributes(in: fullRange, options: []) { attrs, subRange, _ in
            if attrs[.link] != nil {
                mutable.addAttribute(.foregroundColor, value: settings.theme.uiAccentColor, range: subRange)
            } else if let text = (mutable.string as NSString).substring(with: subRange) as String?,
                      text.hasPrefix("「神评」") {
                mutable.addAttribute(.foregroundColor, value: settings.theme.uiSecondaryColor, range: subRange)
            } else {
                mutable.addAttribute(.foregroundColor, value: settings.theme.uiTextColor, range: subRange)
            }
        }

        let sliceStart = slice.charLocation
        let sliceEnd = slice.charLocation + mutable.length

        // Apply persisted reader highlights intersecting this page slice.
        for hl in chapterHighlights {
            let overlapStart = max(sliceStart, hl.charStart)
            let overlapEnd = min(sliceEnd, hl.charEnd)
            guard overlapEnd > overlapStart else { continue }
            let localRange = NSRange(location: overlapStart - sliceStart, length: overlapEnd - overlapStart)
            guard NSMaxRange(localRange) <= mutable.length else { continue }
            let tint = hl.color.uiColor
            mutable.addAttribute(.backgroundColor, value: tint.withAlphaComponent(settings.theme.isDark ? 0.24 : 0.28), range: localRange)
            mutable.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: localRange)
            mutable.addAttribute(.underlineColor, value: tint.withAlphaComponent(0.85), range: localRange)
        }

        // Apply live TTS speaking paragraph highlight if intersecting this page slice.
        if let speaking = activeSpeakingRange, speaking.length > 0 {
            let overlapStart = max(sliceStart, speaking.location)
            let overlapEnd = min(sliceEnd, NSMaxRange(speaking))
            if overlapEnd > overlapStart {
                let localRange = NSRange(location: overlapStart - sliceStart, length: overlapEnd - overlapStart)
                if NSMaxRange(localRange) <= mutable.length {
                    mutable.addAttribute(
                        .backgroundColor,
                        value: settings.theme.uiAccentColor.withAlphaComponent(settings.theme.isDark ? 0.26 : 0.16),
                        range: localRange
                    )
                }
            }
        }

        return mutable
    }

    // MARK: - Live Clock & Battery Indicator

    private func startStatusRefreshObservers() {
        stopStatusRefreshObservers()
        UIDevice.current.isBatteryMonitoringEnabled = true
        statusRefreshTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshFooterClockAndBattery()
            }
        }
        let nc = NotificationCenter.default
        let levelObs = nc.addObserver(forName: UIDevice.batteryLevelDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshFooterClockAndBattery()
            }
        }
        let stateObs = nc.addObserver(forName: UIDevice.batteryStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshFooterClockAndBattery()
            }
        }
        batteryObservers = [levelObs, stateObs]
    }

    private func stopStatusRefreshObservers() {
        statusRefreshTimer?.invalidate()
        statusRefreshTimer = nil
        for obs in batteryObservers {
            NotificationCenter.default.removeObserver(obs)
        }
        batteryObservers.removeAll()
    }

    private func refreshFooterClockAndBattery() {
        UIDevice.current.isBatteryMonitoringEnabled = true
        let timeStr = Self.timeFormatter.string(from: Date())
        let level = UIDevice.current.batteryLevel
        let state = UIDevice.current.batteryState

        let result = NSMutableAttributedString(
            string: timeStr,
            attributes: [
                .font: UIFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular),
                .foregroundColor: settings.theme.uiSecondaryColor
            ]
        )

        if level >= 0 {
            let pct = Int(round(level * 100))
            let symbolName: String
            if state == .charging || state == .full {
                symbolName = "battery.100.bolt"
            } else if pct >= 85 {
                symbolName = "battery.100"
            } else if pct >= 60 {
                symbolName = "battery.75"
            } else if pct >= 35 {
                symbolName = "battery.50"
            } else if pct >= 15 {
                symbolName = "battery.25"
            } else {
                symbolName = "battery.0"
            }

            result.append(NSAttributedString(string: "  "))
            let symbolConfig = UIImage.SymbolConfiguration(pointSize: 11, weight: .regular)
            if let img = UIImage(systemName: symbolName, withConfiguration: symbolConfig)?
                .withTintColor(pct <= 15 ? .systemRed : settings.theme.uiSecondaryColor, renderingMode: .alwaysOriginal) {
                let attachment = NSTextAttachment()
                attachment.image = img
                attachment.bounds = CGRect(x: 0, y: -1.5, width: img.size.width, height: img.size.height)
                result.append(NSAttributedString(attachment: attachment))
            }
            result.append(
                NSAttributedString(
                    string: " \(pct)%",
                    attributes: [
                        .font: UIFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular),
                        .foregroundColor: pct <= 15 ? UIColor.systemRed : settings.theme.uiSecondaryColor
                    ]
                )
            )
        }
        footerRightLabel.attributedText = result
    }

    // MARK: - Long Press Sentence Selection

    @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began, let onLongPressSelection else { return }
        let pointInText = gesture.location(in: textView)
        guard textView.bounds.contains(pointInText) else { return }

        let layoutManager = textView.layoutManager
        let textContainer = textView.textContainer
        let adjusted = CGPoint(
            x: pointInText.x - textView.textContainerInset.left,
            y: pointInText.y - textView.textContainerInset.top
        )
        let charIndex = layoutManager.characterIndex(
            for: adjusted,
            in: textContainer,
            fractionOfDistanceBetweenInsertionPoints: nil
        )
        let pageText = slice.attributedText.string
        let nsPage = pageText as NSString
        guard charIndex >= 0, charIndex < nsPage.length else { return }

        let sentenceRange = Self.resolveSentenceRange(around: charIndex, in: pageText)
        guard sentenceRange.length > 0, NSMaxRange(sentenceRange) <= nsPage.length else { return }
        let selectedText = nsPage.substring(with: sentenceRange).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !selectedText.isEmpty else { return }

        let pointInSelf = gesture.location(in: view)
        let normY = view.bounds.height > 0 ? pointInSelf.y / view.bounds.height : 0.5
        let payload = ReaderTextSelectionPayload(
            chapterIndex: slice.chapterIndex,
            charStart: slice.charLocation + sentenceRange.location,
            charLength: sentenceRange.length,
            selectedText: selectedText,
            anchorNormalizedY: normY
        )
        onLongPressSelection(payload)
    }

    @objc private func handleChapterReviewTap() {
        guard let urlStr = slice.chapterReviewUrl, let url = URL(string: urlStr) else { return }
        onOpenChapterReview(url)
    }

    public func textView(
        _ textView: UITextView,
        primaryActionFor textItem: UITextItem,
        defaultAction: UIAction
    ) -> UIAction? {
        if case .link(let url) = textItem.content,
           url.scheme == TextPaginationEngine.commentLinkScheme,
           let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let raw = comps.queryItems?.first(where: { $0.name == "u" })?.value,
           let target = URL(string: raw) {
            return UIAction { [weak self] _ in
                self?.onOpenCommentURL(target)
            }
        }
        return defaultAction
    }
}
