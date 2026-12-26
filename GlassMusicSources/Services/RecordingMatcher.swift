import Foundation

// MARK: - Unified Recording Title & Cross-Platform Matcher (Coda-aligned)

enum RecordingVersionQualifier: String, Hashable, CaseIterable, Sendable {
    case live
    case remix
    case acoustic
    case instrumental
    case cover
    case spedUp
    case remastered
    case radioEdit
    case demo

    var isDerivativeVersion: Bool {
        switch self {
        case .live, .remix, .acoustic, .instrumental, .cover, .spedUp, .demo:
            return true
        case .remastered, .radioEdit:
            return false
        }
    }
}

struct RecordingTitle: Equatable, Hashable, Sendable {
    let raw: String
    let normalizedFull: String
    let baseTitle: String
    let qualifiers: Set<RecordingVersionQualifier>

    static func parse(_ raw: String) -> RecordingTitle {
        let simplified = RecordingMatcher.normalizeText(raw)
        var qualifiers: Set<RecordingVersionQualifier> = []

        // Extract bracketed segments and trailing " - ..." segments to inspect version tags.
        let bracketPattern = #"[(\[（【]([^)\]）】]+)[)\]）】]"#
        var stripped = simplified
        if let regex = try? NSRegularExpression(pattern: bracketPattern) {
            let range = NSRange(simplified.startIndex..., in: simplified)
            let matches = regex.matches(in: simplified, range: range)
            for match in matches {
                if match.numberOfRanges > 1, let r = Range(match.range(at: 1), in: simplified) {
                    qualifiers.formUnion(detectQualifiers(in: String(simplified[r])))
                }
            }
            stripped = regex.stringByReplacingMatches(in: stripped, range: range, withTemplate: " ")
        }

        // Trailing dash suffix, e.g. "晴天 - Live" or "Blinding Lights - Instrumental"
        if let dashRange = stripped.range(of: " - ", options: .backwards) {
            let suffix = String(stripped[dashRange.upperBound...])
            let detected = detectQualifiers(in: suffix)
            if !detected.isEmpty {
                qualifiers.formUnion(detected)
                stripped = String(stripped[..<dashRange.lowerBound])
            }
        }

        // Also detect standalone derivative qualifiers in full text (word-boundary safe)
        qualifiers.formUnion(detectQualifiers(in: simplified))

        let base = RecordingMatcher.compactKey(stripped)
        let full = RecordingMatcher.compactKey(simplified)
        return RecordingTitle(
            raw: raw,
            normalizedFull: full,
            baseTitle: base.isEmpty ? full : base,
            qualifiers: qualifiers
        )
    }

    private static func detectQualifiers(in text: String) -> Set<RecordingVersionQualifier> {
        var found: Set<RecordingVersionQualifier> = []
        let tokens = Set(text.split { !$0.isLetter && !$0.isNumber }.map(String.init))

        if text.contains("伴奏") || text.contains("纯音乐") || text.contains("无人声")
            || text.contains("去人声") || text.contains("off vocal") || text.contains("karaoke")
            || text.contains("instrumental") || tokens.contains("inst") {
            found.insert(.instrumental)
        }
        if text.contains("现场") || text.contains("演唱会") || text.contains("音乐节")
            || text.contains("live版") || tokens.contains("live") {
            found.insert(.live)
        }
        if text.contains("混音") || text.contains("dj版") || text.contains("慢摇")
            || text.contains("mashup") || tokens.contains("remix") || tokens.contains("dj") {
            found.insert(.remix)
        }
        if text.contains("不插电") || text.contains("木吉他") || text.contains("unplugged") || text.contains("acoustic") {
            found.insert(.acoustic)
        }
        if text.contains("翻唱") || text.contains("ai翻唱") || text.contains("cover by") || tokens.contains("cover") {
            found.insert(.cover)
        }
        if text.contains("加速版") || text.contains("变速") || text.contains("慢速")
            || text.contains("sped up") || text.contains("sped-up") || text.contains("slowed") || text.contains("nightcore") {
            found.insert(.spedUp)
        }
        if text.contains("remaster") || text.contains("重制") {
            found.insert(.remastered)
        }
        if text.contains("radio edit") {
            found.insert(.radioEdit)
        }
        if tokens.contains("demo") || text.contains("小样") {
            found.insert(.demo)
        }
        return found
    }
}

struct RecordingMatchScore: Equatable, Sendable {
    let score: Double
    let titleExact: Bool
    let sameBaseTitle: Bool
    let artistOverlap: Double
    let durationDelta: TimeInterval?
    let isRejected: Bool
    let rejectionReason: String?
}

enum RecordingMatcher {
    struct Policy: Equatable, Sendable {
        var durationCap: TimeInterval
        var hardDurationRejectCap: TimeInterval
        var allowsUncreditedInstrumental: Bool

