import UIKit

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
    private let settings: ReaderSettings
    private let onOpenCommentURL: (URL) -> Void
    private let onOpenChapterReview: (URL) -> Void

    private let headerLabel = UILabel()
    /// Explicitly opt into TextKit 1 (`usingTextLayoutManager: false`) so on-screen line breaks
    /// match `TextPaginationEngine`'s `NSLayoutManager` pagination geometry 1:1.
    private let textView = NonBlockingReaderTextView(usingTextLayoutManager: false)
    private let footerLeftLabel = UILabel()
    private let footerRightLabel = UILabel()
    private let reviewButton = UIButton(type: .system)

    private var textViewBottomToFooterConstraint: NSLayoutConstraint?
    private var textViewBottomToReviewConstraint: NSLayoutConstraint?

    private static let timeFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm"
        return fmt
    }()

    public init(
        slice: ReaderPageSlice,
        settings: ReaderSettings,
        onOpenCommentURL: @escaping (URL) -> Void,
        onOpenChapterReview: @escaping (URL) -> Void
    ) {
        self.slice = slice
        self.settings = settings
        self.onOpenCommentURL = onOpenCommentURL
        self.onOpenChapterReview = onOpenChapterReview
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = settings.theme.uiBackgroundColor
        setupSubviews()
        applySliceContent()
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
        headerLabel.font = UIFont.systemFont(ofSize: 12, weight: .regular)
        headerLabel.textColor = settings.theme.uiSecondaryColor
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
        textView.linkTextAttributes = [
            .foregroundColor: settings.theme.uiAccentColor,
            .underlineStyle: 0
        ]
        textView.translatesAutoresizingMaskIntoConstraints = false

        footerLeftLabel.font = UIFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
        footerLeftLabel.textColor = settings.theme.uiSecondaryColor
        footerLeftLabel.numberOfLines = 1
        footerLeftLabel.setContentHuggingPriority(.required, for: .vertical)
        footerLeftLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        footerLeftLabel.translatesAutoresizingMaskIntoConstraints = false

        footerRightLabel.font = UIFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
        footerRightLabel.textColor = settings.theme.uiSecondaryColor
        footerRightLabel.textAlignment = .right
        footerRightLabel.numberOfLines = 1
        footerRightLabel.setContentHuggingPriority(.required, for: .vertical)
        footerRightLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        footerRightLabel.translatesAutoresizingMaskIntoConstraints = false

        var config = UIButton.Configuration.tinted()
        config.title = "查看本章说 · 参与书友讨论"
        config.image = UIImage(systemName: "bubble.left.and.bubble.right")
        config.imagePadding = 6
        config.cornerStyle = .capsule
        config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16)
        config.baseForegroundColor = settings.theme.uiAccentColor
        config.baseBackgroundColor = settings.theme.uiAccentColor.withAlphaComponent(0.12)
        reviewButton.configuration = config
        reviewButton.setContentHuggingPriority(.required, for: .vertical)
        reviewButton.setContentCompressionResistancePriority(.required, for: .vertical)
        reviewButton.translatesAutoresizingMaskIntoConstraints = false
        reviewButton.addTarget(self, action: #selector(handleChapterReviewTap), for: .touchUpInside)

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
    }

    private func applySliceContent() {
        headerLabel.text = slice.chapterTitle
        textView.attributedText = slice.attributedText

        let pct = slice.totalPages > 0 ? Int(round(Double(slice.pageIndex + 1) / Double(slice.totalPages) * 100)) : 100
        footerLeftLabel.text = "第 \(slice.pageIndex + 1)/\(max(1, slice.totalPages)) 页 · \(pct)%"

        UIDevice.current.isBatteryMonitoringEnabled = true
        let level = UIDevice.current.batteryLevel
        let batteryStr = level >= 0 ? " · \(Int(level * 100))%" : ""
        footerRightLabel.text = "\(Self.timeFormatter.string(from: Date()))\(batteryStr)"

        let hasReview = slice.showsChapterReviewButton
        reviewButton.isHidden = !hasReview
        textViewBottomToFooterConstraint?.isActive = !hasReview
        textViewBottomToReviewConstraint?.isActive = hasReview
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
