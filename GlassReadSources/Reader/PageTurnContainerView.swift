import SwiftUI
import UIKit

public struct PageTurnContainerView: UIViewControllerRepresentable {
    public let pages: [ReaderPageSlice]
    public let currentPageIndex: Int
    public let settings: ReaderSettings
    public let onPageChanged: (Int) -> Void
    public let onRequestNextChapter: () -> Void
    public let onRequestPrevChapter: () -> Void
    public let onToggleHUD: () -> Void
    public let onOpenCommentURL: (URL) -> Void

    public func makeUIViewController(context: Context) -> ReaderHostViewController {
        let vc = ReaderHostViewController(settings: settings)
        vc.onPageChanged = onPageChanged
        vc.onRequestNextChapter = onRequestNextChapter
        vc.onRequestPrevChapter = onRequestPrevChapter
        vc.onToggleHUD = onToggleHUD
        vc.onOpenCommentURL = onOpenCommentURL
        vc.update(pages: pages, currentIndex: currentPageIndex, settings: settings)
        return vc
    }

    public func updateUIViewController(_ uiViewController: ReaderHostViewController, context: Context) {
        uiViewController.onPageChanged = onPageChanged
        uiViewController.onRequestNextChapter = onRequestNextChapter
        uiViewController.onRequestPrevChapter = onRequestPrevChapter
        uiViewController.onToggleHUD = onToggleHUD
        uiViewController.onOpenCommentURL = onOpenCommentURL
        uiViewController.update(pages: pages, currentIndex: currentPageIndex, settings: settings)
    }
}

@MainActor
public final class ReaderHostViewController: UIViewController, UIPageViewControllerDataSource, UIPageViewControllerDelegate, UIGestureRecognizerDelegate {
    public var onPageChanged: ((Int) -> Void)?
    public var onRequestNextChapter: (() -> Void)?
    public var onRequestPrevChapter: (() -> Void)?
    public var onToggleHUD: (() -> Void)?
    public var onOpenCommentURL: ((URL) -> Void)?

    private var pages: [ReaderPageSlice] = []
    private var currentIndex: Int = 0
    private var settings: ReaderSettings
    private var activeMode: PageTurnMode?

    private var pageViewController: UIPageViewController?
    private var coverTopVC: ReaderPageViewController?
    private var coverUnderVC: ReaderPageViewController?
    private var coverPanDirection: Int = 0 // -1 prev, +1 next

