import CoreGraphics
import Foundation

/// Single source of truth for top-level reader overlay presentation.
/// Aligned with WeRead / Fanqie / Apple Books / Qidian / Legado interaction rules.
public enum ReaderOverlayMode: Equatable, Sendable {
    /// Immersive reading: body gestures, tap zones, scroll, comment links, and volume keys are active.
    case reading
    /// Top + bottom floating Liquid Glass HUD menu: underlying reading surface is strictly locked.
    case menu
    /// Bottom live typography dock: upper viewport stays clear for live preview; underlying surface is locked.
    case appearance
}

/// Mutually exclusive modal sheets/dialogs launched from the reader.
public enum ReaderModalSheet: Equatable, Sendable {
    case catalog
    case moreSettings
    case ttsSettings
    case sourceSwitch
    case cacheMenu
    case comment(URL)
}

/// Identifies a specific book launch origin so iOS 26 `.navigationTransition(.zoom(...))`
/// animates directly out of and back into the exact tapped cover without namespace collisions.
public struct ReaderLaunchRoute: Identifiable, Hashable, Sendable {
    public let book: BookItem
    public let sourceID: String

    public var id: String { "\(sourceID)::\(book.id)" }

    public init(book: BookItem, sourceID: String) {
        self.book = book
        self.sourceID = sourceID
    }
}

/// Pure deterministic state machine governing all GlassRead reader overlays,
/// gesture locks, system chrome visibility, and sheet transitions.
public struct ReaderInteractionState: Equatable, Sendable {
    public var overlay: ReaderOverlayMode
    public var activeSheet: ReaderModalSheet?

    public init(
        overlay: ReaderOverlayMode = .reading,
        activeSheet: ReaderModalSheet? = nil
    ) {
        self.overlay = overlay
        self.activeSheet = activeSheet
    }

    /// Underlying page-turn, scroll, and inline comment links are ONLY active in pure immersive reading.
    public var allowsPageInteraction: Bool {
        overlay == .reading && activeSheet == nil
    }

    /// Interactive left-edge swipe back to bookshelf/detail is active whenever no modal sheet is presented.
    public var allowsInteractiveEdgeDismiss: Bool {
        activeSheet == nil
    }

    /// Hardware volume-button page turns are strictly paused whenever any menu, dock, or sheet is open.
    public func allowsVolumePageTurn(
        settingEnabled: Bool,
        pageTurnMode: PageTurnMode,
        isTTSActive: Bool
    ) -> Bool {
        settingEnabled && pageTurnMode != .scroll && !isTTSActive && allowsPageInteraction
    }

    /// Floating top/bottom HUD menu visibility.
    public var showsMainMenu: Bool {
        overlay == .menu && activeSheet == nil
    }

    /// Floating bottom live appearance dock visibility (temporarily yields while More Settings sheet is open
    /// so the user never sees two stacked bottom panels and gets an unobstructed live preview).
    public var showsAppearanceDock: Bool {
        overlay == .appearance && activeSheet == nil
    }

    /// Status bar shows when the main menu or any modal sheet is presented; hidden during immersive reading
    /// and live appearance preview.
    public var showsStatusBar: Bool {
        overlay == .menu || activeSheet != nil
    }

    /// Auto-dim the bottom Home Indicator only in immersive reading so footer metrics stay unobstructed.
    public var hidesSystemHomeIndicator: Bool {
        overlay == .reading && activeSheet == nil
    }

    /// TTS floating controller is shown only during immersive reading without competing overlays.
    public func showsTTSFloatingBar(isTTSActive: Bool) -> Bool {
        isTTSActive && overlay == .reading && activeSheet == nil
    }

    // MARK: - Transitions

    /// Body center-tap in reading mode opens the HUD menu; tapping anywhere while an overlay is open dismisses it.
    public mutating func toggleMenuFromBody() {
        if activeSheet != nil {
            activeSheet = nil
            return
        }
        switch overlay {
        case .reading:
            overlay = .menu
        case .menu, .appearance:
            overlay = .reading
        }
    }

    /// Tapping anywhere on the exposed reading area while HUD or Appearance dock is visible immediately
    /// dismisses the overlay back to immersive reading without turning the page.
    public mutating func dismissOverlayToReading() {
        overlay = .reading
    }

    /// Switches from main menu to live appearance dock.
    public mutating func openAppearanceDock() {
        activeSheet = nil
        overlay = .appearance
    }

    /// Opens the dedicated native More Settings sheet from the appearance dock.
    public mutating func openMoreSettingsSheet() {
        overlay = .appearance
        activeSheet = .moreSettings
    }

    /// Presents a mutually exclusive modal sheet/dialog.
    public mutating func presentSheet(_ sheet: ReaderModalSheet) {
        activeSheet = sheet
    }

    /// Dismisses the active modal sheet while preserving the underlying overlay (e.g. closing More Settings
    /// returns smoothly to the Appearance dock; cancelling Catalog returns to the HUD menu).
    public mutating func dismissSheet() {
        activeSheet = nil
    }

    /// Completes a navigation or mode-switching action (select chapter/bookmark, switch source, force refresh,
    /// start TTS) and returns straight to immersive reading so the user does not need an extra tap to dismiss HUD.
    public mutating func finishNavigationToReading() {
        activeSheet = nil
        overlay = .reading
    }

    /// In scroll mode, only center-zone taps toggle the HUD menu during immersive reading to avoid accidental
    /// menu popups near screen edges while scrolling.
    public static func shouldToggleMenuForScrollTap(at point: CGPoint, in size: CGSize) -> Bool {
        guard size.width > 0, size.height > 0 else { return true }
        let nx = point.x / size.width
        let ny = point.y / size.height
        return nx >= 0.18 && nx <= 0.82 && ny >= 0.22 && ny <= 0.78
    }
}
