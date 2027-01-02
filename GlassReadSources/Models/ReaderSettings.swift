import CoreText
import SwiftUI
import UIKit

public enum PageTurnMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case curl = "curl"
    case cover = "cover"
    case slide = "slide"
    case none = "none"
    case scroll = "scroll"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .curl: return "仿真"
        case .cover: return "覆盖"
        case .slide: return "平移"
        case .none: return "无动画"
        case .scroll: return "滚动"
        }
    }

    public var iconName: String {
        switch self {
        case .curl: return "book.pages"
        case .cover: return "square.on.square"
        case .slide: return "rectangle.split.2x1"
        case .none: return "bolt.horizontal"
        case .scroll: return "arrow.up.and.down.text.horizontal"
        }
    }
}

public enum ReaderFontStyle: String, CaseIterable, Codable, Identifiable, Sendable {
    case system = "system"
    case songti = "songti"
    case kaiti = "kaiti"
    case hiragino = "hiragino"
    case pingfangLight = "pingfangLight"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .system: return "系统黑体"
        case .songti: return "雅致宋体"
        case .kaiti: return "书卷楷体"
        case .hiragino: return "冬青黑体"
        case .pingfangLight: return "纤细苹方"
        }
    }

    /// Preferred PostScript font names ordered from best native/downloadable match to guaranteed iOS built-in CJK fallback.
    public func candidatePostScriptNames(weight: UIFont.Weight = .regular) -> [String] {
        let isHeavy = weight == .semibold || weight == .bold || weight == .heavy
        switch self {
        case .system:
            return isHeavy ? ["PingFangSC-Semibold", "PingFangSC-Medium"] : ["PingFangSC-Regular"]
        case .songti:
            return isHeavy
                ? ["STSongti-SC-Bold", "STSongti-SC-Regular", "HiraMinProN-W6", "HiraMinProN-W3"]
                : ["STSongti-SC-Regular", "STSongti-SC-Light", "HiraMinProN-W3"]
        case .kaiti:
            return isHeavy
                ? ["STKaitiSC-Bold", "STKaitiSC-Regular", "STFangsong", "HiraMinProN-W6", "HiraMinProN-W3"]
                : ["STKaitiSC-Regular", "STFangsong", "HiraMinProN-W3"]
        case .hiragino:
            return isHeavy ? ["HiraginoSans-W6", "HiraginoSans-W5", "HiraginoSans-W3"] : ["HiraginoSans-W3", "HiraginoSans-W4"]
        case .pingfangLight:
            return isHeavy ? ["PingFangSC-Regular", "PingFangSC-Medium"] : ["PingFangSC-Light", "PingFangSC-Ultralight"]
        }
    }

    /// Apple downloadable PostScript font name when this style benefits from on-demand iOS system font download.
    public var downloadablePostScriptName: String? {
        switch self {
        case .songti: return "STSongti-SC-Regular"
        case .kaiti: return "STKaitiSC-Regular"
        default: return nil
        }
    }

    public var isPreferredFontInstalled: Bool {
        guard let psName = downloadablePostScriptName else { return true }
        return UIFont(name: psName, size: 16) != nil
    }

    public func uiFont(size: CGFloat, weight: UIFont.Weight = .regular) -> UIFont {
        for name in candidatePostScriptNames(weight: weight) {
            if let font = UIFont(name: name, size: size) {
                return font
            }
        }
        return UIFont.systemFont(ofSize: size, weight: weight)
    }
}

private final class CoreTextFontMatchGuard: @unchecked Sendable {
    private let lock = NSLock()
    private var didFail = false
    private var didComplete = false

    func markFailed() {
        lock.lock()
        didFail = true
        lock.unlock()
    }

    func finishOnce() -> (shouldDeliver: Bool, failed: Bool) {
        lock.lock()
        defer { lock.unlock() }
        guard !didComplete else { return (false, didFail) }
        didComplete = true
        return (true, didFail)
    }
}

