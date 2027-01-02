import SwiftUI
import UIKit

public struct PageTurnContainerView: UIViewControllerRepresentable {
    public let pages: [ReaderPageSlice]
    public let currentPageIndex: Int
    public let paginationRevision: UUID
    public let prevChapterLastPage: ReaderPageSlice?
    public let nextChapterFirstPage: ReaderPageSlice?
    public let settings: ReaderSettings
    public let isInteractionLocked: Bool
    public let chapterHighlights: [ReaderHighlightNote]
    public let activeSpeakingRange: NSRange?
    public let programmaticTurnToken: UUID
    public let programmaticTurnDelta: Int
    public let onPageChanged: (Int) -> Void
    public let onRequestNextChapter: () -> Void
    public let onRequestPrevChapter: () -> Void
    public let onToggleHUD: () -> Void
    public let onOpenCommentURL: (URL) -> Void
    public let onLongPressSelection: ((ReaderTextSelectionPayload) -> Void)?

    public init(
        pages: [ReaderPageSlice],
        currentPageIndex: Int,
        paginationRevision: UUID,
        prevChapterLastPage: ReaderPageSlice? = nil,
        nextChapterFirstPage: ReaderPageSlice? = nil,
        settings: ReaderSettings,
        isInteractionLocked: Bool = false,
        chapterHighlights: [ReaderHighlightNote] = [],
        activeSpeakingRange: NSRange? = nil,
        programmaticTurnToken: UUID = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!,
        programmaticTurnDelta: Int = 0,
        onPageChanged: @escaping (Int) -> Void,
        onRequestNextChapter: @escaping () -> Void,
        onRequestPrevChapter: @escaping () -> Void,
        onToggleHUD: @escaping () -> Void,
        onOpenCommentURL: @escaping (URL) -> Void,
        onLongPressSelection: ((ReaderTextSelectionPayload) -> Void)? = nil
    ) {
        self.pages = pages
        self.currentPageIndex = currentPageIndex
        self.paginationRevision = paginationRevision
        self.prevChapterLastPage = prevChapterLastPage
        self.nextChapterFirstPage = nextChapterFirstPage
        self.settings = settings
        self.isInteractionLocked = isInteractionLocked
        self.chapterHighlights = chapterHighlights
        self.activeSpeakingRange = activeSpeakingRange
        self.programmaticTurnToken = programmaticTurnToken
        self.programmaticTurnDelta = programmaticTurnDelta
        self.onPageChanged = onPageChanged
        self.onRequestNextChapter = onRequestNextChapter
        self.onRequestPrevChapter = onRequestPrevChapter
        self.onToggleHUD = onToggleHUD
        self.onOpenCommentURL = onOpenCommentURL
        self.onLongPressSelection = onLongPressSelection
    }

    public func makeUIViewController(context: Context) -> ReaderHostViewController {
        let vc = ReaderHostViewController(settings: settings)
        vc.onPageChanged = onPageChanged
        vc.onRequestNextChapter = onRequestNextChapter
        vc.onRequestPrevChapter = onRequestPrevChapter
        vc.onToggleHUD = onToggleHUD
        vc.onOpenCommentURL = onOpenCommentURL
        vc.onLongPressSelection = onLongPressSelection
        vc.update(
            pages: pages,
            currentIndex: currentPageIndex,
            paginationRevision: paginationRevision,
            prevChapterLastPage: prevChapterLastPage,
            nextChapterFirstPage: nextChapterFirstPage,
            settings: settings,
            isInteractionLocked: isInteractionLocked,
            chapterHighlights: chapterHighlights,
            activeSpeakingRange: activeSpeakingRange,
            programmaticTurnToken: programmaticTurnToken,
            programmaticTurnDelta: programmaticTurnDelta
        )
        return vc
    }

    public func updateUIViewController(_ uiViewController: ReaderHostViewController, context: Context) {
        uiViewController.onPageChanged = onPageChanged
        uiViewController.onRequestNextChapter = onRequestNextChapter
        uiViewController.onRequestPrevChapter = onRequestPrevChapter
        uiViewController.onToggleHUD = onToggleHUD
        uiViewController.onOpenCommentURL = onOpenCommentURL
        uiViewController.onLongPressSelection = onLongPressSelection
        uiViewController.update(
            pages: pages,
            currentIndex: currentPageIndex,
            paginationRevision: paginationRevision,
            prevChapterLastPage: prevChapterLastPage,
            nextChapterFirstPage: nextChapterFirstPage,
            settings: settings,
            isInteractionLocked: isInteractionLocked,
            chapterHighlights: chapterHighlights,
            activeSpeakingRange: activeSpeakingRange,
            programmaticTurnToken: programmaticTurnToken,
            programmaticTurnDelta: programmaticTurnDelta
        )
    }
}

/// Transparent wrapper around `UIPageViewController.view` that yields touches beginning
/// inside the leading screen-edge back-swipe strip (`x <= leftEdgeDismissGuardWidth`)
/// so `UINavigationController`'s interactive pop / zoom-dismiss gesture can claim them
/// without competing against `.curl` or `.slide` page-turn gestures. Taps in that strip
/// still fall through to `ReaderHostViewController.tapGesture`.
@MainActor
private final class LeftEdgeYieldingContainerView: UIView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if ReaderHostViewController.shouldYieldTouchToNavigationEdgeBack(at: point) {
            return nil
        }
        return super.hitTest(point, with: event)
    }
}