        static let strictAudio = Policy(
            durationCap: 12.0,
            hardDurationRejectCap: 35.0,
            allowsUncreditedInstrumental: false
        )

        static let lyrics = Policy(
            durationCap: 8.0,
            hardDurationRejectCap: 25.0,
            allowsUncreditedInstrumental: false
        )
    }

    static func normalizeText(_ text: String) -> String {
        let simplified = text.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? text
        return simplified
            .folding(options: [.diacriticInsensitive, .widthInsensitive, .caseInsensitive], locale: .current)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func compactKey(_ text: String) -> String {
        normalizeText(text)
            .unicodeScalars
            .filter { CharacterSet.alphanumerics.contains($0) }
            .map(String.init)
            .joined()
    }

    static func artistTokens(from raw: String) -> Set<String> {
        let norm = normalizeText(raw)
        let separators = ["&", ",", "/", "、", " feat. ", " feat ", " ft. ", " ft ", " x ", "×", ";", "|"]
        var working = norm
        for sep in separators {
            working = working.replacingOccurrences(of: sep, with: "\n")
        }
        let pieces = working
            .components(separatedBy: "\n")
            .map { compactKey($0) }
            .filter { !$0.isEmpty }
        return Set(pieces)
    }

    static func score(
        targetTitle: String,
        targetArtist: String,
        targetDuration: TimeInterval?,
        candidateTitle: String,
        candidateArtist: String,
        candidateDuration: TimeInterval?,
        policy: Policy = .strictAudio
    ) -> RecordingMatchScore {
        let target = RecordingTitle.parse(targetTitle)
        let candidate = RecordingTitle.parse(candidateTitle)

        var score = 0.0
        var rejected = false
        var rejectionReason: String?

        // 1. Title alignment
        let titleExact = !target.normalizedFull.isEmpty && target.normalizedFull == candidate.normalizedFull
        let sameBase = !target.baseTitle.isEmpty && target.baseTitle == candidate.baseTitle
        if titleExact {
            score += 0.48
        } else if sameBase {
            score += 0.36
        } else if !target.baseTitle.isEmpty && (candidate.baseTitle.contains(target.baseTitle) || target.baseTitle.contains(candidate.baseTitle)) {
            score += 0.20
        } else {
            score -= 0.30
        }

        // 2. Version qualifier symmetry
        let targetDeriv = target.qualifiers.filter(\.isDerivativeVersion)
        let candDeriv = candidate.qualifiers.filter(\.isDerivativeVersion)
        let unexpectedDeriv = candDeriv.subtracting(targetDeriv)
        let missingDeriv = targetDeriv.subtracting(candDeriv)

        if !policy.allowsUncreditedInstrumental && unexpectedDeriv.contains(.instrumental) {
            rejected = true
            rejectionReason = "非请求的伴奏/纯音乐版本"
            score -= 0.65
        } else if !unexpectedDeriv.isEmpty {
            score -= 0.42 * Double(unexpectedDeriv.count)
        }
        if !missingDeriv.isEmpty {
            score -= 0.28 * Double(missingDeriv.count)
        }
        if !targetDeriv.isEmpty && targetDeriv == candDeriv {
            score += 0.14
        }

        // 3. Artist set intersection
        let targetArtists = artistTokens(from: targetArtist)
        let candArtists = artistTokens(from: candidateArtist)
        let artistOverlap: Double
        if targetArtists.isEmpty || candArtists.isEmpty {
            artistOverlap = 0.0
        } else {
            let intersection = targetArtists.filter { t in
                candArtists.contains { c in c == t || c.contains(t) || t.contains(c) }
            }
            artistOverlap = Double(intersection.count) / Double(max(1, targetArtists.count))
            if artistOverlap >= 0.5 {
                score += 0.30 * artistOverlap
            } else if artistOverlap > 0 {
                score += 0.12
            } else {
                score -= 0.38
            }
        }

        // 4. Duration tolerance
        let delta: TimeInterval?
        if let exp = targetDuration, let got = candidateDuration, exp > 10, got > 10 {
            let diff = abs(exp - got)
            delta = diff
            if diff <= 2.5 {
                score += 0.22
            } else if diff <= 6.0 {
                score += 0.14
            } else if diff <= policy.durationCap {
                score += 0.04
            } else if diff > policy.hardDurationRejectCap {
                score -= 0.45
                if !rejected {
                    rejected = true
                    rejectionReason = "时长偏差过大（差 \(Int(diff)) 秒）"
                }
            } else {
                score -= 0.24
            }
        } else {
            delta = nil
        }

        return RecordingMatchScore(
            score: score,
            titleExact: titleExact,
            sameBaseTitle: sameBase,
            artistOverlap: artistOverlap,
            durationDelta: delta,
            isRejected: rejected,
            rejectionReason: rejectionReason
        )
    }
}