/// Runs CoreText on-demand font matching strictly outside `@MainActor`.
/// Under Swift 6 (`SWIFT_VERSION = 6.0`), passing an inline closure to the non-`@Sendable`
/// `CTFontDescriptorProgressHandler` from a `@MainActor` method implicitly injects a main-queue
/// runtime isolation check that traps (`_dispatch_assert_queue_fail` / `SIGTRAP`) as soon as
/// CoreText invokes the progress callback on its internal background queue.
private func matchCoreTextFontOffMainActor(
    postScriptName: String,
    onCompleted: @escaping @Sendable (_ didFail: Bool) -> Void
) {
    let attrs: [CFString: Any] = [kCTFontNameAttribute: postScriptName as CFString]
    let descriptor = CTFontDescriptorCreateWithAttributes(attrs as CFDictionary)
    let descriptors = [descriptor] as CFArray
    let stateGuard = CoreTextFontMatchGuard()

    CTFontDescriptorMatchFontDescriptorsWithProgressHandler(descriptors, nil) { state, _ in
        switch state {
        case .didFailWithError:
            stateGuard.markFailed()
            let outcome = stateGuard.finishOnce()
            if outcome.shouldDeliver {
                onCompleted(true)
            }
            return false
        case .didFinish:
            let outcome = stateGuard.finishOnce()
            if outcome.shouldDeliver {
                onCompleted(outcome.failed)
            }
        default:
            break
        }
        return true
    }
}

/// Manages Apple official on-demand iOS system font downloads (e.g., STSongti-SC / STKaitiSC)
/// via CoreText so Chinese serif/kaiti fonts work natively without bundling huge TTF files.
@MainActor
public final class ReaderDynamicFontDownloader: ObservableObject {
    public static let shared = ReaderDynamicFontDownloader()
    public static let didFinishDownloadingNotification = Notification.Name("GlassRead.DynamicFontDidFinishDownloading")

    @Published public private(set) var downloadingStyles: Set<ReaderFontStyle> = []
    @Published public private(set) var statusHint: String = ""
    private var failedStyles: Set<ReaderFontStyle> = []

    private init() {}

    public func ensureFontAvailableIfNeeded(for style: ReaderFontStyle, forceRetry: Bool = false) {
        guard let psName = style.downloadablePostScriptName else { return }
        if UIFont(name: psName, size: 16) != nil {
            failedStyles.remove(style)
            return
        }
        guard !downloadingStyles.contains(style) else { return }
        if !forceRetry && failedStyles.contains(style) { return }

        failedStyles.remove(style)
        downloadingStyles.insert(style)
        statusHint = "正在下载系统「\(style.displayName)」..."

        matchCoreTextFontOffMainActor(postScriptName: psName) { [weak self] didFail in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.downloadingStyles.remove(style)
                if !didFail && UIFont(name: psName, size: 16) != nil {
                    self.failedStyles.remove(style)
                    self.statusHint = "「\(style.displayName)」已就绪"
                    NotificationCenter.default.post(name: Self.didFinishDownloadingNotification, object: style)
                } else if didFail {
                    self.failedStyles.insert(style)
                    self.statusHint = "系统字体暂未下载，已使用内置衬线体替代"
                } else {
                    self.failedStyles.insert(style)
                    self.statusHint = "已使用内置明朝体渲染「\(style.displayName)」"
                }
            }
        }
    }
}

