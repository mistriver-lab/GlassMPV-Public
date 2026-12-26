import SwiftUI
import UIKit

public enum PageTurnMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case curl = "curl"
    case cover = "cover"
    case slide = "slide"
    case scroll = "scroll"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .curl: return "仿真"
        case .cover: return "覆盖"
        case .slide: return "平移"
        case .scroll: return "滚动"
        }
    }

    public var iconName: String {
        switch self {
        case .curl: return "book.pages"
        case .cover: return "square.on.square"
        case .slide: return "rectangle.split.2x1"
        case .scroll: return "arrow.up.and.down.text.horizontal"
        }
    }
}

public enum ReaderFontStyle: String, CaseIterable, Codable, Identifiable, Sendable {
    case system = "system"
    case songti = "songti"
    case kaiti = "kaiti"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .system: return "系统黑体"
        case .songti: return "雅致宋体"
        case .kaiti: return "书卷楷体"
        }
    }

    public func uiFont(size: CGFloat, weight: UIFont.Weight = .regular) -> UIFont {
        switch self {
        case .system:
            return UIFont.systemFont(ofSize: size, weight: weight)
        case .songti:
            if let font = UIFont(name: weight == .semibold || weight == .bold ? "STSongti-SC-Bold" : "STSongti-SC-Regular", size: size) {
                return font
            }
            if let descriptor = UIFont.systemFont(ofSize: size, weight: weight).fontDescriptor.withDesign(.serif) {
                return UIFont(descriptor: descriptor, size: size)
            }
            return UIFont.systemFont(ofSize: size, weight: weight)
        case .kaiti:
            if let font = UIFont(name: "STKaitiSC-Regular", size: size) {
                return font
            }
            return UIFont.systemFont(ofSize: size, weight: weight)
        }
    }
}

public enum ReaderTheme: String, CaseIterable, Codable, Identifiable, Sendable {
    case pureWhite = "pureWhite"
    case warmPaper = "warmPaper"
    case parchment = "parchment"
    case eyeGreen = "eyeGreen"
    case midnight = "midnight"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .pureWhite: return "极简白"
        case .warmPaper: return "暖纸黄"
        case .parchment: return "羊皮纸"
        case .eyeGreen: return "护眼绿"
        case .midnight: return "夜间黑"
        }
    }

    public var isDark: Bool { self == .midnight }

    public var backgroundHex: UInt32 {
        switch self {
        case .pureWhite: return 0xFFFFFF
        case .warmPaper: return 0xF6EFE1
        case .parchment: return 0xEBE2CE
        case .eyeGreen: return 0xCCE8CF
        case .midnight: return 0x121316
        }
    }

    public var textHex: UInt32 {
        switch self {
        case .pureWhite: return 0x22252A
        case .warmPaper: return 0x332C22
        case .parchment: return 0x3A2F20
        case .eyeGreen: return 0x1F3523
        case .midnight: return 0xB8BDC6
        }
    }

    public var secondaryTextHex: UInt32 {
        switch self {
        case .pureWhite: return 0x8A9099
        case .warmPaper: return 0x8C7E6A
        case .parchment: return 0x84745E
        case .eyeGreen: return 0x5B7B61
        case .midnight: return 0x6B7280
        }
    }

    public var accentHex: UInt32 {
        switch self {
        case .midnight: return 0x5A9CF8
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
    }

    public static func clampedFontSize(_ value: CGFloat) -> CGFloat {
        min(maxFontSize, max(minFontSize, value.rounded()))
    }

    public static func clampedBrightness(_ value: CGFloat) -> CGFloat {
        min(maxBrightness, max(minBrightness, value))
    }

    /// Extra software dimming veil for ultra-low-light night reading when custom brightness is below 25%.
    public var extraLowLightDimOpacity: Double {
        guard !followSystemBrightness, customBrightness < 0.25 else { return 0 }
        let ratio = (0.25 - customBrightness) / 0.20
        return Double(min(0.45, max(0, ratio * 0.45)))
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
        if settings.theme == .midnight {
            settings.theme = .warmPaper
        } else {
            settings.theme = .midnight
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }
}