@MainActor
public final class ReaderHostViewController: UIViewController, UIPageViewControllerDataSource, UIPageViewControllerDelegate, UIGestureRecognizerDelegate {
    /// Leading screen-edge strip (pt) reserved for interactive right-swipe exit back to bookshelf/detail.
    public static let leftEdgeDismissGuardWidth: CGFloat = 22

    public static func shouldYieldTouchToNavigationEdgeBack(at point: CGPoint) -> Bool {
        point.x <= leftEdgeDismissGuardWidth
    }

    public var onPageChanged: ((Int) -> Void)?
    public var onRequestNextChapter: (() -> Void)?
    public var onRequestPrevChapter: (() -> Void)?
    public var onToggleHUD: (() -> Void)?
    public var onOpenCommentURL: ((URL) -> Void)?
    public var onLongPressSelection: ((ReaderTextSelectionPayload) -> Void)?

    private var pages: [ReaderPageSlice] = []
    private var prevChapterLastPage: ReaderPageSlice?
    private var nextChapterFirstPage: ReaderPageSlice?
    private var currentIndex: Int = 0
    private var paginationRevision: UUID?
    private var settings: ReaderSettings
    private var activeMode: PageTurnMode?
    private var chapterHighlights: [ReaderHighlightNote] = []
    private var activeSpeakingRange: NSRange?
    private var lastHandledProgrammaticTurnToken: UUID = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!

    private var pageViewController: UIPageViewController?
    private var pageViewWrapperView: LeftEdgeYieldingContainerView?
    private var coverTopVC: ReaderPageViewController?
    private var coverUnderVC: ReaderPageViewController?
    private var coverDimView: UIView?
    private var coverPanDirection: Int = 0 // -1 prev, +1 next
    private var coverPanCrossesChapter: Int = 0 // -1 prev chapter, 0 same, +1 next chapter
    private var isAnimatingPageTurn: Bool = false
    private var pendingContentRefresh: Bool = false
    private var pendingDataSourceReload: Bool = false
    private var isInteractionLocked: Bool = false
    private var tapGesture: UITapGestureRecognizer?
    private var panGesture: UIPanGestureRecognizer?

    private var currentChapterIndex: Int? {
        pages.first?.chapterIndex
    }

    var activePageViewControllerForTesting: ReaderPageViewController? {
        if let pvc = pageViewController {
            return pvc.viewControllers?.first as? ReaderPageViewController
        }
        return coverTopVC
    }

    var isBuiltInPageViewTapDisabledForTesting: Bool {
        guard let pvc = pageViewController else { return true }
        return pvc.gestureRecognizers
            .compactMap { $0 as? UITapGestureRecognizer }
            .allSatisfy { !$0.isEnabled }
    }

    var isInteractionLockedForTesting: Bool {
        isInteractionLocked
    }