public enum ReaderTheme: String, CaseIterable, Codable, Identifiable, Sendable {
    case pureWhite = "pureWhite"
    case warmPaper = "warmPaper"
    case parchment = "parchment"
    case eyeGreen = "eyeGreen"
    case oledCharcoal = "oledCharcoal"
    case midnight = "midnight"
    case oledPureBlack = "oledPureBlack"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .pureWhite: return "极简白"
        case .warmPaper: return "暖纸黄"
        case .parchment: return "羊皮纸"
        case .eyeGreen: return "护眼绿"
        case .oledCharcoal: return "护眼炭灰"
        case .midnight: return "夜间黑"
        case .oledPureBlack: return "OLED纯黑"
        }
    }

    public var isDark: Bool {
        self == .midnight || self == .oledCharcoal || self == .oledPureBlack
    }

    public var backgroundHex: UInt32 {
        switch self {
        case .pureWhite: return 0xF8F8F6
        case .warmPaper: return 0xF4ECDC
        case .parchment: return 0xEAE0CA
        case .eyeGreen: return 0xD2E6D5
        case .oledCharcoal: return 0x16171A
        case .midnight: return 0x121316
        case .oledPureBlack: return 0x000000
        }
    }

    public var textHex: UInt32 {
        switch self {
        case .pureWhite: return 0x26292E
        case .warmPaper: return 0x332C22
        case .parchment: return 0x3A2F20
        case .eyeGreen: return 0x1F3523
        case .oledCharcoal: return 0x9AA0A8
        case .midnight: return 0xB8BDC6
        case .oledPureBlack: return 0x7D838C
        }
    }

    public var secondaryTextHex: UInt32 {
        switch self {
        case .pureWhite: return 0x8A9099
        case .warmPaper: return 0x8C7E6A
        case .parchment: return 0x84745E
        case .eyeGreen: return 0x5B7B61
        case .oledCharcoal: return 0x676D77
        case .midnight: return 0x6B7280
        case .oledPureBlack: return 0x555B64
        }
    }

    public var accentHex: UInt32 {
        switch self {
        case .oledCharcoal, .midnight, .oledPureBlack: return 0x5A9CF8
        default: return 0x1B88EE
        }
    }

    public var uiBackgroundColor: UIColor { UIColor(rgbHex: backgroundHex) }
    public var uiTextColor: UIColor { UIColor(rgbHex: textHex) }
    public var uiSecondaryColor: UIColor { UIColor(rgbHex: secondaryTextHex) }
    public var uiAccentColor: UIColor { UIColor(rgbHex: accentHex) }

    public var backgroundColor: Color { Color(uiColor: uiBackgroundColor) }
    public var textColor: Color { Color(uiColor: uiTextColor) }
    public var secondaryColor: Color { Color(uiColor: uiSecondaryColor) }
    public var accentColor: Color { Color(uiColor: uiAccentColor) }
}

public extension UIColor {
    convenience init(rgbHex: UInt32, alpha: CGFloat = 1.0) {
        let r = CGFloat((rgbHex >> 16) & 0xFF) / 255.0
        let g = CGFloat((rgbHex >> 8) & 0xFF) / 255.0
        let b = CGFloat(rgbHex & 0xFF) / 255.0
        self.init(red: r, green: g, blue: b, alpha: alpha)
    }
}

public enum ReaderTypographyPreset: String, CaseIterable, Identifiable, Sendable {
    case compact = "compact"
    case standard = "standard"
    case comfortable = "comfortable"
    case large = "large"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .compact: return "紧凑"
        case .standard: return "标准"
        case .comfortable: return "舒适"
        case .large: return "大字"
        }
    }

    public var fontSize: CGFloat {
        switch self {
        case .compact: return 17
        case .standard: return 19
        case .comfortable: return 21
        case .large: return 25
        }
    }

    public var lineSpacing: CGFloat {
        switch self {
        case .compact: return 7
        case .standard: return 10
        case .comfortable: return 13
        case .large: return 15
        }
    }

    public var paragraphSpacing: CGFloat {
        switch self {
        case .compact: return 10
        case .standard: return 14
        case .comfortable: return 18
        case .large: return 20
        }
    }

    public var horizontalMargin: CGFloat {
        switch self {
        case .compact: return 16
        case .standard: return 22
        case .comfortable: return 24
        case .large: return 20
        }
    }
}

public enum ReaderTapAction: Equatable, Sendable {
    case previousPage
    case toggleHUD
    case nextPage
}

public enum ReaderTapZoneMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case standard = "standard"
    case fanqieSingleHand = "fanqieSingleHand"
    case leftHand = "leftHand"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .standard: return "左右翻页"
        case .fanqieSingleHand: return "番茄单手"
        case .leftHand: return "左手模式"
        }
    }

    public var shortHint: String {
        switch self {
        case .standard: return "左上一页 · 中菜单 · 右下一页"
        case .fanqieSingleHand: return "左上回退 · 中央菜单 · 大面积下翻"
        case .leftHand: return "左下一页 · 中菜单 · 右上一页"
        }
    }

    /// Pure deterministic tap-zone resolver for both UIKit tap handling and unit tests.
    public func resolveAction(at point: CGPoint, in size: CGSize) -> ReaderTapAction {
        guard size.width > 0, size.height > 0 else { return .toggleHUD }
        let nx = point.x / size.width
        let ny = point.y / size.height

        switch self {
        case .standard:
            if nx < 0.30 { return .previousPage }
            if nx > 0.70 { return .nextPage }
            return .toggleHUD

        case .fanqieSingleHand:
            if nx >= 0.30 && nx <= 0.70 && ny >= 0.28 && ny <= 0.72 {
                return .toggleHUD
            }
            if nx < 0.30 && ny < 0.35 {
                return .previousPage
            }
            return .nextPage

        case .leftHand:
            if nx < 0.33 { return .nextPage }
            if nx > 0.67 { return .previousPage }
            return .toggleHUD
        }
    }
}

