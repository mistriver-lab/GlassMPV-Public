import Foundation

enum SubtitleTextEncodingOption: String, CaseIterable, Identifiable, Codable, Sendable {
    case auto = "自动识别"
    case utf8 = "UTF-8"
    case gb18030 = "简体 GB18030"
    case big5 = "繁体 Big5"
    case shiftJIS = "日文 Shift-JIS"
    case eucKR = "韩文 EUC-KR"
    case utf16 = "UTF-16"
    case isoLatin1 = "西欧 Latin-1"

    var id: Self { self }

    var stringEncoding: String.Encoding? {
        switch self {
        case .auto:
            return nil
        case .utf8:
            return .utf8
        case .gb18030:
            let raw = CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
            )
            return String.Encoding(rawValue: raw)
        case .big5:
            let raw = CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.big5_HKSCS_1999.rawValue)
            )
            return String.Encoding(rawValue: raw)
        case .shiftJIS:
            return .shiftJIS
        case .eucKR:
            let raw = CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.EUC_KR.rawValue)
            )
            return String.Encoding(rawValue: raw)
        case .utf16:
            return .utf16
        case .isoLatin1:
            return .isoLatin1
        }
    }

    func decode(_ data: Data) -> String {
        guard !data.isEmpty else { return "" }
        let normalizedData: Data
        let utf8Check = data.prefix(3)
        if utf8Check.count == 3 && Array(utf8Check) == [0xEF, 0xBB, 0xBF] {
            normalizedData = data.dropFirst(3)
        } else {
            normalizedData = data
        }

        if let explicitEncoding = stringEncoding {
            if let str = String(data: (self == .utf16 ? data : normalizedData), encoding: explicitEncoding) {
                return stripLeadingBOM(str)
            }
            if self == .big5 {
                let fallbackBig5 = String.Encoding(
                    rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.big5.rawValue))
                )
                if let str = String(data: normalizedData, encoding: fallbackBig5) {
                    return stripLeadingBOM(str)
                }
            }
        }

        if let str = String(data: normalizedData, encoding: .utf8) {
            return stripLeadingBOM(str)
        }
        if data.prefix(2) == Data([0xFF, 0xFE]) || data.prefix(2) == Data([0xFE, 0xFF]) {
            if let str = String(data: data, encoding: .utf16) {
                return stripLeadingBOM(str)
            }
        }
        for candidate in [SubtitleTextEncodingOption.gb18030, .big5, .shiftJIS, .eucKR, .utf16, .isoLatin1] {
            if let enc = candidate.stringEncoding,
               let str = String(data: (candidate == .utf16 ? data : normalizedData), encoding: enc) {
                return stripLeadingBOM(str)
            }
        }
        return String(decoding: normalizedData, as: UTF8.self)
    }

    private func stripLeadingBOM(_ text: String) -> String {
        if text.hasPrefix("\u{FEFF}") {
            return String(text.dropFirst())
        }
        return text
    }
}

enum SubtitleTextConverter: Sendable {
    static func toSimplifiedChinese(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        return text.applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? text
    }
}