    var arePageTurnGesturesEnabledForTesting: Bool {
        let hostTapEnabled = tapGesture?.isEnabled ?? false
        let hostPanEnabled = panGesture?.isEnabled ?? false
        let pvcPanEnabled = pageViewController?.gestureRecognizers
            .filter { !($0 is UITapGestureRecognizer) }
            .contains { $0.isEnabled } ?? false
        let pvcScrollEnabled = pageViewController?.view.subviews
            .compactMap { $0 as? UIScrollView }
            .contains { $0.isScrollEnabled } ?? false
        return hostTapEnabled || hostPanEnabled || pvcPanEnabled || pvcScrollEnabled
    }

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
        self.tapGesture = tap

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleCoverPan(_:)))
        pan.delegate = self
        view.addGestureRecognizer(pan)
        self.panGesture = pan

        applyInteractionLockState()
    }

    public override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if let wrapper = pageViewWrapperView {
            wrapper.frame = view.bounds
        }
        if let pvc = pageViewController {
            pvc.view.frame = pageViewWrapperView?.bounds ?? view.bounds
        }
        if coverPanDirection == 0 && !isAnimatingPageTurn, let top = coverTopVC {
            top.view.frame = view.bounds
            updateCoverShadowPath(for: top.view)
        }
    }

    public override func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
        if parent != nil {
            coordinateWithNavigationEdgePop()
        }
    }

    public override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        coordinateWithNavigationEdgePop()
    }

    private func coordinateWithNavigationEdgePop() {
        var edgeGestures: [UIGestureRecognizer] = []
        if let nav = navigationController {
            if let pop = nav.interactivePopGestureRecognizer {
                edgeGestures.append(pop)
            }
            for g in nav.view.gestureRecognizers ?? [] where g is UIScreenEdgePanGestureRecognizer {
                if !edgeGestures.contains(where: { $0 === g }) {
                    edgeGestures.append(g)
                }
            }
        }
        guard !edgeGestures.isEmpty else { return }
        for edge in edgeGestures {
            panGesture?.require(toFail: edge)
            if let pvc = pageViewController {
                for g in pvc.gestureRecognizers where !(g is UITapGestureRecognizer) {
                    g.require(toFail: edge)
                }
                for subview in pvc.view.subviews {
                    if let scrollView = subview as? UIScrollView {
                        scrollView.panGestureRecognizer.require(toFail: edge)
                    }
                }
            }
        }
    }

    public func update(
        pages: [ReaderPageSlice],
        currentIndex: Int,
        paginationRevision: UUID = UUID(),
        prevChapterLastPage: ReaderPageSlice? = nil,
        nextChapterFirstPage: ReaderPageSlice? = nil,
        settings: ReaderSettings,
        isInteractionLocked: Bool = false,
        chapterHighlights: [ReaderHighlightNote] = [],
        activeSpeakingRange: NSRange? = nil,
        programmaticTurnToken: UUID = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!,
        programmaticTurnDelta: Int = 0
    ) {
        let clampedIndex = pages.isEmpty ? 0 : min(max(0, currentIndex), pages.count - 1)
        let incomingSliceRevision = pages.first?.paginationRevision ?? paginationRevision
        let modeChanged = activeMode != settings.pageTurnMode
        let paginationChanged = self.paginationRevision != incomingSliceRevision
            || self.settings.paginationSignature != settings.paginationSignature
            || self.pages.count != pages.count
            || self.pages.first?.chapterIndex != pages.first?.chapterIndex
            || self.pages.first?.chapterTitle != pages.first?.chapterTitle
        let visualOnlyChanged = self.settings.theme != settings.theme
            || self.settings.paperTextureEnabled != settings.paperTextureEnabled
            || self.chapterHighlights != chapterHighlights
            || self.activeSpeakingRange != activeSpeakingRange
        let prevEdgeUpdated = self.prevChapterLastPage?.chapterIndex != prevChapterLastPage?.chapterIndex
            || self.prevChapterLastPage?.paginationRevision != prevChapterLastPage?.paginationRevision
        let nextEdgeUpdated = self.nextChapterFirstPage?.chapterIndex != nextChapterFirstPage?.chapterIndex
            || self.nextChapterFirstPage?.paginationRevision != nextChapterFirstPage?.paginationRevision

        self.pages = pages
        self.prevChapterLastPage = prevChapterLastPage
        self.nextChapterFirstPage = nextChapterFirstPage
        self.settings = settings
        self.paginationRevision = incomingSliceRevision
        self.isInteractionLocked = isInteractionLocked
        self.chapterHighlights = chapterHighlights
        self.activeSpeakingRange = activeSpeakingRange
        view.backgroundColor = settings.theme.uiBackgroundColor

        if modeChanged {
            isAnimatingPageTurn = false
            pendingContentRefresh = false
            pendingDataSourceReload = false
            self.currentIndex = clampedIndex
            rebuildPresentationMode()
        } else if paginationChanged {
            self.currentIndex = clampedIndex
            if isAnimatingPageTurn {
                pendingContentRefresh = true
            } else {
                refreshActivePageInPlace()
            }
        } else if self.currentIndex != clampedIndex {
            if isAnimatingPageTurn {
                applyInteractionLockState()
                return
            }
            let forward = clampedIndex > self.currentIndex
            self.currentIndex = clampedIndex
            jumpToCurrentPage(animated: false, forward: forward)
        } else {
            if visualOnlyChanged {
                applyVisualStateToVisiblePages()
            }
            if (prevEdgeUpdated || nextEdgeUpdated),
               coverPanDirection == 0,
               let pvc = pageViewController,
               (settings.pageTurnMode == .curl || settings.pageTurnMode == .slide) {
                if isAnimatingPageTurn {
                    pendingDataSourceReload = true
                } else {
                    pvc.dataSource = nil
                    pvc.dataSource = self
                }
            }
        }

        // Programmatic animated turn channel (volume button / auto-reading).
        if programmaticTurnDelta != 0 && programmaticTurnToken != lastHandledProgrammaticTurnToken {
            lastHandledProgrammaticTurnToken = programmaticTurnToken
            if !isInteractionLocked && !isAnimatingPageTurn && coverPanDirection == 0 {
                turnPage(delta: programmaticTurnDelta)
            }
        }

        applyInteractionLockState()
    }

    /// Triggers an animated page turn in the active page-turn mode (exposed for tests and external controls).
    public func stepPageAnimated(delta: Int) {
        guard !isInteractionLocked, !isAnimatingPageTurn, coverPanDirection == 0 else { return }
        turnPage(delta: delta)
    }

    private func applyVisualStateToVisiblePages() {
        pageViewController?.view.backgroundColor = settings.theme.uiBackgroundColor
        if let pvc = pageViewController {
            for vc in pvc.viewControllers ?? [] {
                (vc as? ReaderPageViewController)?.applyVisualState(
                    settings: settings,
                    highlights: chapterHighlights,
                    speakingRange: activeSpeakingRange
                )
            }
        }
        coverTopVC?.applyVisualState(
            settings: settings,
            highlights: chapterHighlights,
            speakingRange: activeSpeakingRange
        )
        coverUnderVC?.applyVisualState(
            settings: settings,
            highlights: chapterHighlights,
            speakingRange: activeSpeakingRange
        )
    }

    public func setInteractionLocked(_ locked: Bool) {
        isInteractionLocked = locked
        applyInteractionLockState()
    }

    private func applyInteractionLockState() {
        let enabled = !isInteractionLocked
        tapGesture?.isEnabled = enabled
        panGesture?.isEnabled = enabled
        if let pvc = pageViewController {
            for gesture in pvc.gestureRecognizers {
                if gesture is UITapGestureRecognizer {
                    gesture.isEnabled = false
                } else {
                    gesture.isEnabled = enabled
                }
            }
            for subview in pvc.view.subviews {
                if let scrollView = subview as? UIScrollView {
                    scrollView.isScrollEnabled = enabled
                }
            }
        }
        if isInteractionLocked {
            cancelInFlightCoverPanIfNeeded()
        }
    }

    private func cancelInFlightCoverPanIfNeeded() {
        guard coverPanDirection != 0 else { return }
        coverPanDirection = 0
        coverPanCrossesChapter = 0
        coverDimView?.removeFromSuperview()
        coverDimView = nil
        if let under = coverUnderVC {
            under.willMove(toParent: nil)
            under.view.removeFromSuperview()
            under.removeFromParent()
            coverUnderVC = nil
        }
        if let top = coverTopVC {
            top.view.frame = view.bounds
        }
    }

    private func flushDeferredUpdatesAfterAnimation() {
        isAnimatingPageTurn = false
        if pendingContentRefresh {
            pendingContentRefresh = false
            pendingDataSourceReload = false
            refreshActivePageInPlace()
        } else if pendingDataSourceReload {
            pendingDataSourceReload = false
            if let pvc = pageViewController,
               (settings.pageTurnMode == .curl || settings.pageTurnMode == .slide) {
                pvc.dataSource = nil
                pvc.dataSource = self
            }
        }
    }

    private func refreshActivePageInPlace() {
        guard !pages.isEmpty else {
            teardownChildren()
            return
        }
        let targetSlice = pages.indices.contains(currentIndex) ? pages[currentIndex] : nil
        switch settings.pageTurnMode {
        case .curl, .slide:
            if let pvc = pageViewController {
                pvc.view.backgroundColor = settings.theme.uiBackgroundColor
                // Reuse already-mounted adjacent preview VC when promoting across a chapter boundary
                // to eliminate flicker and prevent UIPageViewController stalls.
                if let targetSlice,
                   let activeVC = pvc.viewControllers?.first as? ReaderPageViewController,
                   activeVC.slice.chapterIndex == targetSlice.chapterIndex,
                   activeVC.slice.pageIndex == targetSlice.pageIndex,
                   activeVC.slice.paginationRevision == targetSlice.paginationRevision {
                    activeVC.applyVisualState(
                        settings: settings,
                        highlights: chapterHighlights,
                        speakingRange: activeSpeakingRange
                    )
                    pvc.dataSource = nil
                    pvc.dataSource = self
                    return
                }
                pvc.dataSource = nil
                pvc.dataSource = self
                if let fresh = makePageVC(at: currentIndex) {
                    pvc.setViewControllers([fresh], direction: .forward, animated: false)
                }
            } else {
                rebuildPresentationMode()
            }
        case .cover, .scroll, .none:
            if let targetSlice,
               let topVC = coverTopVC,
               coverUnderVC == nil,
               topVC.slice.chapterIndex == targetSlice.chapterIndex,
               topVC.slice.pageIndex == targetSlice.pageIndex,
               topVC.slice.paginationRevision == targetSlice.paginationRevision {
                topVC.applyVisualState(
                    settings: settings,
                    highlights: chapterHighlights,
                    speakingRange: activeSpeakingRange
                )
                return
            }
            mountCoverTopPage(at: currentIndex)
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
            // Disable UIPageViewController's built-in tap recognizer so it never double-fires
            // or cancels our custom tap-zone page-turn animation (especially in .pageCurl mode).
            for gesture in pvc.gestureRecognizers where gesture is UITapGestureRecognizer {
                gesture.isEnabled = false
            }
            let wrapper = LeftEdgeYieldingContainerView(frame: view.bounds)
            wrapper.backgroundColor = .clear
            wrapper.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(wrapper)
            pageViewWrapperView = wrapper

            addChild(pvc)
            pvc.view.frame = wrapper.bounds
            pvc.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            wrapper.addSubview(pvc.view)
            pvc.didMove(toParent: self)
            if let initial = makePageVC(at: currentIndex) {
                pvc.setViewControllers([initial], direction: .forward, animated: false)
            }
            pageViewController = pvc
            coordinateWithNavigationEdgePop()
            applyInteractionLockState()

        case .cover, .scroll, .none:
            mountCoverTopPage(at: currentIndex)
            coordinateWithNavigationEdgePop()
            applyInteractionLockState()
        }
    }

    private func teardownChildren() {
        for child in children {
            child.willMove(toParent: nil)
            child.view.removeFromSuperview()
            child.removeFromParent()
        }
        coverDimView?.removeFromSuperview()
        coverDimView = nil
        pageViewWrapperView?.removeFromSuperview()
        pageViewWrapperView = nil
        pageViewController = nil
        coverTopVC = nil
        coverUnderVC = nil
        coverPanDirection = 0
        coverPanCrossesChapter = 0
        isAnimatingPageTurn = false
    }

    private func makePageVC(at index: Int) -> ReaderPageViewController? {
        guard pages.indices.contains(index) else { return nil }
        return makePageVC(for: pages[index])
    }

    private func makePageVC(for slice: ReaderPageSlice) -> ReaderPageViewController {
        let isCurrentChapter = (slice.chapterIndex == currentChapterIndex)
        return ReaderPageViewController(
            slice: slice,
            settings: settings,
            chapterHighlights: isCurrentChapter ? chapterHighlights : [],
            activeSpeakingRange: isCurrentChapter ? activeSpeakingRange : nil,
            onOpenCommentURL: { [weak self] url in self?.onOpenCommentURL?(url) },
            onOpenChapterReview: { [weak self] url in self?.onOpenCommentURL?(url) },
            onLongPressSelection: { [weak self] payload in self?.onLongPressSelection?(payload) }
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
        target.layer.shadowOpacity = 0.24
        target.layer.shadowOffset = CGSize(width: 5, height: 0)
        target.layer.shadowRadius = 12
        updateCoverShadowPath(for: target)
    }

    private func updateCoverShadowPath(for target: UIView) {
        if target.bounds.width > 0 && target.bounds.height > 0 {
            target.layer.shadowPath = UIBezierPath(rect: target.bounds).cgPath
        }
    }

    private func attachCoverDimOverlay(above targetView: UIView, initialAlpha: CGFloat) -> UIView {
        coverDimView?.removeFromSuperview()
        let dim = UIView(frame: view.bounds)
        dim.backgroundColor = UIColor.black.withAlphaComponent(0.18)
        dim.alpha = initialAlpha
        dim.isUserInteractionEnabled = false
        dim.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.insertSubview(dim, aboveSubview: targetView)
        coverDimView = dim
        return dim
    }

    private func jumpToCurrentPage(animated: Bool, forward: Bool) {
        guard let vc = makePageVC(at: currentIndex) else { return }
        if let pvc = pageViewController {
            pvc.setViewControllers([vc], direction: forward ? .forward : .reverse, animated: animated)
        } else {
            mountCoverTopPage(at: currentIndex)
        }
    }

    // MARK: - Configurable Tap Zones (Standard / Fanqie Single-Hand / Left-Hand)

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        guard !isInteractionLocked, coverPanDirection == 0, !isAnimatingPageTurn else { return }
        let loc = gesture.location(in: view)
        let action = settings.tapZoneMode.resolveAction(at: loc, in: view.bounds.size)
        switch action {
        case .previousPage:
            turnPage(delta: -1)
        case .nextPage:
            turnPage(delta: 1)
        case .toggleHUD:
            onToggleHUD?()
        }
    }

    private func turnPage(delta: Int) {
        guard !pages.isEmpty, !isAnimatingPageTurn else { return }
        let target = currentIndex + delta
        if target < 0 {
            if let prevEdge = prevChapterLastPage {
                animateTransitionIntoAdjacentSlice(prevEdge, forward: false) { [weak self] in
                    self?.onRequestPrevChapter?()
                }
            } else {
                onRequestPrevChapter?()
            }
            return
        }
        if target >= pages.count {
            if let nextEdge = nextChapterFirstPage {
                animateTransitionIntoAdjacentSlice(nextEdge, forward: true) { [weak self] in
                    self?.onRequestNextChapter?()
                }
            } else {
                onRequestNextChapter?()
            }
            return
        }

        currentIndex = target
        if let pvc = pageViewController, let nextVC = makePageVC(at: currentIndex) {
            isAnimatingPageTurn = true
            let committedIndex = currentIndex
            pvc.setViewControllers([nextVC], direction: delta > 0 ? .forward : .reverse, animated: true) { [weak self] _ in
                guard let self else { return }
                self.flushDeferredUpdatesAfterAnimation()
                self.onPageChanged?(committedIndex)
            }
        } else if settings.pageTurnMode == .cover {
            let committedIndex = currentIndex
            animateCoverTransition(to: currentIndex, forward: delta > 0) { [weak self] in
                self?.onPageChanged?(committedIndex)
            }
        } else {
            mountCoverTopPage(at: currentIndex)
            onPageChanged?(currentIndex)
        }
    }

    private func animateTransitionIntoAdjacentSlice(
        _ slice: ReaderPageSlice,
        forward: Bool,
        completion: @escaping () -> Void
    ) {
        let nextVC = makePageVC(for: slice)
        if let pvc = pageViewController {
            isAnimatingPageTurn = true
            pvc.setViewControllers([nextVC], direction: forward ? .forward : .reverse, animated: true) { [weak self] _ in
                self?.flushDeferredUpdatesAfterAnimation()
                completion()
            }
        } else if settings.pageTurnMode == .cover {
            animateCoverTransition(toViewController: nextVC, forward: forward, completion: completion)
        } else if settings.pageTurnMode == .none {
            replaceCoverTopImmediately(with: nextVC)
            completion()
        } else {
            completion()
        }
    }

    private func replaceCoverTopImmediately(with nextVC: ReaderPageViewController) {
        if let oldTop = coverTopVC {
            oldTop.willMove(toParent: nil)
            oldTop.view.removeFromSuperview()
            oldTop.removeFromParent()
        }
        addChild(nextVC)
        nextVC.view.frame = view.bounds
        nextVC.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(nextVC.view)
        nextVC.didMove(toParent: self)
        coverTopVC = nextVC
    }

    // MARK: - Smooth Cover Page Turn (Seamless 3-Chapter Support)

    private func animateCoverTransition(to targetIndex: Int, forward: Bool, completion: (() -> Void)? = nil) {
        guard let nextVC = makePageVC(at: targetIndex) else {
            mountCoverTopPage(at: targetIndex)
            completion?()
            return
        }
        animateCoverTransition(toViewController: nextVC, forward: forward, completion: completion)
    }

    private func animateCoverTransition(
        toViewController nextVC: ReaderPageViewController,
        forward: Bool,
        completion: (() -> Void)?
    ) {
        guard let oldTop = coverTopVC else {
            completion?()
            return
        }
        view.layoutIfNeeded()
        let width = max(view.bounds.width, UIScreen.main.bounds.width)
        isAnimatingPageTurn = true

        addChild(nextVC)
        nextVC.view.frame = view.bounds
        nextVC.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        applyCoverShadow(to: nextVC.view)
        applyCoverShadow(to: oldTop.view)

        if forward {
            view.insertSubview(nextVC.view, belowSubview: oldTop.view)
            let dim = attachCoverDimOverlay(above: nextVC.view, initialAlpha: 1.0)
            UIView.animate(withDuration: 0.28, delay: 0, options: [.curveEaseOut]) {
                oldTop.view.frame.origin.x = -width
                dim.alpha = 0
            } completion: { [weak self] _ in
                guard let self else { return }
                dim.removeFromSuperview()
                if self.coverDimView === dim { self.coverDimView = nil }
                oldTop.willMove(toParent: nil)
                oldTop.view.removeFromSuperview()
                oldTop.removeFromParent()
                nextVC.didMove(toParent: self)
                self.coverTopVC = nextVC
                self.flushDeferredUpdatesAfterAnimation()
                completion?()
            }
        } else {
            let dim = attachCoverDimOverlay(above: oldTop.view, initialAlpha: 0.0)
            nextVC.view.frame.origin.x = -width
            view.addSubview(nextVC.view)
            UIView.animate(withDuration: 0.28, delay: 0, options: [.curveEaseOut]) {
                nextVC.view.frame.origin.x = 0
                dim.alpha = 1.0
            } completion: { [weak self] _ in
                guard let self else { return }
                dim.removeFromSuperview()
                if self.coverDimView === dim { self.coverDimView = nil }
                oldTop.willMove(toParent: nil)
                oldTop.view.removeFromSuperview()
                oldTop.removeFromParent()
                nextVC.didMove(toParent: self)
                self.coverTopVC = nextVC
                self.flushDeferredUpdatesAfterAnimation()
                completion?()
            }
        }
    }

    @objc private func handleCoverPan(_ gesture: UIPanGestureRecognizer) {
        guard !isInteractionLocked else { return }
        if settings.pageTurnMode == .none {
            guard !isAnimatingPageTurn, gesture.state == .ended else { return }
            let translation = gesture.translation(in: view)
            let velocity = gesture.velocity(in: view)
            if translation.x < -36 || velocity.x < -320 {
                turnPage(delta: 1)
            } else if translation.x > 36 || velocity.x > 320 {
                turnPage(delta: -1)
            }
            return
        }
        guard settings.pageTurnMode == .cover, !isAnimatingPageTurn, let topVC = coverTopVC else { return }
        let translation = gesture.translation(in: view)
        let velocity = gesture.velocity(in: view)
        let width = max(1, view.bounds.width)

        switch gesture.state {
        case .began:
            coverPanDirection = 0
            coverPanCrossesChapter = 0
        case .changed:
            if coverPanDirection == 0 {
                if translation.x < -4 {
                    coverPanDirection = 1 // next
                    if currentIndex + 1 < pages.count, let under = makePageVC(at: currentIndex + 1) {
                        mountCoverUnder(under, below: topVC)
                        _ = attachCoverDimOverlay(above: under.view, initialAlpha: 1.0)
                        coverPanCrossesChapter = 0
                    } else if let nextEdge = nextChapterFirstPage {
                        let under = makePageVC(for: nextEdge)
                        mountCoverUnder(under, below: topVC)
                        _ = attachCoverDimOverlay(above: under.view, initialAlpha: 1.0)
                        coverPanCrossesChapter = 1
                    }
                } else if translation.x > 4 {
                    coverPanDirection = -1 // prev
                    if currentIndex - 1 >= 0, let prev = makePageVC(at: currentIndex - 1) {
                        _ = attachCoverDimOverlay(above: topVC.view, initialAlpha: 0.0)
                        mountCoverOverLeft(prev, width: width)
                        coverPanCrossesChapter = 0
                    } else if let prevEdge = prevChapterLastPage {
                        _ = attachCoverDimOverlay(above: topVC.view, initialAlpha: 0.0)
                        mountCoverOverLeft(makePageVC(for: prevEdge), width: width)
                        coverPanCrossesChapter = -1
                    }
                }
            }
            if coverPanDirection == 1, coverUnderVC != nil {
                let offsetX = min(0, translation.x)
                topVC.view.frame.origin.x = offsetX
                let progress = min(1, max(0, -offsetX / width))
                coverDimView?.alpha = 1.0 - progress
            } else if coverPanDirection == 1, coverUnderVC == nil {
                // Rubber-band resistance when next chapter is not yet prefetched or at end of book.
                let damped = max(-width * 0.28, min(0, translation.x * 0.28))
                topVC.view.frame.origin.x = damped
            } else if coverPanDirection == -1, let prevVC = coverUnderVC {
                let offsetX = min(0, -width + max(0, translation.x))
                prevVC.view.frame.origin.x = offsetX
                let progress = min(1, max(0, (offsetX + width) / width))
                coverDimView?.alpha = progress
            } else if coverPanDirection == -1, coverUnderVC == nil {
                let damped = min(width * 0.28, max(0, translation.x * 0.28))
                topVC.view.frame.origin.x = damped
            }
        case .ended, .cancelled:
            let crossed = coverPanCrossesChapter
            if coverPanDirection == 1 {
                if let under = coverUnderVC {
                    let shouldCommit = translation.x < -width * 0.22 || velocity.x < -360
                    let targetX: CGFloat = shouldCommit ? -width : 0
                    let remaining = abs(targetX - topVC.view.frame.origin.x)
                    let duration = Self.adaptiveCoverDuration(remainingDistance: remaining, velocity: abs(velocity.x))
                    let dim = coverDimView
                    isAnimatingPageTurn = true
                    UIView.animate(withDuration: duration, delay: 0, options: [.curveEaseOut]) {
                        topVC.view.frame.origin.x = targetX
                        dim?.alpha = shouldCommit ? 0 : 1
                    } completion: { [weak self] _ in
                        guard let self else { return }
                        dim?.removeFromSuperview()
                        if self.coverDimView === dim { self.coverDimView = nil }
                        if shouldCommit {
                            topVC.willMove(toParent: nil)
                            topVC.view.removeFromSuperview()
                            topVC.removeFromParent()
                            self.coverTopVC = under
                            self.coverUnderVC = nil
                            self.flushDeferredUpdatesAfterAnimation()
                            if crossed == 1 {
                                self.onRequestNextChapter?()
                            } else {
                                self.currentIndex += 1
                                self.onPageChanged?(self.currentIndex)
                            }
                        } else {
                            under.willMove(toParent: nil)
                            under.view.removeFromSuperview()
                            under.removeFromParent()
                            self.coverUnderVC = nil
                            self.flushDeferredUpdatesAfterAnimation()
                        }
                    }
                } else {
                    let shouldAdvance = translation.x < -width * 0.20 || velocity.x < -420
                    UIView.animate(withDuration: 0.24, delay: 0, usingSpringWithDamping: 0.85, initialSpringVelocity: 0.3) {
                        topVC.view.frame.origin.x = 0
                    }
                    if shouldAdvance {
                        onRequestNextChapter?()
                    }
                }
            } else if coverPanDirection == -1 {
                if let prev = coverUnderVC {
                    let shouldCommit = translation.x > width * 0.22 || velocity.x > 360
                    let targetX: CGFloat = shouldCommit ? 0 : -width
                    let remaining = abs(targetX - prev.view.frame.origin.x)
                    let duration = Self.adaptiveCoverDuration(remainingDistance: remaining, velocity: abs(velocity.x))
                    let dim = coverDimView
                    isAnimatingPageTurn = true
                    UIView.animate(withDuration: duration, delay: 0, options: [.curveEaseOut]) {
                        prev.view.frame.origin.x = targetX
                        dim?.alpha = shouldCommit ? 1 : 0
                    } completion: { [weak self] _ in
                        guard let self else { return }
                        dim?.removeFromSuperview()
                        if self.coverDimView === dim { self.coverDimView = nil }
                        if shouldCommit {
                            topVC.willMove(toParent: nil)
                            topVC.view.removeFromSuperview()
                            topVC.removeFromParent()
                            self.coverTopVC = prev
                            self.coverUnderVC = nil
                            self.flushDeferredUpdatesAfterAnimation()
                            if crossed == -1 {
                                self.onRequestPrevChapter?()
                            } else {
                                self.currentIndex -= 1
                                self.onPageChanged?(self.currentIndex)
                            }
                        } else {
                            prev.willMove(toParent: nil)
                            prev.view.removeFromSuperview()
                            prev.removeFromParent()
                            self.coverUnderVC = nil
                            self.flushDeferredUpdatesAfterAnimation()
                        }
                    }
                } else {
                    let shouldGoPrev = translation.x > width * 0.20 || velocity.x > 420
                    UIView.animate(withDuration: 0.24, delay: 0, usingSpringWithDamping: 0.85, initialSpringVelocity: 0.3) {
                        topVC.view.frame.origin.x = 0
                    }
                    if shouldGoPrev {
                        onRequestPrevChapter?()
                    }
                }
            }
            coverPanDirection = 0
            coverPanCrossesChapter = 0
        default:
            break
        }
    }

    public nonisolated static func adaptiveCoverDuration(remainingDistance: CGFloat, velocity: CGFloat) -> TimeInterval {
        let speed = max(650.0, velocity)
        let raw = TimeInterval(remainingDistance / speed)
        return min(0.28, max(0.14, raw))
    }

    private func mountCoverUnder(_ under: ReaderPageViewController, below topVC: ReaderPageViewController) {
        addChild(under)
        under.view.frame = view.bounds
        under.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.insertSubview(under.view, belowSubview: topVC.view)
        under.didMove(toParent: self)
        coverUnderVC = under
    }

    private func mountCoverOverLeft(_ prev: ReaderPageViewController, width: CGFloat) {
        addChild(prev)
        prev.view.frame = view.bounds
        prev.view.frame.origin.x = -width
        prev.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        applyCoverShadow(to: prev.view)
        view.addSubview(prev.view)
        prev.didMove(toParent: self)
        coverUnderVC = prev
    }

    // MARK: - UIPageViewControllerDataSource & Delegate (Zero Speculative Chapter-Skip)

    public func pageViewController(
        _ pageViewController: UIPageViewController,
        viewControllerBefore viewController: UIViewController
    ) -> UIViewController? {
        guard let vc = viewController as? ReaderPageViewController,
              vc.slice.chapterIndex == currentChapterIndex else {
            return nil
        }
        let prevIdx = vc.slice.pageIndex - 1
        if prevIdx >= 0 {
            return makePageVC(at: prevIdx)
        }
        return prevChapterLastPage.map { makePageVC(for: $0) }
    }

    public func pageViewController(
        _ pageViewController: UIPageViewController,
        viewControllerAfter viewController: UIViewController
    ) -> UIViewController? {
        guard let vc = viewController as? ReaderPageViewController,
              vc.slice.chapterIndex == currentChapterIndex else {
            return nil
        }
        let nextIdx = vc.slice.pageIndex + 1
        if nextIdx < pages.count {
            return makePageVC(at: nextIdx)
        }
        return nextChapterFirstPage.map { makePageVC(for: $0) }
    }

    public func pageViewController(
        _ pageViewController: UIPageViewController,
        didFinishAnimating finished: Bool,
        previousViewControllers: [UIViewController],
        transitionCompleted completed: Bool
    ) {
        guard completed, let vc = pageViewController.viewControllers?.first as? ReaderPageViewController else { return }
        if vc.slice.chapterIndex == currentChapterIndex {
            currentIndex = vc.slice.pageIndex
            onPageChanged?(currentIndex)
        } else if vc.slice.chapterIndex == nextChapterFirstPage?.chapterIndex {
            onRequestNextChapter?()
        } else if vc.slice.chapterIndex == prevChapterLastPage?.chapterIndex {
            onRequestPrevChapter?()
        }
    }

    // MARK: - UIGestureRecognizerDelegate

    public func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard !isInteractionLocked else { return false }
        if let pan = gestureRecognizer as? UIPanGestureRecognizer {
            guard settings.pageTurnMode == .cover || settings.pageTurnMode == .none else { return false }
            let location = pan.location(in: view)
            let velocity = pan.velocity(in: view)
            // Yield leading-edge rightward swipes to UINavigationController interactive pop / zoom-dismiss.
            if Self.shouldYieldTouchToNavigationEdgeBack(at: location), velocity.x >= 0 {
                return false
            }
            return true
        }
        return true
    }

    public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard !isInteractionLocked else { return false }
        if touch.view is UIControl { return false }
        if gestureRecognizer === panGesture {
            let point = touch.location(in: view)
            if Self.shouldYieldTouchToNavigationEdgeBack(at: point) {
                return false
            }
        }
        return true
    }
}