public struct ReaderPaginationSignature: Equatable, Hashable, Sendable {
    public let fontSize: CGFloat
    public let lineSpacing: CGFloat
    public let paragraphSpacing: CGFloat
    public let horizontalMargin: CGFloat
    public let topMargin: CGFloat
    public let bottomMargin: CGFloat
    public let firstLineIndent: Bool
    public let fontStyle: ReaderFontStyle
    public let showParagraphComments: Bool
    public let showChapterReview: Bool
    public let purifyContentEnabled: Bool
    public let traditionalChineseEnabled: Bool
}

public struct ReaderSettings: Codable, Equatable, Sendable {
    public static let minFontSize: CGFloat = 12.0
    public static let maxFontSize: CGFloat = 36.0
    public static let minBrightness: CGFloat = 0.05
    public static let maxBrightness: CGFloat = 1.0

    public var fontSize: CGFloat = 19.0
    public var lineSpacing: CGFloat = 10.0
    public var paragraphSpacing: CGFloat = 14.0
    public var horizontalMargin: CGFloat = 22.0
    public var topMargin: CGFloat = 46.0
    public var bottomMargin: CGFloat = 38.0
    public var firstLineIndent: Bool = true
    public var theme: ReaderTheme = .warmPaper
    public var pageTurnMode: PageTurnMode = .cover
    public var fontStyle: ReaderFontStyle = .system
    public var showParagraphComments: Bool = true
    public var showChapterReview: Bool = true
    public var tapZoneMode: ReaderTapZoneMode = .standard
    public var followSystemBrightness: Bool = true
    public var customBrightness: CGFloat = 0.65
    public var keepScreenAwake: Bool = true
    // OLED (iPhone 15 Pro Max) eye-care settings
    public var oledAntiFlickerEnabled: Bool = false
    public var oledHardwareBrightnessFloor: CGFloat = 0.45
    public var oledWhitePointReduction: CGFloat = 0.28
    public var warmColorFilterStrength: CGFloat = 0.0
    public var followSystemAppearance: Bool = false
    public var preferredDayTheme: ReaderTheme = .warmPaper
    public var preferredNightTheme: ReaderTheme = .oledCharcoal
    public var eyeRestReminderMinutes: Int = 45
    // Reading polish settings
    public var purifyContentEnabled: Bool = true
    public var traditionalChineseEnabled: Bool = false
    public var volumeKeyPageTurnEnabled: Bool = false
    public var paperTextureEnabled: Bool = true
    public var autoTurnIntervalSeconds: Double = 8.0
    public var autoScrollPointsPerSecond: Double = 42.0