    public init(settings: ReaderSettings) {
        self.settings = settings
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = settings.theme.uiBackgroundColor

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        view.addGestureRecognizer(tap)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleCoverPan(_:)))
        pan.delegate = self
        view.addGestureRecognizer(pan)
    }

    public func update(pages: [ReaderPageSlice], currentIndex: Int, settings: ReaderSettings) {
        let clampedIndex = pages.isEmpty ? 0 : min(max(0, currentIndex), pages.count - 1)
        let needsRebuild = activeMode != settings.pageTurnMode
            || self.settings != settings
            || self.pages.count != pages.count
            || self.pages.first?.chapterIndex != pages.first?.chapterIndex
            || self.pages.first?.chapterTitle != pages.first?.chapterTitle

        self.pages = pages
        self.settings = settings
        view.backgroundColor = settings.theme.uiBackgroundColor

        if needsRebuild {
            self.currentIndex = clampedIndex
            rebuildPresentationMode()
        } else if self.currentIndex != clampedIndex {
            let forward = clampedIndex > self.currentIndex
            self.currentIndex = clampedIndex
            jumpToCurrentPage(animated: false, forward: forward)
        }
    }

    private func rebuildPresentationMode() {
        teardownChildren()
        activeMode = settings.pageTurnMode
        guard !pages.isEmpty else { return }

        switch settings.pageTurnMode {
        case .curl, .slide:
            let style: UIPageViewController.TransitionStyle = (settings.pageTurnMode == .curl) ? .pageCurl : .scroll
            let pvc = UIPageViewController(transitionStyle: style, navigationOrientation: .horizontal, options: nil)
            pvc.dataSource = self
            pvc.delegate = self
            pvc.view.backgroundColor = settings.theme.uiBackgroundColor
            addChild(pvc)
            pvc.view.frame = view.bounds
            pvc.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(pvc.view)
            pvc.didMove(toParent: self)
            if let initial = makePageVC(at: currentIndex) {
                pvc.setViewControllers([initial], direction: .forward, animated: false)
            }
            pageViewController = pvc

        case .cover, .scroll:
            mountCoverTopPage(at: currentIndex)
        }
    }

    private func teardownChildren() {
        for child in children {
            child.willMove(toParent: nil)
            child.view.removeFromSuperview()
            child.removeFromParent()
        }
        pageViewController = nil
        coverTopVC = nil
        coverUnderVC = nil
    }

    private func makePageVC(at index: Int) -> ReaderPageViewController? {
        guard pages.indices.contains(index) else { return nil }
        return ReaderPageViewController(
            slice: pages[index],
            settings: settings,
            onOpenCommentURL: { [weak self] url in self?.onOpenCommentURL?(url) },
            onOpenChapterReview: { [weak self] url in self?.onOpenCommentURL?(url) }
        )
    }

    private func mountCoverTopPage(at index: Int) {
        teardownChildren()
        guard let top = makePageVC(at: index) else { return }
        addChild(top)
        top.view.frame = view.bounds
        top.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        applyCoverShadow(to: top.view)
        view.addSubview(top.view)
        top.didMove(toParent: self)
        coverTopVC = top
    }

    private func applyCoverShadow(to target: UIView) {
        target.layer.shadowColor = UIColor.black.cgColor
        target.layer.shadowOpacity = 0.22
        target.layer.shadowOffset = CGSize(width: 4, height: 0)
        target.layer.shadowRadius = 10
    }

    private func jumpToCurrentPage(animated: Bool, forward: Bool) {
        guard let vc = makePageVC(at: currentIndex) else { return }
        if let pvc = pageViewController {
            pvc.setViewControllers([vc], direction: forward ? .forward : .reverse, animated: animated)
        } else {
            mountCoverTopPage(at: currentIndex)
        }
    }

    // MARK: - Tap Zones (WeRead Style: Left 30% Prev / Center 40% HUD / Right 30% Next)

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        let loc = gesture.location(in: view)
        let width = view.bounds.width
        guard width > 0 else { return }
        if loc.x < width * 0.30 {
            turnPage(delta: -1)
        } else if loc.x > width * 0.70 {
            turnPage(delta: 1)
        } else {
            onToggleHUD?()
        }
    }

    private func turnPage(delta: Int) {
        guard !pages.isEmpty else { return }
        let target = currentIndex + delta
        if target < 0 {
            onRequestPrevChapter?()
            return
        }
        if target >= pages.count {
            onRequestNextChapter?()
            return
        }
        currentIndex = target
        onPageChanged?(currentIndex)

        if let pvc = pageViewController, let nextVC = makePageVC(at: currentIndex) {
            pvc.setViewControllers([nextVC], direction: delta > 0 ? .forward : .reverse, animated: true)
        } else if settings.pageTurnMode == .cover {
            animateCoverTransition(to: currentIndex, forward: delta > 0)
        } else {
            mountCoverTopPage(at: currentIndex)
        }
    }

    // MARK: - Smooth Cover Page Turn (WeRead Default Feel)

    private func animateCoverTransition(to targetIndex: Int, forward: Bool) {
        guard let nextVC = makePageVC(at: targetIndex), let oldTop = coverTopVC else {
            mountCoverTopPage(at: targetIndex)
            return
        }
        let width = view.bounds.width
        addChild(nextVC)
        nextVC.view.frame = view.bounds
        applyCoverShadow(to: nextVC.view)

        if forward {
            view.insertSubview(nextVC.view, belowSubview: oldTop.view)
            UIView.animate(withDuration: 0.24, delay: 0, options: [.curveEaseOut]) {
                oldTop.view.frame.origin.x = -width
            } completion: { [weak self] _ in
                oldTop.willMove(toParent: nil)
                oldTop.view.removeFromSuperview()
                oldTop.removeFromParent()
                nextVC.didMove(toParent: self)
                self?.coverTopVC = nextVC
            }
        } else {
            nextVC.view.frame.origin.x = -width
            view.addSubview(nextVC.view)
            UIView.animate(withDuration: 0.24, delay: 0, options: [.curveEaseOut]) {
                nextVC.view.frame.origin.x = 0
            } completion: { [weak self] _ in
                oldTop.willMove(toParent: nil)
                oldTop.view.removeFromSuperview()
                oldTop.removeFromParent()
                nextVC.didMove(toParent: self)
                self?.coverTopVC = nextVC
            }
        }
    }

    @objc private func handleCoverPan(_ gesture: UIPanGestureRecognizer) {
        guard settings.pageTurnMode == .cover, let topVC = coverTopVC else { return }
        let translation = gesture.translation(in: view)
        let velocity = gesture.velocity(in: view)
        let width = max(1, view.bounds.width)

        switch gesture.state {
        case .began:
            coverPanDirection = 0
        case .changed:
            if coverPanDirection == 0 {
                if translation.x < -4 {
                    coverPanDirection = 1 // next
                    if currentIndex + 1 < pages.count, let under = makePageVC(at: currentIndex + 1) {
                        addChild(under)
                        under.view.frame = view.bounds
                        view.insertSubview(under.view, belowSubview: topVC.view)
                        under.didMove(toParent: self)
                        coverUnderVC = under
                    }
                } else if translation.x > 4 {
                    coverPanDirection = -1 // prev
                    if currentIndex - 1 >= 0, let prev = makePageVC(at: currentIndex - 1) {
                        addChild(prev)
                        prev.view.frame = view.bounds
                        prev.view.frame.origin.x = -width
                        applyCoverShadow(to: prev.view)
                        view.addSubview(prev.view)
                        prev.didMove(toParent: self)
                        coverUnderVC = prev
                    }
                }
            }
            if coverPanDirection == 1, coverUnderVC != nil {
                topVC.view.frame.origin.x = min(0, translation.x)
            } else if coverPanDirection == -1, let prevVC = coverUnderVC {
                prevVC.view.frame.origin.x = min(0, -width + max(0, translation.x))
            }
        case .ended, .cancelled:
            if coverPanDirection == 1 {
                if let under = coverUnderVC {
                    let shouldCommit = translation.x < -width * 0.25 || velocity.x < -400
                    UIView.animate(withDuration: 0.22, delay: 0, options: [.curveEaseOut]) {
                        topVC.view.frame.origin.x = shouldCommit ? -width : 0
                    } completion: { [weak self] _ in
                        guard let self else { return }
                        if shouldCommit {
                            topVC.willMove(toParent: nil)
                            topVC.view.removeFromSuperview()
                            topVC.removeFromParent()
                            self.coverTopVC = under
                            self.coverUnderVC = nil
                            self.currentIndex += 1
                            self.onPageChanged?(self.currentIndex)
                        } else {
                            under.willMove(toParent: nil)
                            under.view.removeFromSuperview()
                            under.removeFromParent()
                            self.coverUnderVC = nil
                        }
                    }
                } else if translation.x < -width * 0.25 {
                    onRequestNextChapter?()
                }
            } else if coverPanDirection == -1 {
                if let prev = coverUnderVC {
                    let shouldCommit = translation.x > width * 0.25 || velocity.x > 400
                    UIView.animate(withDuration: 0.22, delay: 0, options: [.curveEaseOut]) {
                        prev.view.frame.origin.x = shouldCommit ? 0 : -width
                    } completion: { [weak self] _ in
                        guard let self else { return }
                        if shouldCommit {
                            topVC.willMove(toParent: nil)
                            topVC.view.removeFromSuperview()
                            topVC.removeFromParent()
                            self.coverTopVC = prev
                            self.coverUnderVC = nil
                            self.currentIndex -= 1
                            self.onPageChanged?(self.currentIndex)
                        } else {
                            prev.willMove(toParent: nil)
                            prev.view.removeFromSuperview()
                            prev.removeFromParent()
                            self.coverUnderVC = nil
                        }
                    }
                } else if translation.x > width * 0.25 {
                    onRequestPrevChapter?()
                }
            }
            coverPanDirection = 0
        default:
            break
        }
    }

    // MARK: - UIPageViewControllerDataSource & Delegate

    public func pageViewController(
        _ pageViewController: UIPageViewController,
        viewControllerBefore viewController: UIViewController
    ) -> UIViewController? {
        guard let vc = viewController as? ReaderPageViewController else { return nil }
        let prevIdx = vc.slice.pageIndex - 1
        if prevIdx < 0 {
            DispatchQueue.main.async { [weak self] in self?.onRequestPrevChapter?() }
            return nil
        }
        return makePageVC(at: prevIdx)
    }

    public func pageViewController(
        _ pageViewController: UIPageViewController,
        viewControllerAfter viewController: UIViewController
    ) -> UIViewController? {
        guard let vc = viewController as? ReaderPageViewController else { return nil }
        let nextIdx = vc.slice.pageIndex + 1
        if nextIdx >= pages.count {
            DispatchQueue.main.async { [weak self] in self?.onRequestNextChapter?() }
            return nil
        }
        return makePageVC(at: nextIdx)
    }

    public func pageViewController(
        _ pageViewController: UIPageViewController,
        didFinishAnimating finished: Bool,
        previousViewControllers: [UIViewController],
        transitionCompleted completed: Bool
    ) {
        guard completed, let vc = pageViewController.viewControllers?.first as? ReaderPageViewController else { return }
        currentIndex = vc.slice.pageIndex
        onPageChanged?(currentIndex)
    }

    // MARK: - UIGestureRecognizerDelegate

    public func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer is UIPanGestureRecognizer {
            return settings.pageTurnMode == .cover
        }
        return true
    }

    public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if touch.view is UIControl { return false }
        return true
    }
}