/// Keeps `UINavigationController.interactivePopGestureRecognizer` enabled while `ReaderView`
/// hides the navigation bar via `.toolbar(.hidden, for: .navigationBar)`, restoring the
/// original delegate cleanly when the reader disappears.
public struct ReaderNavigationEdgePopEnabler: UIViewControllerRepresentable {
    public let isEnabled: Bool

    public init(isEnabled: Bool) {
        self.isEnabled = isEnabled
    }

    public func makeUIViewController(context: Context) -> ReaderNavigationEdgePopController {
        let vc = ReaderNavigationEdgePopController()
        vc.isEdgePopEnabled = isEnabled
        return vc
    }

    public func updateUIViewController(_ uiViewController: ReaderNavigationEdgePopController, context: Context) {
        uiViewController.isEdgePopEnabled = isEnabled
        uiViewController.applyPopGestureState()
    }
}

@MainActor
public final class ReaderNavigationEdgePopController: UIViewController, UIGestureRecognizerDelegate {
    public var isEdgePopEnabled: Bool = true
    private weak var boundNavigationController: UINavigationController?
    private weak var previousPopDelegate: UIGestureRecognizerDelegate?
    private var didInstallDelegate = false

    public override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        installIfNeeded()
        applyPopGestureState()
    }

    public override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        restoreOriginalDelegate()
    }

    private func installIfNeeded() {
        guard let nav = navigationController, let popGesture = nav.interactivePopGestureRecognizer else { return }
        if boundNavigationController !== nav {
            restoreOriginalDelegate()
            boundNavigationController = nav
            previousPopDelegate = popGesture.delegate
            popGesture.delegate = self
            didInstallDelegate = true
        }
    }

    public func applyPopGestureState() {
        installIfNeeded()
        guard let nav = boundNavigationController ?? navigationController,
              let popGesture = nav.interactivePopGestureRecognizer else {
            return
        }
        popGesture.isEnabled = isEdgePopEnabled && nav.viewControllers.count > 1
    }

    private func restoreOriginalDelegate() {
        guard didInstallDelegate else { return }
        if let nav = boundNavigationController,
           let popGesture = nav.interactivePopGestureRecognizer,
           popGesture.delegate === self {
            popGesture.delegate = previousPopDelegate
            popGesture.isEnabled = true
        }
        didInstallDelegate = false
        boundNavigationController = nil
        previousPopDelegate = nil
    }

    public func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard isEdgePopEnabled else { return false }
        guard let nav = boundNavigationController ?? navigationController else { return false }
        return nav.viewControllers.count > 1
    }

    public func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        false
    }
}