    /// Signature of geometry/content-affecting settings only.
    /// Brightness, OLED dimming, warm filter, tap zone, wake lock, theme color, or auto-read tweaks
    /// do NOT change this signature and therefore never trigger expensive full-chapter repagination.
    public var paginationSignature: ReaderPaginationSignature {
        ReaderPaginationSignature(
            fontSize: Self.clampedFontSize(fontSize),
            lineSpacing: lineSpacing,
            paragraphSpacing: paragraphSpacing,
            horizontalMargin: horizontalMargin,
            topMargin: topMargin,
            bottomMargin: bottomMargin,
            firstLineIndent: firstLineIndent,
            fontStyle: fontStyle,
            showParagraphComments: showParagraphComments,
            showChapterReview: showChapterReview,
            purifyContentEnabled: purifyContentEnabled,
            traditionalChineseEnabled: traditionalChineseEnabled
        )
    }

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.fontSize = Self.clampedFontSize(try c.decodeIfPresent(CGFloat.self, forKey: .fontSize) ?? 19.0)
        self.lineSpacing = try c.decodeIfPresent(CGFloat.self, forKey: .lineSpacing) ?? 10.0
        self.paragraphSpacing = try c.decodeIfPresent(CGFloat.self, forKey: .paragraphSpacing) ?? 14.0
        self.horizontalMargin = try c.decodeIfPresent(CGFloat.self, forKey: .horizontalMargin) ?? 22.0
        self.topMargin = try c.decodeIfPresent(CGFloat.self, forKey: .topMargin) ?? 46.0
        self.bottomMargin = try c.decodeIfPresent(CGFloat.self, forKey: .bottomMargin) ?? 38.0
        self.firstLineIndent = try c.decodeIfPresent(Bool.self, forKey: .firstLineIndent) ?? true
        self.theme = try c.decodeIfPresent(ReaderTheme.self, forKey: .theme) ?? .warmPaper
        self.pageTurnMode = try c.decodeIfPresent(PageTurnMode.self, forKey: .pageTurnMode) ?? .cover
        self.fontStyle = try c.decodeIfPresent(ReaderFontStyle.self, forKey: .fontStyle) ?? .system
        self.showParagraphComments = try c.decodeIfPresent(Bool.self, forKey: .showParagraphComments) ?? true
        self.showChapterReview = try c.decodeIfPresent(Bool.self, forKey: .showChapterReview) ?? true
        self.tapZoneMode = try c.decodeIfPresent(ReaderTapZoneMode.self, forKey: .tapZoneMode) ?? .standard
        self.followSystemBrightness = try c.decodeIfPresent(Bool.self, forKey: .followSystemBrightness) ?? true
        self.customBrightness = Self.clampedBrightness(try c.decodeIfPresent(CGFloat.self, forKey: .customBrightness) ?? 0.65)
        self.keepScreenAwake = try c.decodeIfPresent(Bool.self, forKey: .keepScreenAwake) ?? true
        self.oledAntiFlickerEnabled = try c.decodeIfPresent(Bool.self, forKey: .oledAntiFlickerEnabled) ?? false
        self.oledHardwareBrightnessFloor = min(0.75, max(0.35, try c.decodeIfPresent(CGFloat.self, forKey: .oledHardwareBrightnessFloor) ?? 0.45))
        self.oledWhitePointReduction = min(0.75, max(0.0, try c.decodeIfPresent(CGFloat.self, forKey: .oledWhitePointReduction) ?? 0.28))
        self.warmColorFilterStrength = min(0.35, max(0.0, try c.decodeIfPresent(CGFloat.self, forKey: .warmColorFilterStrength) ?? 0.0))
        self.followSystemAppearance = try c.decodeIfPresent(Bool.self, forKey: .followSystemAppearance) ?? false
        self.preferredDayTheme = try c.decodeIfPresent(ReaderTheme.self, forKey: .preferredDayTheme) ?? .warmPaper
        self.preferredNightTheme = try c.decodeIfPresent(ReaderTheme.self, forKey: .preferredNightTheme) ?? .oledCharcoal
        self.eyeRestReminderMinutes = max(0, try c.decodeIfPresent(Int.self, forKey: .eyeRestReminderMinutes) ?? 45)
        self.purifyContentEnabled = try c.decodeIfPresent(Bool.self, forKey: .purifyContentEnabled) ?? true
        self.traditionalChineseEnabled = try c.decodeIfPresent(Bool.self, forKey: .traditionalChineseEnabled) ?? false
        self.volumeKeyPageTurnEnabled = try c.decodeIfPresent(Bool.self, forKey: .volumeKeyPageTurnEnabled) ?? false
        self.paperTextureEnabled = try c.decodeIfPresent(Bool.self, forKey: .paperTextureEnabled) ?? true
        self.autoTurnIntervalSeconds = min(30.0, max(2.0, try c.decodeIfPresent(Double.self, forKey: .autoTurnIntervalSeconds) ?? 8.0))
        self.autoScrollPointsPerSecond = min(160.0, max(15.0, try c.decodeIfPresent(Double.self, forKey: .autoScrollPointsPerSecond) ?? 42.0))
    }

    public static func clampedFontSize(_ value: CGFloat) -> CGFloat {
        min(maxFontSize, max(minFontSize, value.rounded()))
    }

    public static func clampedBrightness(_ value: CGFloat) -> CGFloat {
        min(maxBrightness, max(minBrightness, value))
    }

    /// Target hardware brightness when OLED anti-flicker (DC-like white-point reduction) is active.
    /// Keeps iPhone 15 Pro Max OLED above the harsh low-brightness 480Hz PWM zone.
    public func resolvedHardwareBrightness(currentSystemBrightness: CGFloat) -> CGFloat? {
        if oledAntiFlickerEnabled {
            let base = followSystemBrightness ? currentSystemBrightness : customBrightness
            return Self.clampedBrightness(max(oledHardwareBrightnessFloor, base))
        }
        if !followSystemBrightness {
            return Self.clampedBrightness(customBrightness)
        }
        return nil
    }

    /// Extra software dimming veil:
    /// - When OLED anti-flicker mode is enabled, applies smooth white-point reduction veil (0...0.75).
    /// - Otherwise falls back to gentle low-light dimming when custom brightness < 25%.
    public var extraLowLightDimOpacity: Double {
        if oledAntiFlickerEnabled {
            return Double(min(0.75, max(0.0, oledWhitePointReduction)))
        }
        guard !followSystemBrightness, customBrightness < 0.25 else { return 0 }
        let ratio = (0.25 - customBrightness) / 0.20
        return Double(min(0.45, max(0, ratio * 0.45)))
    }

    /// Warm amber overlay opacity (0...0.35) to attenuate OLED 450nm blue-light peak.
    public var warmFilterOverlayOpacity: Double {
        Double(min(0.35, max(0.0, warmColorFilterStrength)))
    }

    /// Resolves effective theme when followSystemAppearance is enabled.
    public func resolvedTheme(for systemColorScheme: ColorScheme) -> ReaderTheme {
        guard followSystemAppearance else { return theme }
        return systemColorScheme == .dark ? preferredNightTheme : preferredDayTheme
    }

    /// One-tap OLED 15 Pro Max comfortable eye-care preset.
    public mutating func applyOLEDEyeCarePreset(isDarkEnvironment: Bool) {
        oledAntiFlickerEnabled = true
        oledHardwareBrightnessFloor = 0.45
        oledWhitePointReduction = isDarkEnvironment ? 0.42 : 0.18
        warmColorFilterStrength = isDarkEnvironment ? 0.18 : 0.10
        theme = isDarkEnvironment ? .oledCharcoal : .warmPaper
        fontSize = max(fontSize, 20)
        lineSpacing = max(lineSpacing, 12)
    }

    public mutating func stepFontSize(by delta: CGFloat) {
        fontSize = Self.clampedFontSize(fontSize + delta)
    }

    public mutating func applyPreset(_ preset: ReaderTypographyPreset) {
        fontSize = preset.fontSize
        lineSpacing = preset.lineSpacing
        paragraphSpacing = preset.paragraphSpacing
        horizontalMargin = preset.horizontalMargin
    }

    public var matchedPreset: ReaderTypographyPreset? {
        ReaderTypographyPreset.allCases.first { preset in
            abs(fontSize - preset.fontSize) < 0.5
                && abs(lineSpacing - preset.lineSpacing) < 0.5
                && abs(paragraphSpacing - preset.paragraphSpacing) < 0.5
                && abs(horizontalMargin - preset.horizontalMargin) < 0.5
        }
    }
}

@MainActor
public final class ReaderSettingsStore: ObservableObject {
    @Published public var settings: ReaderSettings {
        didSet { persist() }
    }

    private let storageKey = "glassread.reader.settings.v1"

    public init() {
        if let data = UserDefaults.standard.data(forKey: storageKey),
           let decoded = try? JSONDecoder().decode(ReaderSettings.self, from: data) {
            self.settings = decoded
        } else {
            self.settings = ReaderSettings()
        }
    }

    public func toggleNightMode() {
        settings.followSystemAppearance = false
        if settings.theme.isDark {
            settings.theme = settings.preferredDayTheme.isDark ? .warmPaper : settings.preferredDayTheme
        } else {
            settings.preferredDayTheme = settings.theme
            settings.theme = settings.preferredNightTheme.isDark ? settings.preferredNightTheme : .oledCharcoal
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }
}
