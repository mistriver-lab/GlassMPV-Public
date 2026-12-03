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

        // 1. BOM 显式 UTF-16 / UTF-32 检测
        if data.prefix(2) == Data([0xFF, 0xFE]) || data.prefix(2) == Data([0xFE, 0xFF]) {
            if let str = String(data: data, encoding: .utf16) {
                return stripLeadingBOM(str)
            }
        }
        if looksLikeBOMlessUTF16(normalizedData) {
            let leRatio = zeroRatio(in: normalizedData, oddOffset: true)
            let enc: String.Encoding = leRatio >= 0.15 ? .utf16LittleEndian : .utf16BigEndian
            if let str = String(data: normalizedData, encoding: enc) {
                return stripLeadingBOM(str)
            }
        }

        // 2. 严格 UTF-8 优先；若整文件含极少量坏字节导致 strict UTF-8 失败，也优先保留高纯度 UTF-8，避免落入 GB18030 整段变乱码
        if let str = String(data: normalizedData, encoding: .utf8) {
            return stripLeadingBOM(str)
        }
        if utf8MultiByteValidityRatio(in: normalizedData) >= 0.85 {
            let cleaned = String(decoding: normalizedData, as: UTF8.self)
                .replacingOccurrences(of: "\u{FFFD}", with: "")
            return stripLeadingBOM(cleaned)
        }

        // 3. 多编码可读性打分（抑制 GB18030/Big5/Latin-1 跨区错配乱码）
        let candidates: [SubtitleTextEncodingOption] = [.gb18030, .big5, .shiftJIS, .eucKR, .utf16, .isoLatin1]
        var bestText: String?
        var bestScore = Int.min
        for candidate in candidates {
            guard let enc = candidate.stringEncoding,
                  let decoded = String(data: (candidate == .utf16 ? data : normalizedData), encoding: enc) else {
                continue
            }
            let score = readabilityScore(for: decoded, option: candidate)
            if score > bestScore {
                bestScore = score
                bestText = decoded
            }
        }
        if let bestText {
            return stripLeadingBOM(bestText)
        }
        return stripLeadingBOM(String(decoding: normalizedData, as: UTF8.self))
    }

    private func utf8MultiByteValidityRatio(in data: Data) -> Double {
        let bytes = Array(data.prefix(min(data.count, 32_768)))
        var i = 0
        var validSeqs = 0
        var invalidBytes = 0
        while i < bytes.count {
            let b = bytes[i]
            if b < 0x80 {
                i += 1
                continue
            }
            let seqLen: Int
            if (b & 0xE0) == 0xC0, b >= 0xC2 {
                seqLen = 2
            } else if (b & 0xF0) == 0xE0 {
                seqLen = 3
            } else if (b & 0xF8) == 0xF0, b <= 0xF4 {
                seqLen = 4
            } else {
                invalidBytes += 1
                i += 1
                continue
            }
            guard i + seqLen <= bytes.count else {
                invalidBytes += 1
                break
            }
            var ok = true
            for k in 1..<seqLen where (bytes[i + k] & 0xC0) != 0x80 {
                ok = false
                break
            }
            if ok {
                validSeqs += 1
                i += seqLen
            } else {
                invalidBytes += 1
                i += 1
            }
        }
        let total = validSeqs + invalidBytes
        guard total > 0 else { return 0 }
        return Double(validSeqs) / Double(total)
    }

    private func looksLikeBOMlessUTF16(_ data: Data) -> Bool {
        guard data.count >= 16 else { return false }
        let evenCount = data.count & ~1
        let trimmed = data.prefix(evenCount)
        let oddZeros = zeroRatio(in: trimmed, oddOffset: true)
        let evenZeros = zeroRatio(in: trimmed, oddOffset: false)
        return (oddZeros >= 0.20 && evenZeros <= 0.05) || (evenZeros >= 0.20 && oddZeros <= 0.05)
    }

    private func zeroRatio(in data: Data, oddOffset: Bool) -> Double {
        let sampleCount = min(data.count, 2048)
        var zeros = 0
        var pairs = 0
        let start = oddOffset ? 1 : 0
        var idx = start
        while idx < sampleCount {
            pairs += 1
            if data[data.startIndex + idx] == 0 {
                zeros += 1
            }
            idx += 2
        }
        guard pairs > 0 else { return 0 }
        return Double(zeros) / Double(pairs)
    }

    private static let commonChineseScalars: Set<UInt32> = Set(
        "的一是在不了有和人这中大为上个国我以要他时来用们生到作地于出就分对成会可主发年动同工也能下过子说产种面而方后多定行学法所民得经十三之进着等部度家电力里如水化高自二理起小物现实加量都两体制机当使点从业本去把性好应开它合还因由其些然前外天政四日那社义事平形相全表间样与关各重新线内数正心反你明看原又么利比或但质气第向道命此变条只没结解问意建月公无系军很情者最立代想已通并提直题党程展五果料象员革位入常文总次品式活设及管特件长求老头基资边流路级少图山统接知较将组见计别她手角期根论运农指几九区强放决西被干做必战先回则任取据处队南给色光门即保治北造百规热领七海口东导器压志世金增争济阶油思术极交受联什认六共权收证改清己美再采转更单风切打白教速花带安场身车例真务具万每目至达走积示议声报斗完类八离华名确才科张信马节话米整空元况今集温传土许步群广石记需段研界拉林律叫且究观越织装影算低持音众书布复容儿须际商非验连断深难近矿千周委素技备半办青省列习响约支般史感劳便团往酸历市克何除消构府称太准精值号率族维划选标写存候毛亲快效斯院查江型眼王按格养易置派层片始却专状育厂京识适属圆包火住调满县局照参红细引听该铁价严龍沒這為來時會對說學國過們嗎啊呢麼個後裡點發開關無見實動長車門間頭面声體視聽世界時間"
            .unicodeScalars.map(\.value)
    )

    private static let commonChinesePunctuation: Set<UInt32> = [
        0xFF0C, 0x3002, 0xFF1F, 0xFF01, 0x3001, 0xFF1A, 0xFF1B, 0x201C, 0x201D, 0xFF08, 0xFF09, 0x300A, 0x300B
    ]

    private func readabilityScore(for text: String, option: SubtitleTextEncodingOption) -> Int {
        var score = 0
        for scalar in text.unicodeScalars.prefix(8192) {
            let v = scalar.value
            if Self.commonChineseScalars.contains(v) {
                score += 8
            } else if Self.commonChinesePunctuation.contains(v) {
                score += 4
            } else if (0x4E00...0x9FFF).contains(v) {
                score += 2
            } else if (0x3000...0x30FF).contains(v) || (0xFF00...0xFFEF).contains(v) {
                score += 3
            } else if (0xAC00...0xD7AF).contains(v) {
                score += (option == .eucKR ? 4 : 1)
            } else if (0x0020...0x007E).contains(v) || v == 0x0A || v == 0x0D || v == 0x09 {
                score += 1
            } else if v == 0xFFFD || (0xE000...0xF8FF).contains(v) || (0x0000...0x001F).contains(v) {
                score -= 20
            } else if (0x00C0...0x024F).contains(v) || (0x0400...0x04FF).contains(v) {
                // 纯中文 GB18030/UTF-8 被错当 Latin-1 / Shift-JIS 时常见大量西欧重音符号乱码
                score += (option == .isoLatin1 ? 1 : -2)
            }
        }
        if option == .gb18030 { score += 2 }
        return score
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
