import UIKit

@MainActor
public final class ReaderPageViewController: UIViewController, UITextViewDelegate {
    public let slice: ReaderPageSlice
    private let settings: ReaderSettings
    private let onOpenCommentURL: (URL) -> Void
    private let onOpenChapterReview: (URL) -> Void

    private let headerLabel = UILabel()
    private let textView = UITextView()
    private let footerLeftLabel = UILabel()
    private let footerRightLabel = UILabel()
    private let reviewButton = UIButton(type: .system)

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

    private func setupSubviews() {
        headerLabel.font = UIFont.systemFont(ofSize: 12, weight: .regular)
        headerLabel.textColor = settings.theme.uiSecondaryColor
        headerLabel.lineBreakMode = .byTruncatingTail
        headerLabel.translatesAutoresizingMaskIntoConstraints = false

        textView.backgroundColor = .clear
        textView.isEditable = false
        textView.isScrollEnabled = false
        textView.isSelectable = true
        textView.textContainerInset = .zero
        textView.textContainer.lineFragmentPadding = 0
        textView.delegate = self
        textView.linkTextAttributes = [
            .foregroundColor: settings.theme.uiAccentColor,
            .underlineStyle: 0
        ]
        textView.translatesAutoresizingMaskIntoConstraints = false

        footerLeftLabel.font = UIFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
        footerLeftLabel.textColor = settings.theme.uiSecondaryColor
        footerLeftLabel.translatesAutoresizingMaskIntoConstraints = false

        footerRightLabel.font = UIFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
        footerRightLabel.textColor = settings.theme.uiSecondaryColor
        footerRightLabel.textAlignment = .right
        footerRightLabel.translatesAutoresizingMaskIntoConstraints = false

        var config = UIButton.Configuration.tinted()
        config.title = "查看本章说 · 参与书友讨论"
        config.image = UIImage(systemName: "bubble.left.and.bubble.right")
        config.imagePadding = 6
        config.cornerStyle = .capsule
        config.baseForegroundColor = settings.theme.uiAccentColor
        config.baseBackgroundColor = settings.theme.uiAccentColor.withAlphaComponent(0.12)
        reviewButton.configuration = config
        reviewButton.translatesAutoresizingMaskIntoConstraints = false
        reviewButton.addTarget(self, action: #selector(handleChapterReviewTap), for: .touchUpInside)

        view.addSubview(headerLabel)
        view.addSubview(textView)
        view.addSubview(reviewButton)
        view.addSubview(footerLeftLabel)
        view.addSubview(footerRightLabel)

        let margin = settings.horizontalMargin
        let safe = view.safeAreaLayoutGuide

        NSLayoutConstraint.activate([
            headerLabel.topAnchor.constraint(equalTo: safe.topAnchor, constant: 6),
            headerLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: margin),
            headerLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -margin),

            textView.topAnchor.constraint(equalTo: headerLabel.bottomAnchor, constant: 12),
            textView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: margin),
            textView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -margin),
            textView.bottomAnchor.constraint(equalTo: footerLeftLabel.topAnchor, constant: -10),

            reviewButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            reviewButton.bottomAnchor.constraint(equalTo: footerLeftLabel.topAnchor, constant: -14),

            footerLeftLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: margin),
            footerLeftLabel.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -6),

            footerRightLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -margin),
            footerRightLabel.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -6),
            footerRightLabel.leadingAnchor.constraint(greaterThanOrEqualTo: footerLeftLabel.trailingAnchor, constant: 12)
        ])
    }

    private func applySliceContent() {
        headerLabel.text = slice.chapterTitle
        textView.attributedText = slice.attributedText

        let pct = slice.totalPages > 0 ? Int(round(Double(slice.pageIndex + 1) / Double(slice.totalPages) * 100)) : 100
        footerLeftLabel.text = "第 \(slice.pageIndex + 1)/\(max(1, slice.totalPages)) 页 · \(pct)%"

        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm"
        UIDevice.current.isBatteryMonitoringEnabled = true
        let level = UIDevice.current.batteryLevel
        let batteryStr = level >= 0 ? " · \(Int(level * 100))%" : ""
        footerRightLabel.text = "\(fmt.string(from: Date()))\(batteryStr)"

        let hasReview = slice.isLastPageOfChapter && slice.chapterReviewUrl != nil
        reviewButton.isHidden = !hasReview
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
