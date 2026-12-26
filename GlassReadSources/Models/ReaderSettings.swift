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

public struct ReaderSettings: Codable, Equatable, Sendable {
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

    public init() {}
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
